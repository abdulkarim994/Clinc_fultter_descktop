/// ============================================================================
///  اختبارات م388 — الحزمةُ الثانية: رقمٌ يكتبه المالكُ، وتنبيهُ التكرار
/// ============================================================================
///
///  بندان أقرّهما المالك:
///   ⑤ **بطاقةٌ يُدخل فيها رقماً بنفسه** — لبطاقاتٍ مطبوعةٍ سلفاً، ولعملٍ
///     أوفلاين والملفُّ على السحابة.
///   ⑥ **تنبيهٌ حين يتكرّر رقمٌ لمريضَين — إخبارٌ فقط، بلا أيِّ دمج.**
///
///  🔴 وأثقلُ الحرّاسِ هنا على **ما لا يجب أن يحدث**:
///   • لا يُمنح رقمٌ مأخوذٌ لمريضٍ آخر (ولو كان حاملُه محذوفاً).
///   • لا يُستبدل رقمٌ قائمٌ بلا تأكيدٍ يقول إنّ البطاقةَ المطبوعةَ تُبطل.
///   • **لا زرَّ دمجٍ في أيِّ مكان** — قرارُ المالك: «دون دمجٍ تلقائيٍّ».
///   • ولا يمسّ الرقمُ قرشاً: السجلاتُ والديونُ كما هي حرفياً.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/file_code.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/features/patients/file_code_duplicates.dart'
    show FileCodesSection;
import 'package:dental_clinic_flutter/features/patients/file_code_manual.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart'
    hide JMap;
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'staff_test_session.dart' show staffAdminSession;

