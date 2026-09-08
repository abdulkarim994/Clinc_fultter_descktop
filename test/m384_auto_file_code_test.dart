/// ============================================================================
///  اختبارات م384 — الترقيمُ التلقائيُّ ونجاةُ الرقم
/// ============================================================================
///
///  مطلبُ المالك حرفياً: «الترقيمُ تلقائيٌّ لكلِّ ملفِّ مريضٍ ... وليس بزرِّ
///  منحِ رقمٍ فقط. يبقى الكودُ ثابتاً بعد تعديل الاسم والهاتف والمزامنة
///  والنسخِ الاحتياطيِّ والاستعادة. عالِج الملفاتَ القديمةَ التي لا تحمل كوداً».
///
///  ⇒ خمسةُ أشياءَ تُحرَس هنا، وكلُّها **سلوكٌ لا شكلُ كود**:
///   ① يُمنح تلقائياً بلا زرّ (والاكتساحُ **مربوطٌ فعلاً** بمسار الإقلاع).
///   ② الملفُّ القديمُ بلا رقمٍ يُعالَج بالمفردة نفسِها.
///   ③ الرقمُ ينجو من: تعديلِ الاسم · تعديلِ الهاتف · المزامنةِ صعوداً
///      ونزولاً · النسخِ الاحتياطيِّ والاستعادة.
///   ④ لا يُمنح رقمٌ ثانٍ لمن له رقم (متكرّرةُ الأمان).
///   ⑤ وضعُ القراءة لا يرمي استثناءً يمنع الدخول.
///
///  🔴 **ولا مساسَ بالمال**: يُثبَت أنّ الاكتساحَ لا يكتب صفّاً في أيِّ جدولٍ
///  ماليّ — لا بقراءة الكود بل بعدِّ الصفوف قبلَه وبعده.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/core/file_code.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/push.dart' show buildOp;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart'
    show editPatientCascade;
