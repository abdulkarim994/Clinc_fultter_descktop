/// ============================================================================
///  اختبارات م387 — الحزمةُ الأولى: إصلاحُ ما كان مكسوراً في الترقيم
/// ============================================================================
///
///  أربعةُ بنودٍ بلّغ المالكُ عنها أو قِيست عنده:
///   ① الأرقامُ لا تُوزَّع من أوّل دخولٍ على تركيبٍ جديد.
///   ② يُوزَّع 200 ملفٍّ فقط في المرّة وعنده 1580.
///   ③ 🔴 الرقمُ **يضيع** إذا صُحّح اسمُ المريض — وهذا يمسّ بياناته.
///   ④ رسالتان تكذبان (زرُّ الطباعة · القيمةُ الاحتياطيةُ لرقم النسخة).
///
///  🔴 والبندُ ③ هو الأخطر: بطاقةُ المريض المطبوعةُ تصير ورقةً لا تفتح شيئاً،
///  ولا رسالةَ خطأٍ واحدةً تقول ذلك. ولذلك أكثرُ الحرّاسِ هنا عليه.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/core/app_version.dart'
    show kUnknownAppVersion;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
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
    tmp = Directory.systemTemp.createTempSync('m387_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    repos = Repositories(db);
    syncFlags.resetForTest();
    // ترخيصٌ حيٌّ بتاريخٍ **مشتقٍّ من الساعة** لا مثبَّتٍ (قنابلُ التاريخ).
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
  });

  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
    syncFlags.resetForTest();
  });

  String? codeOf(String id) {
    final r = db.queryFirst(
        'SELECT file_code FROM patients WHERE id = ?', [id]);
    final v = '${r?['file_code'] ?? ''}'.trim();
    return v.isEmpty ? null : v;
  }

  String dump() => jsonEncode({
    for (final row in db.query(
      "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
    ))
      '${row['name']}': db.query('SELECT * FROM "${row['name']}"'),
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م387/أ — 🔴 الرقمُ يبقى مع المريض بعد تصحيح اسمه', () {
    test('🔴 الحالةُ الطبيعية: الرقمُ يتبع الاسمَ الجديد', () {
      // العطبُ المقيسُ قبل الإصلاح (بتجربةٍ حقيقيةٍ لا بقراءة كود):
      //   قبل:  id=زينب · code=102AB
      //   بعد:  id=زينب · code=102AB   ← لم يتغيّر شيءٌ إطلاقاً
      // فالقائمةُ تُظهر الاسمَ الجديدَ وصفُّ المرضى على القديم ⇒ الملفُّ
      // الجديدُ بلا رقمٍ، وبطاقةُ المريض المطبوعةُ لا تفتح شيئاً.
      repos.patients.upsertLocal(
          {'id': 'زينب', 'name': 'زينب', 'file_code': '102AB', 'phone': '091'});
      repos.records.upsertLocal(
          {'id': 'r1', 'name': 'زينب', 'date': '2026-01-01', 'amount': 100,
            'clinic': 'ع1'});

      final res = editPatientCascadeDetailed(repos,
          origName: 'زينب', newName: 'زينب أحمد', clinic: 'ع1');

      expect(res.fileCodeMoved, isTrue, reason: 'لم يُعلَن نقلُ الرقم');
      expect(res.fileCodeBlocked, isFalse);
      expect(codeOf('زينب أحمد'), '102AB',
          reason: '🔴 الاسمُ الجديدُ بلا رقم ⇒ بطاقةُ المريض صارت ورقةً');
      // والبحثُ بالرقم يفتح الاسمَ الجديدَ لا القديم.
      expect(repos.patients.byFileCode('102AB').map((r) => r['name']).toList(),
          ['زينب أحمد']);
    });

    test('🔴 والصفُّ القديمُ يُختم بشاهدِ قبرٍ لا يُحذف صلباً', () {
      // حذفٌ صلبٌ يُعيد الصفَّ من أوّل مزامنةٍ من جهازٍ آخر.
      repos.patients
          .upsertLocal({'id': 'هدى', 'name': 'هدى', 'file_code': '103CD'});
      repos.records.upsertLocal({'id': 'r2', 'name': 'هدى', 'clinic': 'ع1'});

      editPatientCascadeDetailed(repos,
          origName: 'هدى', newName: 'هدى سالم', clinic: 'ع1');

      final old = db.queryFirst(
          'SELECT _deleted FROM patients WHERE id = ?', ['هدى']);
      expect(old, isNotNull, reason: '🔴 حُذف الصفُّ صلباً ⇒ يعود بالمزامنة');
      expect('${old!['_deleted']}', '1', reason: 'لم يُختم بشاهدِ قبر');
      // ولا يظهر في البحث (البحثُ يرشّح المحذوفين).
      expect(repos.patients.byFileCode('103CD').length, 1);
    });

    test('🔴 وتصادمُ رقمَين ⇒ **امتناعٌ تامٌّ** ولا دمجَ ولا إهدارَ رقم', () {
      // قرارُ المالك: «دون دمجٍ تلقائيٍّ للملفّات». واختيارُ أحدِ الرقمَين
      // هو دمجٌ ضمنيٌّ يُهدر بطاقةً مطبوعةً في جيبِ مريض.
      repos.patients
          .upsertLocal({'id': 'سارة', 'name': 'سارة', 'file_code': '104EF'});
      repos.patients
          .upsertLocal({'id': 'سارة علي', 'name': 'سارة علي',
            'file_code': '105GH'});
      repos.records.upsertLocal({'id': 'r3', 'name': 'سارة', 'clinic': 'ع1'});

      final before = dump();
      final writes = db.queryFirst('SELECT total_changes() AS n')!['n'];
      final res = editPatientCascadeDetailed(repos,
          origName: 'سارة', newName: 'سارة علي', clinic: 'ع1');

      expect(res.fileCodeBlocked, isTrue,
          reason: '🔴 لم يُخبَر المستخدمُ أنّ رقماً لم يُنقل');
      expect(res.fileCodeMoved, isFalse);
      expect(res.blocked, isTrue);
      expect(res.rows, 0);
      expect(dump(), before);
      expect(db.queryFirst('SELECT total_changes() AS n')!['n'], writes);
      // الرقمان باقيان كما هما — لا إهدارَ ولا خلط.
      expect(codeOf('سارة'), '104EF', reason: '🔴 أُهدر رقمُ الملفِّ القديم');
      expect(codeOf('سارة علي'), '105GH',
          reason: '🔴 دُهس رقمُ الملفِّ الهدف');
    });

    test('m399: existing uncoded destination blocks rename with zero writes', () {
      repos.patients
          .upsertLocal({'id': 'ليان', 'name': 'ليان', 'file_code': '106KL'});
      repos.patients.upsertLocal({'id': 'ليان حسن', 'name': 'ليان حسن'});
      repos.records.upsertLocal({'id': 'r4', 'name': 'ليان', 'clinic': 'ع1'});

      final before = dump();
      final writes = db.queryFirst('SELECT total_changes() AS n')!['n'];
      final res = editPatientCascadeDetailed(repos,
          origName: 'ليان', newName: 'ليان حسن', clinic: 'ع1');

      expect(res.blocked, isTrue);
      expect(res.fileCodeBlocked, isTrue);
      expect(res.fileCodeMoved, isFalse);
      expect(res.rows, 0);
      expect(codeOf('ليان'), '106KL');
      expect(codeOf('ليان حسن'), isNull);
      expect(repos.records.getById('r4')!['name'], 'ليان');
      expect(dump(), before);
      expect(db.queryFirst('SELECT total_changes() AS n')!['n'], writes);
    });

    test('ومريضٌ بلا رقمٍ: التسميةُ تعمل ولا تُعلن نقلاً', () {
      repos.patients.upsertLocal({'id': 'مازن', 'name': 'مازن'});
      repos.records.upsertLocal({'id': 'r5', 'name': 'مازن', 'clinic': 'ع1'});

      final res = editPatientCascadeDetailed(repos,
          origName: 'مازن', newName: 'مازن خالد', clinic: 'ع1');

      expect(res.fileCodeMoved, isFalse);
      expect(res.fileCodeBlocked, isFalse);
      expect(codeOf('مازن خالد'), isNull);
    });

    test('🔴 والهاتفُ والملاحظاتُ تُنقل أيضاً — لا الرقمُ وحدَه', () {
      // الصفُّ يحمل بياناتٍ أصليةً لا تُشتقّ من غيرها؛ وتركُها تعني ملفاً
      // جديداً بلا هاتفٍ ولا ملاحظاتٍ بعد تصحيحِ حرفٍ في الاسم.
      repos.patients.upsertLocal({
        'id': 'رنا',
        'name': 'رنا',
        'file_code': '107MN',
        'phone': '0912345',
        'notes': 'حساسية بنسلين',
      });
      repos.records.upsertLocal({'id': 'r6', 'name': 'رنا', 'clinic': 'ع1'});

      editPatientCascadeDetailed(repos,
          origName: 'رنا', newName: 'رنا يوسف', clinic: 'ع1');

      final row = repos.patients.getById('رنا يوسف')!;
      expect('${row['phone']}', '0912345');
      expect('${row['notes']}', 'حساسية بنسلين',
          reason: '🔴 ضاعت ملاحظةٌ طبيّةٌ بتصحيح اسم');
    });

    test('🔴 ولا مساسَ بالمال: مبالغُ السجلات كما هي', () {
      repos.patients
          .upsertLocal({'id': 'كريم', 'name': 'كريم', 'file_code': '108PR'});
      repos.records.upsertLocal({'id': 'r7', 'name': 'كريم', 'amount': 250,
        'clinic': 'ع1'});
      // 🔴 وأعمدةُ الديون **ليست `amount`** — قِيست من المخطَّط:
      //  `total_amount` و`paid_amount` و`remaining`. وكتبتُ `amount` أوّلَ
      //  مرّةٍ فسقط الاختبارُ برسالةِ عمودٍ مفقود. والدرسُ: تُقرأ أسماءُ
      //  الأعمدة من المخطَّط لا من الذاكرة.
      repos.debts.upsertLocal({
        'id': 'd1',
        'patient_name': 'كريم',
        'total_amount': 300,
        'paid_amount': 225,
        'remaining': 75,
        'clinic': 'ع1',
      });

      editPatientCascadeDetailed(repos,
          origName: 'كريم', newName: 'كريم عمر', clinic: 'ع1');

      final rec = db.queryFirst("SELECT amount FROM records WHERE id='r7'")!;
      final debt = db.queryFirst(
          "SELECT total_amount, paid_amount, remaining FROM debts "
          "WHERE id='d1'")!;
      expect((rec['amount'] as num).toDouble(), 250.0,
          reason: '🔴 تغيّر مبلغٌ بتصحيح اسم');
      expect((debt['total_amount'] as num).toDouble(), 300.0);
      expect((debt['paid_amount'] as num).toDouble(), 225.0);
      expect((debt['remaining'] as num).toDouble(), 75.0,
          reason: '🔴 تغيّر دَينٌ بتصحيح اسم');
    });

    test('واسمٌ لم يتغيّر ⇒ لا ترحيلَ ولا شاهدَ قبر', () {
      repos.patients
          .upsertLocal({'id': 'نور', 'name': 'نور', 'file_code': '109ST'});
      repos.records.upsertLocal({'id': 'r8', 'name': 'نور', 'clinic': 'ع1'});

      final res = editPatientCascadeDetailed(repos,
          origName: 'نور', newName: 'نور', clinic: 'ع1');

      expect(res.fileCodeMoved, isFalse);
      final row = db.queryFirst(
          'SELECT _deleted FROM patients WHERE id = ?', ['نور'])!;
      expect('${row['_deleted']}', isNot('1'),
          reason: '🔴 خُتم صفٌّ لم يُعَد تسميتُه');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م387/ب — الترقيمُ يكمل كلَّ الملفات في جلسةٍ واحدة', () {
    test('🔴 ألفٌ وستّمئةِ ملفٍّ تُرقَّم بنداءٍ واحد', () {
      // القياسُ عند المالك: 1580 مريضاً · وسقفُ الدفعة كان 200 ⇒ ثمانيةُ
      // جلساتِ دخولٍ. و«تلقائيٌّ يحتاج ثمانيَ جلسات» ليس تلقائياً.
      for (var i = 0; i < 1600; i++) {
        db.upsertRecord('patients', {'id': 'م$i', 'name': 'م$i'},
            const ['id', 'name']);
      }

      final n = repos.patients.assignMissingFileCodes(fingerprint: 'dev-1');

      expect(n.granted, 1600,
          reason: '🔴 بقي ${1600 - n.granted} ملفاً بلا رقم');
      expect(n.blocked, 0);
      expect(codeOf('م0'), isNotNull);
      expect(codeOf('م1599'), isNotNull);
    });

    test('🔴 وألفٌ وستّمئةِ رقمٍ **بلا تكرارٍ واحد**', () {
      // رقمٌ مكرَّرٌ يفتح ملفَّ مريضٍ آخر — وهو أخطرُ من عدمِ الترقيم.
      for (var i = 0; i < 1600; i++) {
        db.upsertRecord('patients', {'id': 'ن$i', 'name': 'ن$i'},
            const ['id', 'name']);
      }
      repos.patients.assignMissingFileCodes(fingerprint: 'dev-1');

      final codes = db
          .query("SELECT file_code FROM patients WHERE file_code <> ''")
          .map((r) => '${r['file_code']}')
          .toList();
      expect(codes.length, 1600);
      expect(codes.toSet().length, 1600, reason: '🔴 أرقامٌ مكرَّرة');
    });

    test('والنداءُ الثاني يجد صفراً — الكلفةُ تُدفع مرّةً واحدة', () {
      for (var i = 0; i < 300; i++) {
        db.upsertRecord('patients', {'id': 'ك$i', 'name': 'ك$i'},
            const ['id', 'name']);
      }
      expect(repos.patients.assignMissingFileCodes(fingerprint: 'd').granted,
          300);
      final again = repos.patients.assignMissingFileCodes(fingerprint: 'd');
      expect(again.granted, 0, reason: 'متكرّرةُ الأمان: لا عملَ بعد التقارب');
      expect(again.blocked, 0, reason: 'ولا صفَّ عصيّ — فهو «تمّ» حقيقيّ');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م387/ج — حارسُ مصدر: الترقيمُ **بعد** المزامنة لا قبلها', () {
    test('🔴 نبضةُ ما بعد السحب تنادي الاكتساح', () {
      // العطبُ المقيس: كان يُنادى في بوابة الدخول وحدَها — أي قبل أوّلِ
      // مزامنة. فعلى تركيبٍ جديدٍ يمسح جدولاً **فارغاً** فيمنح صفراً، ثمّ
      // تصل مئاتُ المرضى بلا أرقام. وهو بلاغُ المالك حرفياً.
      final src = liveCode('lib/app/providers.dart');
      expect(src, contains('assignMissingFileCodes'),
          reason: '🔴 لا ترقيمَ بعد المزامنة ⇒ لا رقمَ على تركيبٍ جديد');
    });

    test('🔴 والنداءُ داخل مستمعِ الإسقاط لا في مكانٍ آخر', () {
      // موضعُه هو ما يجعله يعمل: بعد كلِّ دورةٍ دمجت صفوفاً.
      final src = liveCode('lib/app/providers.dart');
      final hook = src.indexOf('projectionListeners.add');
      final call = src.indexOf('assignMissingFileCodes');
      expect(hook, isNot(-1));
      expect(call, greaterThan(hook),
          reason: '🔴 الاكتساحُ خارجَ نبضةِ ما بعد السحب');
    });

    test('🔴 وملفوفٌ بـtry — لا يُعطّل دورةَ مزامنة', () {
      // 🔴 **تصحيحُ ادّعاء**: أوّلُ صياغةٍ فحصت نافذةَ 200 محرفٍ قبل النداء
      //  — والشاهدُ السالبُ **لم يسقط**، لأنّ الكتلةَ التي قبلها
      //  (`reconcileNumbers`) ملفوفةٌ بـ`try` أيضاً، فوقعت كلمتُها في
      //  نافذتي. أي أنّ الحارسَ كان يجد `try` **غيرِ** المقصود.
      //
      //  (وهي هشاشةُ نوافذ البايتات المعروفةُ في هذا المشروع: نصٌّ لا علاقةَ
      //  له بالمقصود يقع في النافذة فيُقرأ كأنّه هو.)
      //
      //  ⇒ الفحصُ الآن **سطريٌّ لا مسافيّ**: أوّلُ سطرٍ غيرِ فارغٍ **قبل**
      //  سطرِ النداء يجب أن يكون `try {` بعينه.
      final lines = liveCode('lib/app/providers.dart').split('\n');
      final idx = lines.indexWhere((l) => l.contains('assignMissingFileCodes'));
      expect(idx, greaterThan(0), reason: 'لا نداءَ للاكتساح إطلاقاً');

      var j = idx - 1;
      while (j >= 0 && lines[j].trim().isEmpty) {
        j--;
      }
      expect(lines[j].trim(), 'try {',
          reason: '🔴 النداءُ ليس داخلَ try مباشرةً ⇒ استثناءٌ من تهيئةٍ '
              'خلفيةٍ يُسقط دورةَ المزامنة كلَّها');
    });

    test('والبوابةُ ما زالت تنادي الاكتساحَ أيضاً (حزامٌ وحمّالة)', () {
      // فمن دخل ولم تنجح مزامنتُه يبقى ترقيمُه يعمل على ما لديه محلياً.
      final src = liveCode('lib/features/auth/post_login_gate.dart');
      expect(src, contains('_sweepFileCodes();'));
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م387/د — 🔴 رسالتان كانتا تكذبان', () {
    test('🔴 زرُّ الطباعة: لا يقول «على الهاتف» لمن هو على الهاتف', () {
      // أرسل المالكُ صورةً وهو **على الهاتف** والرسالةُ تقول له استعملها
      // على الهاتف — فتُرسله إلى حيث يقف. وقاعدةُ المشروع: حجبٌ بمخرجٍ
      // زائفٍ أسوأُ من حجبٍ بلا مخرج.
      final src = liveCode('lib/features/printing/printer_picker.dart');
      expect(src, isNot(contains('متاحة على الهاتف فقط')),
          reason: '🔴 الرسالةُ الكاذبةُ ما زالت موجودة');
      expect(src, contains('معلَّقة مؤقتاً'),
          reason: 'لا تُقال الحقيقةُ عن سببِ التعليق');
      // والبديلان يُسمّيان بالاسم — وكلاهما في البطاقة نفسِها.
      expect(src, contains('مشاركة'));
      expect(src, contains('طباعة النظام'));
    });

    test('🔴 والقيمةُ الاحتياطيةُ للنسخة تعترف بالجهل ولا تخترع رقماً', () {
      // 66 جهازاً كانت تقول `v78` — رقمٌ يبدو حقيقياً ومحدَّداً، فيبني
      // المالكُ عليه قراراً وهو في الحقيقة «لم يُبلّغ شيئاً».
      //
      // 🔴 **وتصحيحُ موضعٍ منّي**: غيّرتُ `kAppStage` نفسَه أوّلاً فأسقط
      //  اختبارَ م78 الذي يشترط صيغتَه `^v\d+$`. والسببُ أنّ لذلك الثابتِ
      //  وظيفتَين — لصيقةُ بطاقةِ هويّة البناء **و**الاحتياط. فخلطُهما
      //  خطأٌ؛ وصار للاحتياطِ ثابتٌ مستقلٌّ وبقيت اللصيقةُ كما هي.
      expect(kUnknownAppVersion, isNot(matches(RegExp(r'^v\d+$'))),
          reason: '🔴 ما زالت تخترع رقمَ نسخةٍ عند الفشل');
      expect(kUnknownAppVersion, contains('غير معروف'),
          reason: 'القيمةُ الاحتياطيةُ يجب أن تعترف بالجهل');
    });

    test('🔴 والقارئُ يسقط إلى «غير معروف» لا إلى لصيقةِ البناء', () {
      // فلو سقط إلى `kAppStage` لعاد `v78` من البابِ نفسِه.
      final src = liveCode('lib/core/app_version.dart');
      expect(src, contains('kUnknownAppVersion : _installed'),
          reason: '🔴 الاحتياطُ ما زال لصيقةَ البناء');
    });
  });
}