/// 🔴 التعليقاتُ تُنزع قبل أيِّ فحصِ مصدر: التعليقُ العربيُّ يذكر المعرّفَ
/// حرفياً، فبقاؤه يجعل الحارسَ ينجح على ملفٍّ نُزع منه الربطُ فعلاً.
String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ══════════════════════════════════════════════════════════════════════
  //  الجزءُ الأوّل — المنطقُ على قاعدةٍ حقيقية
  // ══════════════════════════════════════════════════════════════════════
  group('م388/أ — منحُ رقمٍ يكتبه المالكُ بنفسه', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m388_');
      db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
      repos = Repositories(db);
      syncFlags.resetForTest();
      // ترخيصٌ حيٌّ بتاريخٍ **مشتقٍّ من الساعة** لا مثبَّتٍ (قنابلُ التاريخ).
      db.execute(
        'INSERT OR REPLACE INTO metadata(key, value, updated_at) '
        "VALUES ('license.cache', ?, datetime('now'))",
        [
          jsonEncode({
            'enforce': true,
            'status': 'active',
            'expires_at': DateTime.now()
                .add(const Duration(days: 30))
                .toIso8601String(),
            'features': const <String, Object?>{},
          }),
        ],
      );
    });

    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
      syncFlags.resetForTest();
    });

    String? codeOf(String id) {
      final r = db.queryFirst('SELECT file_code FROM patients WHERE id = ?', [
        id,
      ]);
      final v = '${r?['file_code'] ?? ''}'.trim();
      return v.isEmpty ? null : v;
    }

    test('يمنح رقماً لملفٍّ بلا رقم', () {
      repos.patients.upsertLocal({'id': 'سالم', 'name': 'سالم'});
      expect(
        repos.patients.setFileCodeManually('سالم', '150AB'),
        SetFileCodeOutcome.assigned,
      );
      expect(codeOf('سالم'), '150AB');
    });

    test('يطبّع ما كُتب: أحرفٌ صغيرةٌ وشرطاتٌ وأرقامٌ عربية', () {
      repos.patients.upsertLocal({'id': 'سالم', 'name': 'سالم'});
      // البطاقةُ تُقرأ بالعين وتُكتب باليد ⇒ الصورُ الثلاثُ لرقمٍ واحد.
      expect(
        repos.patients.setFileCodeManually('سالم', ' 150-ab '),
        SetFileCodeOutcome.assigned,
      );
      expect(codeOf('سالم'), '150AB');
      expect(
        repos.patients.setFileCodeManually('سالم', '١٥١AB'),
        SetFileCodeOutcome.replaced,
      );
      expect(codeOf('سالم'), '151AB');
    });

    test('🔴 يرفض رقماً مأخوذاً لمريضٍ آخر — ولا يمسّ ملفَّ أيٍّ منهما', () {
      repos.patients.upsertLocal({
        'id': 'سالم',
        'name': 'سالم',
        'file_code': '150AB',
      });
      repos.patients.upsertLocal({
        'id': 'هدى',
        'name': 'هدى',
        'file_code': '151CD',
      });

      expect(
        repos.patients.setFileCodeManually('هدى', '150AB'),
        SetFileCodeOutcome.taken,
      );
      // ولا الرقمان تبدّلا ولا أحدُهما ضاع.
      expect(codeOf('سالم'), '150AB');
      expect(codeOf('هدى'), '151CD');
    });

    test('🔴 يرفض رقمَ ملفٍّ **محذوف** — بطاقتُه ما زالت في جيبٍ ما', () {
      repos.patients.upsertLocal({
        'id': 'سالم',
        'name': 'سالم',
        'file_code': '150AB',
      });
      repos.patients.delete('سالم');
      repos.patients.upsertLocal({'id': 'هدى', 'name': 'هدى'});

      expect(
        repos.patients.setFileCodeManually('هدى', '150AB'),
        // م418 — «حرّر مع تحذير صريح» (قرار المالك): رقم المحذوف يُتحرر لملف
        // جديد لكن الكتابة تُبلّغ التحرير فيُعرض تحذيرٌ صريح، لا رفضٌ أعمى.
        SetFileCodeOutcome.freedFromDeleted,
        reason:
            '🔴 رقم المحذوف يُحرَّر لملف جديد بتحذير صريح — لا رفضاً أعمى '
            'ولا كتابةً صامتة',
      );
      expect(
        codeOf('هدى'),
        '150AB',
        reason: 'الملف الجديد كتب الرقم المحرَّر فعلاً',
      );
    });

    test(
      '🔴 والملفُّ المحذوفُ ثمّ المُعادُ يستعيد رقمَه (أُصلح في م389/أ)',
      () {
        // ══════════════════════════════════════════════════════════════════
        //  كُتب هذا الاختبارُ أوّلاً يتوقّع «assigned» — وسقط. والقياسُ أظهر
        //  أنّ التوقّعَ كان خاطئاً لا الكود:
        //
        //  `upsertLocal` **لا يُعيد `_deleted` إلى صفرٍ إطلاقاً** (مقيسٌ
        //  بمِسبارٍ حقيقيّ). ⇒ مريضٌ حُذف ملفُّه ثمّ أُعيد بالاسمِ نفسِه:
        //    • `getById` يعيد null
        //    • `getAll` يعيد صفراً
        //    • `searchByName` يعيد صفراً
        //  أي أنّ صفَّه (هاتفُه ورقمُه وآخرُ زيارته) **شبحٌ لا يُقرأ**.
        //
        //  🔴 وهذا جذرٌ أوسعُ من رقمِ الملفّ: يمسّ منفذَ الكتابةِ الوحيدَ
        //  لكلِّ الجداول، وإصلاحُه بعثٌ (`resurrection`) في دلالةِ شواهد
        //  القبور — فيلزمه حزمتُه وشواهدُه، **وأُبلغ به ولا أوسّع الأمر**.
        //
        //  ✅ **والحارسُ عمل كما صُمّم**: كُتب أوّلاً يُثبّت الواقعَ المعطوبَ
        //  مع سطرٍ يقول «لو صار غيرَ فارغٍ فقد أُصلح الجذرُ — راجع القرار».
        //  وأمر المالكُ بحلِّه مع المرحلة ٣ ⇒ أُصلح في م389/أ (إحياءُ الصفِّ
        //  المقبورِ في منفذ الكتابة)، **فسقط هذا الحارسُ وحدَه** من ٣٬٠٤٠
        //  اختباراً — وذلك دليلُ صفرِ انحدارٍ من لمسِ منفذٍ يخدم كلَّ الجداول.
        //  وهو الآن يحرس السلوكَ الصحيح.
        // ══════════════════════════════════════════════════════════════════
        repos.patients.upsertLocal({
          'id': 'سالم',
          'name': 'سالم',
          'file_code': '150AB',
        });
        repos.patients.delete('سالم');
        repos.patients.upsertLocal({'id': 'سالم', 'name': 'سالم'});

        expect(
          repos.patients.getById('سالم'),
          isNotNull,
          reason: '🔴 الصفُّ ما زال شبحاً بعد إعادة الإدخال',
        );
        // ورقمُه القديمُ ما زال له وحدَه ⇒ يُقبل بلا رفضِ «مأخوذ».
        expect(
          repos.patients.setFileCodeManually('سالم', '150AB'),
          anyOf(SetFileCodeOutcome.assigned, SetFileCodeOutcome.unchanged),
          reason: '🔴 رُفض على المالكِ رقمُ ملفِّه هو',
        );
        expect(codeOf('سالم'), '150AB');
      },
    );

    test('🔴 سميّان بهاتفَين مختلفَين يتقاسمان رقماً = تعارضٌ **يُعرض**', () {
      // ══════════════════════════════════════════════════════════════════
      //  🔴 كشفه شاهدٌ سالبٌ لم يسقط. كتبتُ الكشفَ أوّلاً يوحّد **الأسماء**
      //  بحجّةِ أنّ «صفّين لمريضٍ واحدٍ ليسا تعارضاً» — والقياسُ أظهر أنّ
      //  الحجّةَ خاطئة: مع هويّة الهاتف يكون للسميَّين معرّفان مختلفان
      //  وهما **مريضان مختلفان**. فتوحيدُ الأسماء كان سيُخفي أخطرَ حالةٍ
      //  يريد المالكُ رؤيتها: شخصان مختلفان ببطاقةٍ واحدة.
      // ══════════════════════════════════════════════════════════════════
      db.execute(
        'INSERT INTO patients(id, name, phone, file_code, _deleted) VALUES '
        "('p:0911234:سالم','سالم','0911234','150AB',0), "
        "('p:0925678:سالم','سالم','0925678','150AB',0)",
      );

      final dups = repos.patients.duplicateFileCodes();
      expect(dups.keys.toList(), [
        '150AB',
      ], reason: '🔴 سميّان ببطاقةٍ واحدةٍ ولا تنبيه');
      expect(dups['150AB']!.length, 2);
      // ويُميَّزان بآخرِ أربعةٍ من الهاتف — «سالم · سالم» لا يفيد شيئاً.
      expect(dups['150AB'], ['سالم (1234)', 'سالم (5678)']);
    });

    test('يفرّق «الصيغةُ خطأ» عن «مأخوذ» عن «لا مريض»', () {
      repos.patients.upsertLocal({'id': 'سالم', 'name': 'سالم'});
      // 🔴 ثلاثةُ أخطاءٍ لها **ثلاثةُ علاجاتٍ مختلفة** ⇒ لا تُجمع في «فشل».
      expect(
        repos.patients.setFileCodeManually('سالم', '99AB'),
        SetFileCodeOutcome.badFormat,
        reason: 'أقلُّ تسلسلٍ 100',
      );
      expect(
        repos.patients.setFileCodeManually('سالم', '150'),
        SetFileCodeOutcome.badFormat,
        reason: 'رقمٌ بلا لاحقةٍ ليس رقمَ ملف',
      );
      expect(
        repos.patients.setFileCodeManually('سالم', '150AI'),
        SetFileCodeOutcome.badFormat,
        reason: 'I محذوفةٌ لالتباسها بـ1',
      );
      expect(
        repos.patients.setFileCodeManually('لا-أحد', '150AB'),
        SetFileCodeOutcome.noSuchPatient,
      );
    });

    test('كتابةُ الرقمِ الحاليِّ نفسِه = لا عمل', () {
      repos.patients.upsertLocal({
        'id': 'سالم',
        'name': 'سالم',
        'file_code': '150AB',
      });
      expect(
        repos.patients.setFileCodeManually('سالم', '150ab'),
        SetFileCodeOutcome.unchanged,
      );
      expect(codeOf('سالم'), '150AB');
    });

    test('🔴 وضعُ القراءة: لا يُكتب رقمٌ ويُقال السببُ ومخرجُه', () {
      // ══════════════════════════════════════════════════════════════════
      //  اختبارٌ **سلوكيٌّ** لا فحصَ مصدر: أُسقط شاهدُ المصدر أوّلاً ولم
      //  يسقط شيءٌ (كان يطابق سطرَ الاستيراد)، والدرسُ أنّ فحصَ المصدر
      //  يحرس الربطَ ولا يحرس السلوك. فهذا يقيس القاعدةَ نفسَها.
      // ══════════════════════════════════════════════════════════════════
      repos.patients.upsertLocal({'id': 'سالم', 'name': 'سالم'});
      // اشتراكٌ منتهٍ — بتاريخٍ مشتقٍّ من الساعةِ لا مثبَّت.
      db.execute(
        'INSERT OR REPLACE INTO metadata(key, value, updated_at) '
        "VALUES ('license.cache', ?, datetime('now'))",
        [
          jsonEncode({
            'enforce': true,
            'status': 'expired',
            'expires_at': DateTime.now()
                .subtract(const Duration(days: 3))
                .toIso8601String(),
            'features': const <String, Object?>{},
          }),
        ],
      );

      final out = repos.patients.setFileCodeManually('سالم', '150AB');
      expect(
        out,
        SetFileCodeOutcome.readOnly,
        reason: '🔴 كُتب رقمٌ ووضعُ القراءة نافذ',
      );
      expect(codeOf('سالم'), isNull);
      // ورسالتُها تعطي المخرجَ لا الحجبَ وحدَه.
      final msg = fileCodeOutcomeMessage(out, '150AB');
      expect(msg, contains('جدّد'));
    });

    test('🔴 تغييرُ الرقمِ لا يمسّ قرشاً ولا سجلاً', () {
      // القاعدةُ الأولى في المشروع: لا رقمَ ماليَّ يتغيّر بقرش.
      repos.patients.upsertLocal({
        'id': 'سالم',
        'name': 'سالم',
        'file_code': '150AB',
      });
      repos.records.upsertLocal({
        'id': 'r1',
        'name': 'سالم',
        'clinic': 'ع1',
        'date': '2026-01-01',
        'amount': 137.25,
        'paid': 40.75,
      });
      repos.debts.upsertLocal({
        'id': 'd1',
        'name': 'سالم',
        'clinic': 'ع1',
        'total_amount': 500.50,
        'paid_amount': 100.25,
        'remaining': 400.25,
      });
      final beforeRec = jsonEncode(repos.records.getAll());
      final beforeDebt = jsonEncode(repos.debts.getAll());

      expect(
        repos.patients.setFileCodeManually('سالم', '999ZY'),
        SetFileCodeOutcome.replaced,
      );

      expect(
        jsonEncode(repos.records.getAll()),
        beforeRec,
        reason: '🔴 سجلٌّ تغيّر بتغيير رقمِ ملفّ',
      );
      expect(
        jsonEncode(repos.debts.getAll()),
        beforeDebt,
        reason: '🔴 دينٌ تغيّر بتغيير رقمِ ملفّ',
      );
    });

    test('الرقمُ الجديدُ يفتح الملفَّ، والقديمُ لا يفتح شيئاً', () {
      repos.patients.upsertLocal({
        'id': 'سالم',
        'name': 'سالم',
        'file_code': '150AB',
      });
      repos.patients.setFileCodeManually('سالم', '160CD');
      expect(
        repos.patients.byFileCode('160CD').map((r) => r['name']).toList(),
        ['سالم'],
      );
      expect(
        repos.patients.byFileCode('150AB'),
        isEmpty,
        reason: 'الرقمُ القديمُ ما زال يفتح الملفَّ ⇒ رقمان لملفٍّ واحد',
      );
    });

    // ── ⑥ كشفُ التكرار ─────────────────────────────────────────────────
    test('🔴 يكشف رقماً يحمله مريضان — ولا يدمج ولا يغيّر شيئاً', () {
      // هذه هي الحالةُ التي تقع بين جهازَين مقطوعَين عن الشبكة.
      db.execute(
        "INSERT INTO patients(id, name, file_code, _deleted) "
        "VALUES ('سالم','سالم','150AB',0), ('هدى','هدى','150AB',0), "
        "('علي','علي','151CD',0)",
      );

      final dups = repos.patients.duplicateFileCodes();
      expect(dups.keys.toList(), ['150AB']);
      expect(dups['150AB'], ['سالم', 'هدى']);
      // ولا صفَّ تغيّر: الكشفُ قراءةٌ صرفة.
      expect(codeOf('سالم'), '150AB');
      expect(codeOf('هدى'), '150AB');
    });

    test('لا تكرارَ = خريطةٌ فارغة', () {
      repos.patients.upsertLocal({
        'id': 'سالم',
        'name': 'سالم',
        'file_code': '150AB',
      });
      repos.patients.upsertLocal({
        'id': 'هدى',
        'name': 'هدى',
        'file_code': '151CD',
      });
      expect(repos.patients.duplicateFileCodes(), isEmpty);
    });

    test('الملفاتُ بلا رقمٍ ليست تكراراً', () {
      // ⚠️ خطأٌ متوقَّعٌ لو رُشِّح بـ`file_code` بلا فحصِ الفراغ: كلُّ من لا
      //  رقمَ له يبدو حاملاً للرقم «الفارغ» نفسِه ⇒ تنبيهٌ كاذبٌ لـ1400 ملفّ.
      db.execute(
        "INSERT INTO patients(id, name, file_code, _deleted) "
        "VALUES ('أ','أ','',0), ('ب','ب','',0)",
      );
      db.execute("INSERT INTO patients(id, name, _deleted) VALUES ('ج','ج',0)");
      expect(repos.patients.duplicateFileCodes(), isEmpty);
    });

    test('صفٌّ محذوفٌ لا يُنتج تنبيهَ تكرارٍ كاذباً', () {
      repos.patients.upsertLocal({
        'id': 'سالم',
        'name': 'سالم',
        'file_code': '150AB',
      });
      repos.patients.delete('سالم');
      repos.patients.upsertLocal({
        'id': 'هدى',
        'name': 'هدى',
        'file_code': '150AB',
      });
      // الرقمُ **مأخوذٌ** (فلا يُمنح لثالث) لكنه **ليس تعارضاً قائماً**
      // يُقلق المالك: ملفٌّ واحدٌ فقط يحمله حيّاً.
      expect(repos.patients.fileCodeTaken('150AB'), isTrue);
      expect(repos.patients.duplicateFileCodes(), isEmpty);
    });

    test('الترتيبُ ثابتٌ بين العروض — لا قائمةٌ تتراقص', () {
      db.execute(
        "INSERT INTO patients(id, name, file_code, _deleted) VALUES "
        "('د','د','300AA',0), ('هـ','هـ','300AA',0), "
        "('و','و','200AA',0), ('ز','ز','200AA',0)",
      );
      final a = repos.patients.duplicateFileCodes();
      final b = repos.patients.duplicateFileCodes();
      expect(a.keys.toList(), b.keys.toList());
      expect(a.keys.toList(), ['200AA', '300AA']);
    });

    test('otherHoldersOf لا يعدّ المريضَ نفسَه حاملاً آخر', () {
      db.execute(
        "INSERT INTO patients(id, name, file_code, _deleted) VALUES "
        "('سالم','سالم','150AB',0), ('هدى','هدى','150AB',0)",
      );
      // نُقاس عبر المستودع مباشرةً (الدالّةُ غلافُ `ref` على هذا الاستعلام).
      final holders = repos.patients
          .byFileCode('150AB')
          .map((r) => '${r['id']}')
          .where((id) => id != 'سالم')
          .toList();
      expect(holders, ['هدى']);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  الجزءُ الثاني — الرسائل: كلُّ رفضٍ فيه مخرج
  // ══════════════════════════════════════════════════════════════════════
  group('م388/ب — 🔴 حجبٌ بلا مخرجٍ ممنوع', () {
    test('كلُّ رسالةِ رفضٍ تقول ما العمل', () {
      const rejects = [
        SetFileCodeOutcome.badFormat,
        SetFileCodeOutcome.taken,
        SetFileCodeOutcome.noSuchPatient,
        SetFileCodeOutcome.stale,
        SetFileCodeOutcome.readOnly,
        SetFileCodeOutcome.writeFailed,
      ];
      // فعلٌ أمريٌّ واحدٌ على الأقلّ في كلِّ رسالة — لا «فشل» عارية.
      const verbs = [
        'اكتب',
        'ابحث',
        'اختر',
        'أعد',
        'جدّد',
        'أغلق',
        'تحقق',
        'أبلغ',
        'الصيغة',
      ];
      for (final o in rejects) {
        final msg = fileCodeOutcomeMessage(o, '150AB');
        expect(msg.trim(), isNotEmpty);
        expect(
          verbs.any(msg.contains),
          isTrue,
          reason: '🔴 رسالةُ $o تحجب بلا مخرج: «$msg»',
        );
      }
    });

    test('رسالةُ وضعِ القراءة تقول إنّ القراءةَ والتصديرَ يعملان', () {
      final m = fileCodeOutcomeMessage(SetFileCodeOutcome.readOnly, '150AB');
      expect(m, contains('جدّد'));
      expect(m, contains('القراءة'));
    });

    test('🔴 رسالةُ الاستبدالِ تنبّه أنّ البطاقةَ القديمةَ تُبطل', () {
      // وإلا وقف المريضُ ببطاقةٍ لا تفتح شيئاً ولا أحدَ يعرف لماذا.
      final m = fileCodeOutcomeMessage(SetFileCodeOutcome.replaced, '150AB');
      expect(m, contains('القديمة'));
      expect(m, contains('اطبع'));
    });

    test('كلُّ حالةٍ لها رسالةٌ — لا حالةَ صامتة', () {
      for (final o in SetFileCodeOutcome.values) {
        expect(
          fileCodeOutcomeMessage(o, '150AB').trim(),
          isNotEmpty,
          reason: 'الحالةُ $o بلا رسالة',
        );
      }
    });

    test('fileCodeOutcomeIsSuccess تفرّق النجاحَ من الرفض', () {
      expect(fileCodeOutcomeIsSuccess(SetFileCodeOutcome.assigned), isTrue);
      expect(fileCodeOutcomeIsSuccess(SetFileCodeOutcome.replaced), isTrue);
      expect(fileCodeOutcomeIsSuccess(SetFileCodeOutcome.unchanged), isTrue);
      for (final o in [
        SetFileCodeOutcome.badFormat,
        SetFileCodeOutcome.taken,
        SetFileCodeOutcome.noSuchPatient,
        SetFileCodeOutcome.stale,
        SetFileCodeOutcome.readOnly,
        SetFileCodeOutcome.writeFailed,
      ]) {
        expect(fileCodeOutcomeIsSuccess(o), isFalse, reason: '$o');
      }
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  الجزءُ الثالث — تجربةٌ تعمل، لا دالّةٌ مختبَرةٌ فقط (مطلبُ المالك)
  // ══════════════════════════════════════════════════════════════════════
  group('م388/ج — البطاقةُ تُفتح من ترويسة الملفّ فعلاً', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('m388ui_'));
    tearDown(() {
      debugForceDesktopUi = null;
      tmp.deleteSync(recursive: true);
    });

    Future<ProviderContainer> bootProfile(
      WidgetTester tester, {
      String? code,
      bool desktop = false,
      List<({String id, String code})> extra = const [],
    }) async {
      debugForceDesktopUi = desktop;
      tester.view.physicalSize = desktop
          ? const Size(1400, 900)
          : const Size(420, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final s = ProviderContainer(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
        ],
      );
      final auth = s.read(authServiceProvider);
      await auth.register('doc@clinic.ly', 'secret12');
      await auth.login('doc@clinic.ly', 'secret12', remember: true);
      final repos = s.read(reposProvider);
      repos.settings.set('app.config', {
        'centerName': 'م',
        'clinics': ['ع1'],
        'services': ['حشو'],
        'payments': ['كاش'],
      });
      repos.patients.upsertLocal({
        'id': 'سالم',
        'name': 'سالم',
        'file_code': ?code,
      });
      for (final e in extra) {
        repos.patients.upsertLocal({
          'id': e.id,
          'name': e.id,
          'file_code': e.code,
        });
      }
      s.dispose();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            staffAdminSession(),
            dbDirProvider.overrideWithValue(tmp.path),
          ],
          child: const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: PatientProfileScreen(patientName: 'سالم', clinic: 'ع1'),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      return ProviderScope.containerOf(
        tester.element(find.byType(PatientProfileScreen)),
        listen: false,
      );
    }

    Future<void> openManual(WidgetTester tester) async {
      final target = find.byKey(const Key('pp-file-code-edit-target'));
      expect(target, findsOneWidget);
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(target);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('file-code-manual')), findsOneWidget);
    }

    testWidgets('🔴 مسلكُ الكتابةِ اليدويّةِ موجودٌ ولمَن له رقمٌ ولمَن لا', (
      tester,
    ) async {
      await bootProfile(tester);
      expect(
        find.byKey(const Key('pp-file-code-edit-target')),
        findsOneWidget,
        reason: 'ملفٌّ بلا رقمٍ ولا مسلكَ لكتابة رقمِ بطاقةٍ مطبوعة',
      );
    });

    testWidgets('ولمَن له رقمٌ سلفاً — مطلبُ «يمكن تعديل الكود»', (
      tester,
    ) async {
      await bootProfile(tester, code: '150AB');
      expect(find.byKey(const Key('pp-file-code-edit-target')), findsOneWidget);
      // ولمسُ الرقمِ نفسِه يبقى للطباعة — الفعلان لا يُخلطان.
      expect(find.byKey(const Key('pp-file-code')), findsOneWidget);
    });

    testWidgets('🔴 وعلى المكتب أيضاً — تحقّقُ م240', (tester) async {
      await bootProfile(tester, code: '150AB', desktop: true);
      expect(
        find.byKey(const Key('pp-file-code-edit-target')),
        findsOneWidget,
        reason: '🔴 المكتبُ بلا مسلكِ تعديلٍ ⇒ نصفُ المستخدمين محجوبون',
      );
    });

    testWidgets('لمسُه يفتح البطاقةَ وفيها حقلُ الرقم', (tester) async {
      await bootProfile(tester);
      await openManual(tester);
      expect(find.byKey(const Key('file-code-manual')), findsOneWidget);
      expect(find.byKey(const Key('file-code-manual-field')), findsOneWidget);
    });

    testWidgets('كتابةُ رقمٍ حرٍّ تمنحه فعلاً', (tester) async {
      final c = await bootProfile(tester);
      await openManual(tester);
      await tester.enterText(
        find.byKey(const Key('file-code-manual-field')),
        '150ab',
      );
      await tester.tap(find.byKey(const Key('file-code-manual-ok')));
      await tester.pumpAndSettle();
      expect(
        c.read(reposProvider).patients.getById('سالم')?['file_code'],
        '150AB',
      );
    });

    testWidgets('🔴 رقمٌ مأخوذٌ يُرفض برسالةٍ فيها مخرجٌ — ولا يُكتب', (
      tester,
    ) async {
      final c = await bootProfile(tester, extra: [(id: 'هدى', code: '150AB')]);
      await openManual(tester);
      await tester.enterText(
        find.byKey(const Key('file-code-manual-field')),
        '150AB',
      );
      await tester.tap(find.byKey(const Key('file-code-manual-ok')));
      await tester.pumpAndSettle();
      expect(
        c.read(reposProvider).patients.getById('سالم')?['file_code'],
        anyOf(isNull, ''),
        reason: '🔴 رقمٌ مأخوذٌ كُتب ⇒ رقمٌ واحدٌ يفتح ملفَّين',
      );
      expect(find.textContaining('مأخوذ'), findsWidgets);
    });

    testWidgets('🔴 استبدالُ رقمٍ قائمٍ يطلب تأكيداً يذكر البطاقةَ المطبوعة', (
      tester,
    ) async {
      final c = await bootProfile(tester, code: '150AB');
      await openManual(tester);
      await tester.enterText(
        find.byKey(const Key('file-code-manual-field')),
        '160CD',
      );
      await tester.tap(find.byKey(const Key('file-code-manual-ok')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('file-code-manual-confirm')),
        findsOneWidget,
        reason: '🔴 رقمٌ استُبدل في صمتٍ ⇒ بطاقةُ المريض تُبطل بلا علمِه',
      );
      expect(find.textContaining('البطاقة المطبوعة'), findsOneWidget);
      // ولم يُكتب شيءٌ قبل التأكيد.
      expect(
        c.read(reposProvider).patients.getById('سالم')?['file_code'],
        '150AB',
      );
    });

    testWidgets('«تراجع» في التأكيد يترك الرقمَ كما هو', (tester) async {
      final c = await bootProfile(tester, code: '150AB');
      await openManual(tester);
      await tester.enterText(
        find.byKey(const Key('file-code-manual-field')),
        '160CD',
      );
      await tester.tap(find.byKey(const Key('file-code-manual-ok')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('file-code-manual-confirm-no')));
      await tester.pumpAndSettle();
      expect(
        c.read(reposProvider).patients.getById('سالم')?['file_code'],
        '150AB',
      );
    });

    testWidgets('و«نعم» يغيّره', (tester) async {
      final c = await bootProfile(tester, code: '150AB');
      await openManual(tester);
      await tester.enterText(
        find.byKey(const Key('file-code-manual-field')),
        '160CD',
      );
      await tester.tap(find.byKey(const Key('file-code-manual-ok')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('file-code-manual-confirm-yes')));
      await tester.pumpAndSettle();
      expect(
        c.read(reposProvider).patients.getById('سالم')?['file_code'],
        '160CD',
      );
    });

    testWidgets('المنحُ لأوّل مرّةٍ **لا** يطلب تأكيداً — لا شيءَ يُبطل', (
      tester,
    ) async {
      await bootProfile(tester);
      await openManual(tester);
      await tester.enterText(
        find.byKey(const Key('file-code-manual-field')),
        '150AB',
      );
      await tester.tap(find.byKey(const Key('file-code-manual-ok')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('file-code-manual-confirm')),
        findsNothing,
        reason: 'تأكيدٌ بلا سببٍ يُدرَّب المستخدمُ على النقرِ بلا قراءة',
      );
    });

    testWidgets(
      '🔴 وحين يتكرّر الرقمُ تُظهر البطاقةُ التنبيهَ — بلا زرِّ دمج',
      (tester) async {
        await bootProfile(
          tester,
          code: '150AB',
          extra: [(id: 'هدى', code: '150AB')],
        );
        await openManual(tester);
        expect(find.byKey(const Key('file-code-manual-dup')), findsOneWidget);
        expect(find.textContaining('هدى'), findsWidgets);
        expect(find.textContaining('لن يُدمج'), findsOneWidget);
        // 🔴 وصفرُ أزرارِ دمجٍ — قرارُ المالك: «دون دمجٍ تلقائيٍّ للملفّات».
        expect(find.widgetWithText(TextButton, 'دمج'), findsNothing);
        expect(find.textContaining('ادمج'), findsNothing);
      },
    );

    testWidgets('«إلغاء» لا يكتب شيئاً', (tester) async {
      final c = await bootProfile(tester);
      await openManual(tester);
      await tester.enterText(
        find.byKey(const Key('file-code-manual-field')),
        '150AB',
      );
      await tester.tap(find.byKey(const Key('file-code-manual-cancel')));
      await tester.pumpAndSettle();
      expect(
        c.read(reposProvider).patients.getById('سالم')?['file_code'],
        anyOf(isNull, ''),
      );
    });

    testWidgets('صيغةٌ خاطئةٌ تُرفض برسالةٍ تشرح الصيغةَ ولا تُكتب', (
      tester,
    ) async {
      final c = await bootProfile(tester);
      await openManual(tester);
      await tester.enterText(
        find.byKey(const Key('file-code-manual-field')),
        'abc',
      );
      await tester.tap(find.byKey(const Key('file-code-manual-ok')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('102AB'),
        findsWidgets,
        reason: 'الرفضُ بلا مثالٍ يجعل المالكَ يجرّب عشواءً',
      );
      expect(
        c.read(reposProvider).patients.getById('سالم')?['file_code'],
        anyOf(isNull, ''),
      );
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  الجزءُ الثالث/ب — لوحةُ «أرقام الملفّات»: تعرض ولا تحسم
  // ══════════════════════════════════════════════════════════════════════
  group('م388/هـ — لوحةُ التنبيه', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('m388p_'));
    tearDown(() {
      debugForceDesktopUi = null;
      tmp.deleteSync(recursive: true);
    });

    Future<void> bootPanel(
      WidgetTester tester, {
      required List<({String id, String? code})> people,
      bool desktop = false,
    }) async {
      debugForceDesktopUi = desktop;
      tester.view.physicalSize = desktop
          ? const Size(1400, 900)
          : const Size(420, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final s = ProviderContainer(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
        ],
      );
      final auth = s.read(authServiceProvider);
      await auth.register('doc@clinic.ly', 'secret12');
      await auth.login('doc@clinic.ly', 'secret12', remember: true);
      final repos = s.read(reposProvider);
      repos.settings.set('app.config', {
        'centerName': 'م',
        'clinics': ['ع1'],
        'services': ['حشو'],
        'payments': ['كاش'],
      });
      for (final e in people) {
        repos.patients.upsertLocal({
          'id': e.id,
          'name': e.id,
          if (e.code != null) 'file_code': e.code,
        });
      }
      s.dispose();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            staffAdminSession(),
            dbDirProvider.overrideWithValue(tmp.path),
          ],
          child: const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(body: FileCodesSection()),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('🔴 تعرض عددَ الأرقامِ المتكرّرةِ وأسماءَ حاملِيها', (
      tester,
    ) async {
      await bootPanel(
        tester,
        people: [
          (id: 'سالم', code: '150AB'),
          (id: 'هدى', code: '150AB'),
          (id: 'علي', code: '151CD'),
        ],
      );
      expect(find.byKey(const Key('fc-dup-150AB')), findsOneWidget);
      expect(find.text('الرقم 150AB'), findsOneWidget);
      // بطاقة الحامل أصبحت تُظهر الاسم مع الهاتف/الرقم كي لا يُخلط
      // الاسم بمُعرّف الصف؛ نتحقق من الحاملين الفعليين لا من كلمةٍ منفردة.
      expect(find.textContaining('سالم\nالهاتف:'), findsOneWidget);
      expect(find.textContaining('هدى\nالهاتف:'), findsOneWidget);
      // ورقمٌ غيرُ مكرّرٍ لا يظهر أصلاً — لا ضجيج.
      expect(find.byKey(const Key('fc-dup-151CD')), findsNothing);
    });

    testWidgets('🔴 وصفرُ أزرارِ دمجٍ أو حذفٍ في اللوحة كلِّها', (
      tester,
    ) async {
      await bootPanel(
        tester,
        people: [(id: 'سالم', code: '150AB'), (id: 'هدى', code: '150AB')],
      );
      // ══════════════════════════════════════════════════════════════
      //  🔴 **تحديثُ مرحلةٍ لا إضعافُ حارس** (م389)
      // ══════════════════════════════════════════════════════════════
      //  كان قرارُ المرحلة ٢: «إخبارٌ فقط، بلا أيِّ دمج» — وحرسه هذا
      //  الاختبارُ فعلاً. ثمّ أمر المالكُ بالمرحلة ٣ ⇒ صار الدمجُ **متاحاً
      //  بيده** بزرٍّ صريحٍ باختيارِه للرقمِ الباقي وبقابليّةِ فكّ.
      //
      //  فالمحروسُ الآن **أدقُّ لا أضعف**: يبقى ممنوعاً كلُّ فعلٍ **حاسمٍ
      //  بلا رجعة** في هذه اللوحة — «احذف» و«وحّد» — ويبقى مسموحاً
      //  «دمج الملفين» وحدَه لأنه **يُفكّ**. ولو عاد زرُّ حذفٍ يوماً
      //  لسقط هذا الحارسُ كما يجب.
      //
      // 🔴 **تصحيحُ ادّعاءٍ منّي**: كُتب هذا الحارسُ أوّلاً يمنع **نصَّ**
      //  «دمج» في اللوحة كلِّها — فسقط، لأنّ جملةَ الطمأنةِ نفسَها تقول
      //  «لم يُدمج شيء ولن يُدمج تلقائياً». والادّعاءُ كان خاطئاً لا الكود:
      //  المطلوبُ منعُ **زرِّ فعلٍ** لا منعُ الكلمة — وإسكاتُ الكلمة كان
      //  سيحذف الطمأنةَ التي هي جوهرُ هذه المرحلة.
      const bannedActions = ['ادمج', 'وحّد', 'احذف', 'حذف الملف'];
      for (final t in bannedActions) {
        for (final f in [
          find.widgetWithText(TextButton, t),
          find.widgetWithText(ElevatedButton, t),
          find.widgetWithText(OutlinedButton, t),
          find.widgetWithText(FilledButton, t),
        ]) {
          expect(
            f,
            findsNothing,
            reason: '🔴 اللوحةُ فيها زرُّ «$t» في مرحلةِ الإخبار',
          );
        }
      }
      // وزرُّ الفعلِ الوحيدُ المسموحُ في البطاقة هو «دمج الملفين» —
      // ولا ثانيَ له. (حارسُ العددِ في م389 يتحقّق أنه واحدٌ لا أكثر.)
      final btns = find.descendant(
        of: find.byKey(const Key('fc-dup-150AB')),
        matching: find.byType(TextButton),
      );
      expect(btns, findsOneWidget);
      expect(find.widgetWithText(TextButton, 'دمج الملفين'), findsOneWidget);
      expect(find.byKey(const Key('fc-dup-note')), findsOneWidget);
    });

    testWidgets('لا تكرارَ ⇒ تقول ذلك صريحاً لا تسكت', (tester) async {
      await bootPanel(
        tester,
        people: [(id: 'سالم', code: '150AB'), (id: 'هدى', code: '151CD')],
      );
      expect(find.byKey(const Key('fc-dup-count')), findsOneWidget);
      expect(
        find.textContaining('لا رقم مكرر'),
        findsOneWidget,
        reason: 'شاشةٌ فارغةٌ تُقرأ «تعطّلت» لا «كلُّ شيءٍ سليم»',
      );
    });

    testWidgets('تعرض عددَ الملفاتِ بلا رقمٍ وزرَّ ترقيمها', (tester) async {
      await bootPanel(
        tester,
        people: [
          (id: 'سالم', code: '150AB'),
          (id: 'هدى', code: null),
          (id: 'علي', code: null),
        ],
      );
      expect(find.text('ملفات بلا رقم: 2'), findsOneWidget);
      expect(find.byKey(const Key('fc-assign-rest')), findsOneWidget);
    });

    testWidgets('وزرُّ الترقيمِ يُرقّمها فعلاً', (tester) async {
      await bootPanel(
        tester,
        people: [(id: 'هدى', code: null), (id: 'علي', code: null)],
      );
      await tester.tap(find.byKey(const Key('fc-assign-rest')));
      await tester.pumpAndSettle();
      expect(find.text('كل الملفات لها أرقام'), findsOneWidget);
    });

    testWidgets('🔴 وعلى المكتب أيضاً — تحقّقُ م240', (tester) async {
      await bootPanel(
        tester,
        people: [(id: 'سالم', code: '150AB'), (id: 'هدى', code: '150AB')],
        desktop: true,
      );
      expect(
        find.byKey(const Key('fc-dup-150AB')),
        findsOneWidget,
        reason: '🔴 المكتبُ بلا لوحةِ تنبيهٍ ⇒ نصفُ الاستعمالِ أعمى',
      );
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  الجزءُ الرابع — حرّاسُ مصدرٍ: الربطُ قائمٌ ولا دمجَ تسلَّل
  // ══════════════════════════════════════════════════════════════════════
  group('م388/د — حرّاسُ الربطِ وحدُّ «لا دمج»', () {
    const profile = 'lib/features/patients/patient_profile_screen.dart';
    const manual = 'lib/features/patients/file_code_manual.dart';
    const dups = 'lib/features/patients/file_code_duplicates.dart';
    const settings = 'lib/features/settings/settings_screen.dart';

    test('🔴 ترويسةُ الملفِّ تنادي بطاقةَ الكتابةِ اليدويّة', () {
      final s = liveCode(profile);
      expect(
        s,
        contains('showManualFileCodeSheet('),
        reason: '🔴 البطاقةُ مبنيّةٌ ولا زرَّ يفتحها ⇒ ميزةٌ لا يراها أحد',
      );
      expect(s, contains("Key('pp-file-code-edit-target')"));
    });

    test('🔴 لوحةُ أرقامِ الملفّاتِ مركَّبةٌ في الإعدادات فعلاً', () {
      final s = liveCode(settings);
      expect(
        s,
        contains('FileCodesSection()'),
        reason: '🔴 لوحةٌ مبنيّةٌ ولا مسلكَ إليها',
      );
      expect(s, contains("id: 'filecodes'"));
    });

    test('🔴 صفرُ دمجٍ في مصدرِ هذه المرحلة', () {
      // قرارُ المالك: «دون دمجٍ تلقائيٍّ للملفّات». والحارسُ على **المصدر**
      // لا على الواجهةِ وحدَها: نداءُ نقلِ سجلاتٍ لا يظهر في شجرةِ الودجات.
      for (final f in [manual, dups]) {
        final s = liveCode(f);
        for (final banned in [
          'mergePatients',
          'moveRecords',
          'records.updateLocal',
          'debts.updateLocal',
          'patients.delete(',
        ]) {
          expect(
            s.contains(banned),
            isFalse,
            reason: '🔴 $f يحوي «$banned» — دمجٌ تسلَّل إلى مرحلةِ الإخبار',
          );
        }
      }
    });

    test('🔴 وضعُ القراءةِ محروسٌ قبل الكتابةِ لا بعدها', () {
      // 🔴 **تصحيحُ حارسٍ منّي**: كان يبحث عن `blockedByReadOnly` مجرّداً —
      //  فطابق **سطرَ الاستيراد** في أعلى الملفّ، فبقي «قبل الكتابة» دائماً
      //  ولو نُزع النداءُ كلُّه. وهو بعينه فخُّ «وجد التعريفَ لا النداء»
      //  الذي وقعتُ فيه في م384 مرّتين. ⇒ يُبحث عن **شكلِ النداء** بوسائطه.
      final s = liveCode(manual);
      final guard = s.indexOf('blockedByReadOnly(context, ref)');
      final write = s.indexOf('repos.patients.setFileCodeManually(');
      expect(guard, greaterThan(-1), reason: 'لا نداءَ لحارسِ وضعِ القراءة');
      expect(write, greaterThan(-1));
      expect(
        guard,
        lessThan(write),
        reason: '🔴 الحارسُ بعد الكتابةِ ⇒ يكتب ثمّ يعتذر',
      );
    });

    test('🔴 التأكيدُ قبل الكتابةِ لا بعدها', () {
      final s = liveCode(manual);
      expect(
        s.indexOf("Key('file-code-manual-confirm')"),
        lessThan(s.indexOf('repos.patients.setFileCodeManually(')),
        reason: '🔴 يُكتب ثمّ يُسأل ⇒ التأكيدُ زينةٌ لا حماية',
      );
    });

    test('لوحةُ التكرارِ تقول صريحاً إنّ شيئاً لا يُدمج', () {
      expect(
        liveCode(dups),
        contains('لن يُدمج تلقائياً'),
        reason: 'المالكُ يرى تعارضاً بلا طمأنةٍ أنّ حسابَه لم يُمسّ',
      );
    });

    test('الكشفُ لا يُنادى في build متكرّر', () {
      // ⚠️ مسحُ ١٥٠٠ صفٍّ مع كلِّ إطارٍ يُجمِّد الشاشة.
      final s = liveCode(dups);
      final inBuild = s.substring(s.indexOf('Widget build('));
      expect(
        inBuild.contains('duplicateFileCodes()'),
        isFalse,
        reason: '🔴 مسحٌ كاملٌ داخل build ⇒ شاشةٌ تتلجلج عند المالك',
      );
    });
  });
}