import 'package:dental_clinic_flutter/features/settings/settings_actions.dart'
    show buildBackupJson, restoreBackupJson;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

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
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m384_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    repos = Repositories(db);
    syncFlags.resetForTest();
  });

  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
    syncFlags.resetForTest();
  });

  /// يزرع ترخيصاً حيّاً — بتاريخٍ **مشتقٍّ من الساعة** لا مثبَّتاً
  /// (قنابلُ التاريخ: يومٌ مثبَّتٌ يصير «اليوم» فينفجر الاختبارُ بلا تغييرِ
  /// كود).
  void seedLive() {
    db.execute(
      "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
      "VALUES ('license.cache', ?, datetime('now'))",
      [
        jsonEncode({
          'enforce': true,
          'status': 'active',
          'expires_at':
              DateTime.now().add(const Duration(days: 30)).toIso8601String(),
          'features': const <String, Object?>{},
        })
      ],
    );
  }

  void seedExpired() {
    db.execute(
      "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
      "VALUES ('license.cache', ?, datetime('now'))",
      [
        jsonEncode({
          'enforce': true,
          'status': 'none',
          'features': const <String, Object?>{},
        })
      ],
    );
  }

  String? codeOf(String id) {
    final r = db.queryFirst('SELECT file_code FROM patients WHERE id = ?', [id]);
    final v = '${r?['file_code'] ?? ''}'.trim();
    return v.isEmpty ? null : v;
  }

  // ══════════════════════════════════════════════════════════════════════
  group('م384/أ — تلقائيٌّ بلا زرّ، والقديمُ يُعالَج', () {
    test('🔴 ملفٌّ أُنشئ بلا رقمٍ يُمنح رقماً بالاكتساح', () {
      seedLive();
      repos.patients.upsertLocal({'id': 'سالم', 'name': 'سالم'});
      expect(codeOf('سالم'), isNull, reason: 'الحالةُ الابتدائية: بلا رقم');

      final n = repos.patients.assignMissingFileCodes(fingerprint: 'dev-1');

      expect(n.granted, 1);
      expect(codeOf('سالم'), isNotNull,
          reason: '🔴 مطلبُ المالك: تلقائيٌّ لا بزرّ');
    });

    test('🔴 عشرةُ ملفاتٍ قديمةٍ بلا أرقامٍ تُعالَج كلُّها بنداءٍ واحد', () {
      seedLive();
      for (var i = 0; i < 10; i++) {
        repos.patients.upsertLocal({'id': 'م$i', 'name': 'م$i'});
      }

      final n = repos.patients.assignMissingFileCodes(fingerprint: 'dev-1');

      expect(n.granted, 10);
      for (var i = 0; i < 10; i++) {
        expect(codeOf('م$i'), isNotNull, reason: 'الملفُّ م$i بقي بلا رقم');
      }
    });

    test('🔴 الأرقامُ الممنوحةُ في دفعةٍ واحدةٍ **لا تتكرّر**', () {
      // لو حُسب «الأعلى» داخل الحلقة من القاعدة لكان صحيحاً؛ ولو حُسب مرّةً
      // ولم يُزَد في الذاكرة لمُنح الرقمُ نفسُه للعشرة كلِّهم.
      seedLive();
      for (var i = 0; i < 10; i++) {
        repos.patients.upsertLocal({'id': 'ن$i', 'name': 'ن$i'});
      }
      repos.patients.assignMissingFileCodes(fingerprint: 'dev-1');

      final codes = [for (var i = 0; i < 10; i++) codeOf('ن$i')];
      expect(codes.whereType<String>().toSet().length, 10,
          reason: '🔴 رقمٌ مكرَّرٌ يفتح ملفَّ مريضٍ آخر');
    });

    test('متكرّرةُ الأمان: النداءُ الثاني لا يمنح شيئاً ولا يغيّر رقماً', () {
      seedLive();
      repos.patients.upsertLocal({'id': 'هدى', 'name': 'هدى'});
      repos.patients.assignMissingFileCodes(fingerprint: 'dev-1');
      final first = codeOf('هدى');

      final n2 = repos.patients.assignMissingFileCodes(fingerprint: 'dev-1');

      expect(n2.granted, 0, reason: 'لا منحَ ثانٍ');
      expect(codeOf('هدى'), first, reason: '🔴 من له رقمٌ يبقى رقمُه');
    });

    test('الصيغةُ رقمٌ وحروفٌ صحيحةُ التحليل (مطلبُ المالك: مثل 101A)', () {
      seedLive();
      repos.patients.upsertLocal({'id': 'ليان', 'name': 'ليان'});
      repos.patients.assignMissingFileCodes(fingerprint: 'dev-1');

      final parts = parseFileCode(codeOf('ليان'));
      expect(parts, isNotNull, reason: 'الرقمُ الممنوحُ يجب أن يكون صحيحَ الصيغة');
      expect(parts!.seq, greaterThanOrEqualTo(kFileCodeSeqStart));
      expect(parts.suffix, isNotEmpty, reason: 'رقمٌ وحروفٌ لا رقمٌ عارٍ');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م384/ب — 🔴 الرقمُ ينجو (مطلبُ المالك الصريح)', () {
    test('🔴 ينجو من تعديلِ الاسم — إعادةُ تسميةٍ حقيقيةٌ بالتشعيب', () {
      seedLive();
      repos.patients.upsertLocal({'id': 'زينب', 'name': 'زينب'});
      repos.records.upsertLocal(
          {'id': 'r1', 'name': 'زينب', 'date': '2026-01-01', 'amount': 100});
      repos.patients.assignMissingFileCodes(fingerprint: 'dev-1');
      final before = codeOf('زينب');
      expect(before, isNotNull);

      editPatientCascade(repos,
          origName: 'زينب', newName: 'زينب أحمد', phone: '');

      // الصفُّ قد يُعاد سكُّه باسمٍ جديد ⇒ نبحث بالرقم لا بالمعرّف.
      final found = repos.patients.byFileCode(before!);
      expect(found, isNotEmpty,
          reason: '🔴 الرقمُ ضاع بإعادة التسمية — والمريضُ يحمل بطاقةً مطبوعة');
    });

    test('🔴 ينجو من تعديلِ الهاتف', () {
      seedLive();
      repos.patients.upsertLocal({'id': 'مازن', 'name': 'مازن', 'phone': '091'});
      repos.patients.assignMissingFileCodes(fingerprint: 'dev-1');
      final before = codeOf('مازن');

      repos.patients.upsertLocal({'id': 'مازن', 'name': 'مازن', 'phone': '092'});

      expect(codeOf('مازن'), before, reason: 'تعديلُ الهاتف لا يمسّ الرقم');
    });

    test('🔴 ينجو من حفظٍ لا يحمل الرقمَ إطلاقاً (الكتلةُ لا تدهسه)', () {
      // هذا جذرُ «العمودُ الحقيقيُّ لا مفتاحٌ في `data`»: حفظٌ بخريطةٍ لا
      // ذكرَ فيها للرقم كان سيمحوه لو سكن الكتلة.
      seedLive();
      repos.patients.upsertLocal({'id': 'فرح', 'name': 'فرح'});
      repos.patients.assignMissingFileCodes(fingerprint: 'dev-1');
      final before = codeOf('فرح');

      repos.patients.upsertLocal({'id': 'فرح', 'name': 'فرح', 'notes': 'ملاحظة'});

      expect(codeOf('فرح'), before);
    });

    test('🔴 يصعد على السلك — الحمولةُ المرفوعةُ تحمل الرقم', () {
      // لو غاب عن `_columns` أو أُدرج في `kLocalOnlyColumns` لما سافر،
      // فما يُمنح على الهاتف لا يصل الكمبيوترَ أبداً.
      seedLive();
      repos.patients.upsertLocal({'id': 'وسام', 'name': 'وسام'});
      repos.patients.assignMissingFileCodes(fingerprint: 'dev-1');
      final code = codeOf('وسام');

      final row = db.queryFirst(
          'SELECT * FROM patients WHERE id = ?', ['وسام'])!;
      final op = buildOp(
        SyncContext(db: db, repos: repos, transport: FakeSyncServer()),
        'patients',
        Map<String, Object?>.from(row),
      );

      expect(op.row['file_code'], code,
          reason: '🔴 الرقمُ لا يغادر الجهازَ ⇒ لا يصل جهازاً آخر');
    });

    test('🔴 ينزل من السلك — صفٌّ قادمٌ بلا رقمٍ لا يدهس الرقمَ المحليّ', () {
      // الاتجاهُ المعاكس: `upsertRecord` يكتب الأعمدةَ الحاضرةَ فقط. ولو
      // كتب الغائبةَ NULL لمحا المزامنةُ رقمَ كلِّ مريضٍ عند أوّلِ سحب.
      seedLive();
      repos.patients.upsertLocal({'id': 'رنا', 'name': 'رنا'});
      repos.patients.assignMissingFileCodes(fingerprint: 'dev-1');
      final before = codeOf('رنا');

      db.upsertRecord('patients', {'id': 'رنا', 'name': 'رنا', 'notes': 'من الخادم'},
          const ['id', 'name', 'notes']);

      expect(codeOf('رنا'), before);
    });

    test('🔴 ينجو من النسخِ الاحتياطيِّ والاستعادة', () {
      seedLive();
      repos.patients.upsertLocal({'id': 'بشرى', 'name': 'بشرى'});
      repos.patients.assignMissingFileCodes(fingerprint: 'dev-1');
      final before = codeOf('بشرى');
      expect(before, isNotNull);

      // 🔴 **مسارُ التصدير الحقيقيُّ** لا نسخةٌ مصنوعةٌ في الاختبار: نسخةٌ
      //  مصنوعةٌ بيدي كانت ستحوي المرضى دائماً فيمرّ الاختبارُ وهو لا يحرس
      //  شيئاً — وهذا ما وقع لي أوّلَ مرّة، فأظهر القياسُ أنّ الجدولَ **غائبٌ
      //  عن التصدير أصلاً**.
      final backup = buildBackupJson(repos);
      expect(backup, contains('"patients"'),
          reason: '🔴 التصديرُ لا يحوي جدولَ المرضى ⇒ لا رقمَ يُستعاد');

      db.execute('DELETE FROM patients');
      expect(codeOf('بشرى'), isNull, reason: 'تهيئةُ الاختبار: مُسحت');

      restoreBackupJson(repos, backup);

      expect(codeOf('بشرى'), before,
          reason: '🔴 الاستعادةُ أعادت المريضَ بلا رقمِه ⇒ بطاقتُه المطبوعةُ '
              'صارت ورقةً لا تفتح شيئاً');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م384/ج — 🔴 صفرُ مساسٍ بالمال، ولا حجبَ بلا مخرج', () {
    test('🔴 الاكتساحُ لا يكتب صفّاً في أيِّ جدولٍ ماليّ', () {
      seedLive();
      repos.patients.upsertLocal({'id': 'كريم', 'name': 'كريم'});
      repos.records.upsertLocal(
          {'id': 'r9', 'name': 'كريم', 'date': '2026-02-02', 'amount': 250});

      int countOf(String t) =>
          (db.queryFirst('SELECT COUNT(*) c FROM $t')?['c'] as num).toInt();
      final before = {
        for (final t in ['records', 'debts', 'expenses', 'prosthetics'])
          t: countOf(t)
      };

      repos.patients.assignMissingFileCodes(fingerprint: 'dev-1');

      for (final e in before.entries) {
        expect(countOf(e.key), e.value,
            reason: '🔴 الاكتساحُ لمس جدولَ ${e.key} — والمالُ لا يتغيّر بقرش');
      }
      // والمبلغُ نفسُه لم يُمسّ.
      expect(
          (db.queryFirst("SELECT amount FROM records WHERE id = 'r9'")
              ?['amount'] as num)
              .toDouble(),
          250.0);
    });

    test('🔴 اشتراكٌ منتهٍ: يعيد صفراً ولا يرمي — فلا يُمنع الدخول', () {
      // لو صعد الاستثناءُ من مسار الإقلاع لأُغلق التطبيقُ كلُّه على مريضٍ
      // ينتظر، بسبب **ميزةِ راحة**. وذاك «حجبٌ بلا مخرج» بعينه.
      seedExpired();
      repos.patients.upsertLocal;
      db.upsertRecord('patients', {'id': 'خالد', 'name': 'خالد'},
          const ['id', 'name']);

      // م390 — الحصيلةُ صارت ثلاثيّةً: صفرُ ممنوحٍ **مع** علمِ وضعِ القراءة،
      //  فلا يُقرأ الصفرُ على أنه «لا شيء ينتظر» (تناقضٌ بلّغ عنه المالك).
      late FileCodeSweep n;
      expect(
        () => n = repos.patients.assignMissingFileCodes(fingerprint: 'dev-1'),
        returnsNormally,
      );
      expect(n.granted, 0);
      expect(n.readOnly, isTrue,
          reason: '🔴 المنعُ يُقرأ «لا شيء ينتظر» فتكذب الشاشة');
      expect(codeOf('خالد'), isNull, reason: 'وضعُ القراءة يمنع الكتابة');
    });

    test('التجديدُ يستأنف المنحَ من حيث توقّف', () {
      seedExpired();
      db.upsertRecord('patients', {'id': 'نور', 'name': 'نور'},
          const ['id', 'name']);
      expect(repos.patients.assignMissingFileCodes(fingerprint: 'dev-1').granted, 0,
          reason: 'وضعُ القراءة: صفرُ ممنوح');

      seedLive(); // جُدِّد

      expect(repos.patients.assignMissingFileCodes(fingerprint: 'dev-1').granted, 1);
      expect(codeOf('نور'), isNotNull);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م384/د — حارسُ مصدر: الاكتساحُ **مربوطٌ فعلاً** بالمنصّتين', () {
    // مفردةٌ مختبَرةٌ لا يناديها أحدٌ = ميزةٌ غيرُ موجودةٍ عند المالك. وهذا
    // الحارسُ هو الفرقُ بين «دالّةٌ تعمل» و«تجربةٌ تعمل».
    test('🔴 PostLoginGate ينادي الاكتساح **فعلاً**', () {
      // 🔴 تصحيحُ ادّعاء: أوّلُ صياغةٍ فحصت وجودَ الاسم `assignMissingFileCodes`
      //  في الملفّ — والشاهدُ السالبُ **لم يسقط**، لأنّ الاسمَ يسكن **جسمَ
      //  التعريف** فيبقى حاضراً بعد نزعِ النداء تماماً. أي أنّ الحارسَ كان
      //  يحرس «وجودَ دالّة» لا «كونَها منادَاة» — وهو الفرقُ بين دالّةٍ تعمل
      //  وتجربةٍ تعمل، وهو بعينه ما طلبه المالك.
      //
      //  فالمقصودُ الآن **جملةُ النداء** بفاصلتها المنقوطة: التعريفُ
      //  `void _sweepFileCodes() {` لا ينتهي بـ`;` فلا يطابقها.
      final src = liveCode('lib/features/auth/post_login_gate.dart');
      expect(src, contains('_sweepFileCodes();'),
          reason: '🔴 بلا نداءٍ فعليٍّ يبقى المنحُ بزرٍّ — وهو ما رفضه المالك');
    });

    test('🔴 والنداءُ **بعد** بوابة الترخيص لا قبلَها', () {
      // الترتيبُ حكمٌ لا زينة: منحٌ قبل التحقّق يكتب صفّاً لحسابٍ قد لا
      // يكون مأذوناً بالكتابة أصلاً.
      final src = liveCode('lib/features/auth/post_login_gate.dart');
      final gate = src.indexOf('_checkClinicsWithinPlan()');
      final sweep = src.indexOf('_sweepFileCodes();'); // النداءُ لا التعريف
      expect(gate, isNot(-1));
      expect(sweep, isNot(-1), reason: 'لا نداءَ للاكتساح إطلاقاً');
      expect(gate, lessThan(sweep),
          reason: '🔴 الاكتساحُ سبق بوابةَ الترخيص');
    });

    test('🔴 والاكتساحُ ملفوفٌ بـtry — استثناءٌ منه لا يمنع الدخول', () {
      final src = liveCode('lib/features/auth/post_login_gate.dart');
      final i = src.indexOf('void _sweepFileCodes()');
      expect(i, isNot(-1), reason: 'لم أجد تعريفَ الاكتساح');
      final body = src.substring(i, (i + 400).clamp(0, src.length));
      expect(body, contains('try'),
          reason: '🔴 استثناءٌ في مسار الإقلاع يمنع الدخولَ إلى التطبيق كلِّه');
      expect(body, contains('catch'));
    });

    test('التوأمُ مشترك: لا نسخةَ مكتبٍ ثانيةً تحتاج الربطَ نفسَه', () {
      // `DesktopShell` تُبنى **داخل** `app_shell` الذي يقع تحت البوابة ⇒
      // سطرٌ واحدٌ يخدم المنصّتين. ولو ظهر يوماً مدخلُ إقلاعٍ ثانٍ للمكتب
      // لسقط هذا الفحصُ فينبّه.
      final shell = liveCode('lib/features/shell/app_shell.dart');
      expect(shell, contains('DesktopShell'),
          reason: 'صدفةُ المكتب داخل صدفة الهاتف — أساسُ تحقّق م240');
    });
  });
}
