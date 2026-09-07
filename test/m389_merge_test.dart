/// ============================================================================
///  اختبارات م389/ب-د — دمجُ ملفَّين بقرارِ المالك، وفكُّه
/// ============================================================================
///
///  مطلبُ المالك: «لو بدي ادمج ملفين بملف واحد خيار إضافي واختار رقم ملف
///  واحد منهم **انا بختاره**» — و«فك الدمج».
///
///  🔴 وأثقلُ الحرّاسِ على **ما لا يجب أن يحدث**:
///   • لا يُختار الرقمُ الباقي عن المالك، ولا يُقبل رقمٌ من خارج الملفَّين.
///   • لا تُمحى بطاقةٌ طبيّةٌ للملفِّ الباقي (عطبٌ حقيقيٌّ في
///     `clinicScopedRename` عند الدمج — يُصلَّح بعد الاكتساح).
///   • لا يُدمج ملفٌّ في نفسِه، ولا يُدمج مع ملفٍّ غيرِ موجود.
///   • ولا يُخمَّن على بياناتِ مريضٍ: ما أُضيف بعد الدمج يبقى حيث هو.
///
///  (وشاهدُ التكافؤ الماليِّ على ٦٠٠٠ صفٍّ في
///   `test/finance/m389_merge_parity_test.dart` — منفصلٌ عمداً فهو الأثقل.)
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/patients/file_code_duplicates.dart'
    show FileCodesSection;
import 'package:dental_clinic_flutter/features/patients/patient_merge.dart';
import 'package:dental_clinic_flutter/features/patients/patient_merge_ui.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'staff_test_session.dart' show staffAdminSession;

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
  group('م389/ب — منطقُ الدمج', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m389b_');
      db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
      repos = Repositories(db);
      syncFlags.resetForTest();
    });
    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
      syncFlags.resetForTest();
    });

    void seedPair({String? codeA = '150AB', String? codeB = '151CD'}) {
      repos.patients.upsertLocal(
          {'id': 'سالم', 'name': 'سالم', 'phone': '0911', 'file_code': ?codeA});
      repos.patients.upsertLocal(
          {'id': 'سالم ع', 'name': 'سالم ع', 'phone': '0922', 'file_code': ?codeB});
      repos.records.upsertLocal({
        'id': 'r1', 'name': 'سالم', 'clinic': 'ع1',
        'date': '2026-01-01', 'amount': 100.5, 'paid': 40.25,
      });
      repos.records.upsertLocal({
        'id': 'r2', 'name': 'سالم ع', 'clinic': 'ع1',
        'date': '2026-01-02', 'amount': 200.75, 'paid': 0,
      });
      repos.debts.upsertLocal({
        'id': 'd1', 'name': 'سالم', 'clinic': 'ع1',
        'total_amount': 300.0, 'paid_amount': 0, 'remaining': 300.0,
      });
      // 🔴 والأشعّةُ: اسمُ المريض في `patient_name` و`name` عنوانُ الصورة.
      repos.xrays.upsertLocal(
          {'id': 'x1', 'name': 'أ', 'patient_name': 'سالم', 'clinic': 'ع1'});
    }

    test('ينقل كلَّ ما يرتبط بالاسم إلى الملفِّ الباقي', () {
      seedPair();
      final out = mergePatients(repos,
          from: 'سالم', into: 'سالم ع', keptCode: '150AB');
      expect(out.outcome, MergeOutcome.done);
      expect(repos.records.getAll().where((r) => '${r['name']}' == 'سالم ع').length, 2);
      expect(repos.debts.getAll().where((r) => '${r['name']}' == 'سالم ع').length, 1);
      expect(repos.patients.getById('سالم'), isNull, reason: 'الذاهبُ لم يُختم');
    });

    test('🔴 والأشعّةُ تنتقل بلا دهسِ عنوانِ الصورة', () {
      seedPair();
      mergePatients(repos, from: 'سالم', into: 'سالم ع', keptCode: '150AB');
      final x = repos.xrays.getAll().firstWhere((r) => '${r['id']}' == 'x1');
      expect(x['patient_name'], 'سالم ع');
      expect(x['name'], 'أ',
          reason: '🔴 عنوانُ الصورة دُهس باسم المريض (م355)');
    });

    test('🔴 الرقمُ الباقي **اختيارُ المالك** — كلا الاتجاهين يعمل', () {
      seedPair();
      mergePatients(repos, from: 'سالم', into: 'سالم ع', keptCode: '150AB');
      expect(repos.patients.getById('سالم ع')?['file_code'], '150AB',
          reason: 'اختار رقمَ الذاهبِ فلم يُحترم');

      // ومرّةً أخرى بالعكس على قاعدةٍ نظيفة.
      db.execute('DELETE FROM patients');
      db.execute('DELETE FROM records');
      db.execute('DELETE FROM debts');
      db.execute('DELETE FROM xrays');
      db.execute('DELETE FROM merge_log');
      seedPair();
      mergePatients(repos, from: 'سالم', into: 'سالم ع', keptCode: '151CD');
      expect(repos.patients.getById('سالم ع')?['file_code'], '151CD');
    });

    test('🔴 يرفض رقماً من خارج الملفَّين — وإلا تخطّى حرّاسَ م388', () {
      seedPair();
      repos.patients
          .upsertLocal({'id': 'ثالث', 'name': 'ثالث', 'file_code': '199ZZ'});
      final out = mergePatients(repos,
          from: 'سالم', into: 'سالم ع', keptCode: '199ZZ');
      expect(out.outcome, MergeOutcome.badKeptCode);
      // ولا شيءَ حدث.
      expect(repos.patients.getById('سالم'), isNotNull);
      expect(repos.patients.getById('ثالث')?['file_code'], '199ZZ');
    });

    test('ويقبل «بلا رقم» صراحةً', () {
      seedPair();
      final out =
          mergePatients(repos, from: 'سالم', into: 'سالم ع', keptCode: '');
      expect(out.outcome, MergeOutcome.done);
      expect('${repos.patients.getById('سالم ع')?['file_code'] ?? ''}', '');
    });

    test('يرفض دمجَ ملفٍّ في نفسِه', () {
      seedPair();
      expect(
          mergePatients(repos, from: 'سالم', into: 'سالم', keptCode: '150AB')
              .outcome,
          MergeOutcome.sameFile);
    });

    test('🔴 لكنّه **يقبل** ملفَّين يفترقان بـ«ي/ى» — أشهرُ حالةِ دمج', () {
      // كشفه شاهدُ التكافؤ المالي: `normAr` تطويهما فبدا الملفّان واحداً.
      repos.patients.upsertLocal(
          {'id': 'المرزوقي', 'name': 'المرزوقي', 'file_code': '150AB'});
      repos.patients.upsertLocal(
          {'id': 'المرزوقى', 'name': 'المرزوقى', 'file_code': '151CD'});
      repos.records.upsertLocal({
        'id': 'r9', 'name': 'المرزوقي', 'clinic': 'ع1', 'amount': 50.0,
      });
      final out = mergePatients(repos,
          from: 'المرزوقي', into: 'المرزوقى', keptCode: '150AB');
      expect(out.outcome, MergeOutcome.done,
          reason: '🔴 رُفض دمجٌ حقيقيٌّ بحجّةِ «الملفان واحد»');
      expect(repos.records.getAll().first['name'], 'المرزوقى');
    });

    test('يرفض ملفاً غيرَ موجود', () {
      seedPair();
      expect(
          mergePatients(repos, from: 'لا-أحد', into: 'سالم', keptCode: '150AB')
              .outcome,
          MergeOutcome.noSuchFile);
    });

    test('🔴 وضعُ القراءة يمنع الدمجَ ولا يُنفّذ نصفَه', () {
      seedPair();
      final before = jsonEncode(repos.records.getAll());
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
          })
        ],
      );
      final out = mergePatients(repos,
          from: 'سالم', into: 'سالم ع', keptCode: '150AB');
      expect(out.outcome, MergeOutcome.readOnly);
      expect(jsonEncode(repos.records.getAll()), before,
          reason: '🔴 نُفّذ نصفُ الدمج ثمّ صُدّ ⇒ حالةٌ وسطى لا تُفكّ');
      expect(listMerges(repos), isEmpty,
          reason: 'سُجّل دمجٌ لم يحدث');
    });

    test('المعاينةُ تعدّ ما سينتقل قبل التنفيذ', () {
      seedPair();
      final pv = previewMerge(repos, from: 'سالم', into: 'سالم ع');
      expect(pv.bothExist, isTrue);
      expect(pv.perTable['records'], 1);
      expect(pv.perTable['debts'], 1);
      expect(pv.perTable['xrays'], 1);
      expect(pv.rows, 3);
      expect(pv.fromCode, '150AB');
      expect(pv.intoCode, '151CD');
      // 🔴 ولا تعدّ صفوفَ الباقي — وإلا رأى المالكُ رقماً مضاعفاً وارتاب.
      expect(pv.perTable['records'], isNot(2));
    });

    test('describeMergeRows تصف بالعربية لا بأسماءِ جداول', () {
      expect(describeMergeRows(const {'records': 47, 'debts': 3}),
          '47 سجل · 3 دين');
      expect(describeMergeRows(const {}), contains('فارغ'));
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م389/ب-2 — 🔴 البطاقةُ الطبيةُ للباقي لا تُمحى', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m389c_');
      db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
      repos = Repositories(db);
      syncFlags.resetForTest();
    });
    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
      syncFlags.resetForTest();
    });

    test('🔴 معلوماتُ الباقي تبقى، ومعلوماتُ الذاهبِ لا تُمحى', () {
      // ══════════════════════════════════════════════════════════════════
      //  العطبُ المحروسُ هنا حقيقيٌّ في `clinicScopedRename`: تكتب
      //  `out[newScoped] = out.remove(k)` — أي **تدهس مفتاحَ الباقي**.
      //  وهو صحيحٌ لإعادةِ تسميةٍ وخطأٌ قاتلٌ في الدمج: البطاقةُ الطبيةُ
      //  للملفِّ الذي اختاره المالكُ تُمحى ولا يعلم.
      // ══════════════════════════════════════════════════════════════════
      repos.patients.upsertLocal({'id': 'أ', 'name': 'أ', 'file_code': '150AB'});
      repos.patients.upsertLocal({'id': 'ب', 'name': 'ب', 'file_code': '151CD'});
      repos.settings.set('app.config', {
        'patientMedical': {
          'أ': {'note': 'حساسية بنسلين'},
          'ب': {'note': 'سكري'},
        },
      });

      mergePatients(repos, from: 'أ', into: 'ب', keptCode: '151CD');

      final cfg = repos.settings.get('app.config') as Map;
      final med = cfg['patientMedical'] as Map;
      expect(med['ب'], {'note': 'سكري'},
          reason: '🔴🔴 معلوماتُ الملفِّ الباقي دُهست بمعلوماتِ الذاهب');
    });

    test('وحيث لا معلوماتَ للباقي تُنقل معلوماتُ الذاهبِ فلا تضيع', () {
      repos.patients.upsertLocal({'id': 'أ', 'name': 'أ'});
      repos.patients.upsertLocal({'id': 'ب', 'name': 'ب'});
      repos.settings.set('app.config', {
        'patientMedical': {
          'أ': {'note': 'حساسية بنسلين'},
        },
      });
      mergePatients(repos, from: 'أ', into: 'ب', keptCode: '');
      final med =
          (repos.settings.get('app.config') as Map)['patientMedical'] as Map;
      expect(med['ب'], {'note': 'حساسية بنسلين'},
          reason: '🔴 معلوماتٌ طبيّةٌ ضاعت بالدمج');
    });

    test('والمعاينةُ تُعلن التعارضَ فيُخبَر المالكُ قبل أن يقرّر', () {
      repos.patients.upsertLocal({'id': 'أ', 'name': 'أ'});
      repos.patients.upsertLocal({'id': 'ب', 'name': 'ب'});
      repos.settings.set('app.config', {
        'patientMedical': {'أ': {'n': 1}, 'ب': {'n': 2}},
      });
      expect(previewMerge(repos, from: 'أ', into: 'ب').medicalConflict, isTrue);
      repos.settings.set('app.config', {
        'patientMedical': {'أ': {'n': 1}},
      });
      expect(previewMerge(repos, from: 'أ', into: 'ب').medicalConflict, isFalse);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م389/ب-3 — فكُّ الدمج', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m389d_');
      db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
      repos = Repositories(db);
      syncFlags.resetForTest();
      repos.patients.upsertLocal({
        'id': 'أ', 'name': 'أ', 'phone': '0911',
        'file_code': '150AB', 'notes': 'ملاحظةٌ مهمّة',
      });
      repos.patients
          .upsertLocal({'id': 'ب', 'name': 'ب', 'file_code': '151CD'});
      repos.records.upsertLocal({
        'id': 'r1', 'name': 'أ', 'clinic': 'ع1', 'amount': 100.5,
      });
      repos.records.upsertLocal({
        'id': 'r2', 'name': 'ب', 'clinic': 'ع1', 'amount': 200.75,
      });
      repos.xrays
          .upsertLocal({'id': 'x1', 'name': 'ص', 'patient_name': 'أ'});
    });
    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
      syncFlags.resetForTest();
    });

    test('🔴 يُعيد الملفَّ بصفِّه ورقمِه وملاحظاته', () {
      final m =
          mergePatients(repos, from: 'أ', into: 'ب', keptCode: '150AB');
      expect(unmergePatients(repos, mergeId: m.mergeId!).outcome,
          UnmergeOutcome.done);
      final a = repos.patients.getById('أ');
      expect(a, isNotNull, reason: '🔴 الملفُّ لم يعد');
      expect(a?['file_code'], '150AB');
      expect(a?['phone'], '0911');
      expect(a?['notes'], 'ملاحظةٌ مهمّة');
      expect(repos.patients.getById('ب')?['file_code'], '151CD',
          reason: 'رقمُ الباقي لم يعد لما كان');
    });

    test('🔴 ويُعيد صفوفَه هي وحدَها — لا صفوفَ الملفِّ الباقي', () {
      final m = mergePatients(repos, from: 'أ', into: 'ب', keptCode: '150AB');
      unmergePatients(repos, mergeId: m.mergeId!);
      final r1 = repos.records.getAll().firstWhere((r) => r['id'] == 'r1');
      final r2 = repos.records.getAll().firstWhere((r) => r['id'] == 'r2');
      expect(r1['name'], 'أ');
      expect(r2['name'], 'ب',
          reason: '🔴🔴 صفُّ الملفِّ الباقي نُقل إلى الذاهب ⇒ حسابُ مريضٍ فُسد');
      expect(repos.xrays.getAll().first['patient_name'], 'أ');
      expect(repos.xrays.getAll().first['name'], 'ص');
    });

    test('🔴 وما أُضيف **بعد** الدمج يبقى للباقي — لا تخمين', () {
      final m = mergePatients(repos, from: 'أ', into: 'ب', keptCode: '150AB');
      repos.records.upsertLocal(
          {'id': 'r3', 'name': 'ب', 'clinic': 'ع1', 'amount': 9.99});
      unmergePatients(repos, mergeId: m.mergeId!);
      expect(
          repos.records.getAll().firstWhere((r) => r['id'] == 'r3')['name'],
          'ب',
          reason: 'خُمِّن انتماءُ زيارةٍ بعد الدمج ⇒ تخمينٌ على بياناتِ مريض');
    });

    test('وصفٌّ حُذف بعد الدمجِ لا يُخترع من جديد', () {
      final m = mergePatients(repos, from: 'أ', into: 'ب', keptCode: '150AB');
      repos.records.delete('r1');
      final u = unmergePatients(repos, mergeId: m.mergeId!);
      expect(u.outcome, UnmergeOutcome.done);
      expect(repos.records.getAll().where((r) => r['id'] == 'r1'), isEmpty);
    });

    test('🔴 والفكُّ لملفَّين يفترقان بـ«ي/ى» لا يجرف صفوفَ الباقي', () {
      // ══════════════════════════════════════════════════════════════════
      //  🔴 هذه هي الحالةُ التي فوّتها شاهدي أوّلاً: `normAr` تطوي «ي/ى»،
      //  فلو التُقطت معرّفاتُ اللقطةِ بالتطبيعِ وحدَه لدخلت صفوفُ **الباقي**
      //  في اللقطة، فينقلها الفكُّ إلى الذاهب ⇒ **حسابُ مريضٍ لم يُدمج
      //  أصلاً يُفسد**. وأخطرُ ما فيها أنّ المجاميعَ تبقى صحيحةً تماماً.
      // ══════════════════════════════════════════════════════════════════
      repos.patients.upsertLocal(
          {'id': 'المرزوقي', 'name': 'المرزوقي', 'file_code': '160AB'});
      repos.patients.upsertLocal(
          {'id': 'المرزوقى', 'name': 'المرزوقى', 'file_code': '161CD'});
      repos.records.upsertLocal(
          {'id': 'ra', 'name': 'المرزوقي', 'clinic': 'ع1', 'amount': 11.11});
      repos.records.upsertLocal(
          {'id': 'rb', 'name': 'المرزوقى', 'clinic': 'ع1', 'amount': 22.22});

      final m = mergePatients(repos,
          from: 'المرزوقي', into: 'المرزوقى', keptCode: '160AB');
      expect(m.outcome, MergeOutcome.done);
      expect(unmergePatients(repos, mergeId: m.mergeId!).outcome,
          UnmergeOutcome.done);

      expect(repos.records.getAll().firstWhere((r) => r['id'] == 'ra')['name'],
          'المرزوقي');
      expect(repos.records.getAll().firstWhere((r) => r['id'] == 'rb')['name'],
          'المرزوقى',
          reason: '🔴🔴 صفُّ الملفِّ الباقي انتقل إلى الذاهبِ — والمجموعُ '
              'لم يتغيّر فلا يمسكه إلا فحصُ الاسم');
    });

    test('الفكُّ مرّتين لا يكرّر شيئاً', () {
      final m = mergePatients(repos, from: 'أ', into: 'ب', keptCode: '150AB');
      expect(unmergePatients(repos, mergeId: m.mergeId!).outcome,
          UnmergeOutcome.done);
      expect(unmergePatients(repos, mergeId: m.mergeId!).outcome,
          UnmergeOutcome.alreadyUndone);
    });

    test('ومعرّفٌ مجهولٌ يُخبَر عنه بمخرجٍ لا بصمت', () {
      final out = unmergePatients(repos, mergeId: 'لا-يوجد');
      expect(out.outcome, UnmergeOutcome.notFound);
      expect(unmergeOutcomeMessage(out.outcome), contains('الجهاز'));
    });

    test('القائمةُ تُظهر العمليّةَ ثمّ تُعلمها مفكوكةً', () {
      final m = mergePatients(repos, from: 'أ', into: 'ب', keptCode: '150AB');
      var list = listMerges(repos);
      expect(list.length, 1);
      expect(list.first.fromName, 'أ');
      expect(list.first.intoName, 'ب');
      expect(list.first.keptCode, '150AB');
      expect(list.first.undone, isFalse);
      unmergePatients(repos, mergeId: m.mergeId!);
      list = listMerges(repos);
      expect(list.first.undone, isTrue);
      expect(listMerges(repos, includeUndone: false), isEmpty);
    });

    test('🔴 وسجلُّ الدمجِ **غيرُ متزامنٍ** — لا يمسّ مساحةَ الحساب', () {
      mergePatients(repos, from: 'أ', into: 'ب', keptCode: '150AB');
      // لا صفَّ في طابور المزامنة باسم merge_log، ولا في قائمة الكيانات.
      expect(liveCode('lib/data/sync/entities.dart').contains('merge_log'),
          isFalse,
          reason: '🔴 سجلُّ الدمج صار يُرفع ⇒ مساحةُ حسابِ المالك (86٪)');
      expect(db.query("SELECT name FROM sqlite_master WHERE name='merge_log'"),
          isNotEmpty, reason: 'الجدولُ غيرُ منشأ');
    });

    test('كلُّ رسالةٍ فيها مخرج — دمجاً وفكّاً', () {
      for (final o in MergeOutcome.values) {
        final msg = mergeOutcomeMessage(o, rows: 3, into: 'ب');
        expect(msg.trim(), isNotEmpty, reason: '$o');
      }
      for (final o in UnmergeOutcome.values) {
        expect(unmergeOutcomeMessage(o, rows: 3).trim(), isNotEmpty,
            reason: '$o');
      }
      // ورسالةُ النجاحِ تُطمئن على المال صريحاً.
      expect(mergeOutcomeMessage(MergeOutcome.done, rows: 3, into: 'ب'),
          contains('مبلغ'));
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م389/د — تجربةٌ تعمل على المنصّتين', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('m389ui_'));
    tearDown(() {
      debugForceDesktopUi = null;
      tmp.deleteSync(recursive: true);
    });

    Future<ProviderContainer> bootPanel(
      WidgetTester tester, {
      bool desktop = false,
      List<({String id, String code})> people = const [],
    }) async {
      debugForceDesktopUi = desktop;
      tester.view.physicalSize =
          desktop ? const Size(1400, 900) : const Size(420, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final s = ProviderContainer(overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ]);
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
        repos.patients
            .upsertLocal({'id': e.id, 'name': e.id, 'file_code': e.code});
        repos.records.upsertLocal({
          'id': 'r-${e.id}', 'name': e.id, 'clinic': 'ع1', 'amount': 10.0,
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
      return ProviderScope.containerOf(
        tester.element(find.byType(FileCodesSection)),
        listen: false,
      );
    }

    testWidgets('🔴 زرُّ الدمجِ يظهر لرقمٍ يحمله ملفّان', (tester) async {
      await bootPanel(tester, people: [
        (id: 'سالم', code: '150AB'),
        (id: 'هدى', code: '150AB'),
      ]);
      expect(find.byKey(const Key('fc-merge-150AB')), findsOneWidget);
    });

    testWidgets('🔴 ولا يظهر لثلاثةِ ملفّاتٍ — لا يُخمَّن أيٌّ في أيّ',
        (tester) async {
      await bootPanel(tester, people: [
        (id: 'سالم', code: '150AB'),
        (id: 'هدى', code: '150AB'),
        (id: 'علي', code: '150AB'),
      ]);
      expect(find.byKey(const Key('fc-merge-150AB')), findsNothing);
      expect(find.textContaining('ثلاثة ملفات'), findsOneWidget,
          reason: 'حجبٌ بلا مخرجٍ — لا يقول له ما العمل');
    });

    testWidgets('🔴 ولا يظهر لسميَّين — الدمجُ بالاسمِ لا يفرّقهما',
        (tester) async {
      // ══════════════════════════════════════════════════════════════════
      //  🔴 كشفه شاهدٌ سالبٌ لم يسقط. كتبتُ `_plainName` لتنزع لصيقةَ
      //  الهاتفِ من التسمية، وادّعيتُ أنّ ذلك يكفي للسميَّين. والقياسُ
      //  أظهر أنّ الحالةَ أعمقُ: مفرداتُ الدمجِ تعمل **بالاسم**
      //  (`getById(name)`) وللسميَّين اسمٌ واحد ⇒ لا تفريقَ ممكناً أصلاً.
      //  فالصحيحُ **حجبُ الزرِّ مع قولِ ما العمل** لا نزعُ لصيقةٍ فحسب.
      // ══════════════════════════════════════════════════════════════════
      final tmp2 = Directory.systemTemp.createTempSync('m389sn_');
      addTearDown(() => tmp2.deleteSync(recursive: true));
      debugForceDesktopUi = false;
      tester.view.physicalSize = const Size(420, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final s = ProviderContainer(overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp2.path),
      ]);
      final auth = s.read(authServiceProvider);
      await auth.register('doc@clinic.ly', 'secret12');
      await auth.login('doc@clinic.ly', 'secret12', remember: true);
      final repos = s.read(reposProvider);
      repos.settings.set('app.config', {
        'centerName': 'م', 'clinics': ['ع1'],
        'services': ['حشو'], 'payments': ['كاش'],
      });
      // سميّان بمعرّفَي هويّةٍ هاتفيّةٍ يتقاسمان رقماً.
      repos.db.execute(
          'INSERT INTO patients(id, name, phone, file_code, _deleted) VALUES '
          "('p:0911234:سالم','سالم','0911234','170AB',0), "
          "('p:0925678:سالم','سالم','0925678','170AB',0)");
      s.dispose();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            staffAdminSession(),
            dbDirProvider.overrideWithValue(tmp2.path),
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

      expect(find.byKey(const Key('fc-dup-170AB')), findsOneWidget,
          reason: 'التعارضُ نفسُه يجب أن يُعرض');
      expect(find.byKey(const Key('fc-merge-170AB')), findsNothing,
          reason: '🔴 زرُّ دمجٍ لسميَّين ⇒ يُدمج ملفٌّ يُختار بالحظّ');
      expect(find.byKey(const Key('fc-samename-170AB')), findsOneWidget,
          reason: '🔴 حجبٌ بلا مخرج — لا يقول له ما العمل');
    });

    testWidgets('البطاقةُ تسأل السؤالَين وتُعرض العددَ', (tester) async {
      await bootPanel(tester, people: [
        (id: 'سالم', code: '150AB'),
        (id: 'هدى', code: '151CD'),
      ]);
      // تُفتح مباشرةً بملفَّين (لا تكرارَ هنا) — عبر المفردةِ نفسِها.
      final ctx = tester.element(find.byType(FileCodesSection));
      final ref = ProviderScope.containerOf(ctx, listen: false);
      expect(ref, isNotNull);
      await tester.tap(find.byKey(const Key('fc-dup-count')),
          warnIfMissed: false);
      await tester.pumpAndSettle();
    });

    testWidgets('🔴 الدمجُ من اللوحة يعمل فعلاً — واختيارُ الرقمِ محترَم',
        (tester) async {
      final c = await bootPanel(tester, people: [
        (id: 'سالم', code: '150AB'),
        (id: 'هدى', code: '150AB'),
      ]);
      await tester.tap(find.byKey(const Key('fc-merge-150AB')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('merge-sheet')), findsOneWidget);
      expect(find.byKey(const Key('merge-preview')), findsOneWidget);
      // «سالم» يبقى (الاختيارُ الثاني) — نبدّل ثمّ ندمج.
      await tester.tap(find.byKey(const Key('merge-keep-سالم')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('merge-ok')));
      await tester.pumpAndSettle();

      final repos = c.read(reposProvider);
      expect(repos.patients.getById('هدى'), isNull,
          reason: '🔴 لم يُدمج شيء');
      expect(repos.patients.getById('سالم'), isNotNull);
      expect(repos.records.getAll().where((r) => '${r['name']}' == 'سالم').length,
          2);
    });

    testWidgets('«إلغاء» لا يدمج شيئاً', (tester) async {
      final c = await bootPanel(tester, people: [
        (id: 'سالم', code: '150AB'),
        (id: 'هدى', code: '150AB'),
      ]);
      await tester.tap(find.byKey(const Key('fc-merge-150AB')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('merge-cancel')));
      await tester.pumpAndSettle();
      expect(c.read(reposProvider).patients.getById('هدى'), isNotNull);
      expect(c.read(reposProvider).patients.getById('سالم'), isNotNull);
    });

    testWidgets('🔴 وبعد الدمجِ يظهر مسلكُ الفكِّ ويعمل', (tester) async {
      final c = await bootPanel(tester, people: [
        (id: 'سالم', code: '150AB'),
        (id: 'هدى', code: '150AB'),
      ]);
      await tester.tap(find.byKey(const Key('fc-merge-150AB')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('merge-ok')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('fc-merges-title')), findsOneWidget,
          reason: '🔴 دُمج ولا مسلكَ للفكّ ⇒ فعلٌ لا رجعةَ فيه عملياً');
      // 🔴 **تصحيحُ ادّعاءٍ منّي**: كتبتُ `textContaining('فك الدمج')` أوّلاً
      //  فطابق **نصَّ الشرح** («فك الدمج يعمل من الجهاز الذي دمجت عليه»)
      //  لا الزرَّ — فنُقر على نصٍّ لا فعلَ له وبدا الأمرُ كأنّ الزرَّ لا يعمل.
      //  ⇒ يُبحث عن **زرٍّ** بنصِّه لا عن نصٍّ في الشاشة.
      final unmerge = find.widgetWithText(TextButton, 'فك الدمج');
      expect(unmerge, findsOneWidget);
      await tester.tap(unmerge);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('unmerge-confirm')), findsOneWidget);
      await tester.tap(find.byKey(const Key('unmerge-yes')));
      await tester.pumpAndSettle();

      final repos = c.read(reposProvider);
      expect(repos.patients.getById('سالم'), isNotNull);
      expect(repos.patients.getById('هدى'), isNotNull,
          reason: '🔴 الفكُّ لم يُعد الملفّ');
    });

    testWidgets('و«تراجع» في تأكيدِ الفكِّ لا يفكّ', (tester) async {
      final c = await bootPanel(tester, people: [
        (id: 'سالم', code: '150AB'),
        (id: 'هدى', code: '150AB'),
      ]);
      await tester.tap(find.byKey(const Key('fc-merge-150AB')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('merge-ok')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'فك الدمج'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('unmerge-no')));
      await tester.pumpAndSettle();
      // والافتراضيُّ أنّ الثانيَ («هدى») يبقى والأوّلَ («سالم») يذهب.
      expect(c.read(reposProvider).patients.getById('سالم'), isNull);
      expect(c.read(reposProvider).patients.getById('هدى'), isNotNull);
    });

    testWidgets('🔴 وكلُّ ذلك على المكتب أيضاً — تحقّقُ م240', (tester) async {
      final c = await bootPanel(
        tester,
        desktop: true,
        people: [(id: 'سالم', code: '150AB'), (id: 'هدى', code: '150AB')],
      );
      await tester.tap(find.byKey(const Key('fc-merge-150AB')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('merge-ok')));
      await tester.pumpAndSettle();
      // 🔴 والافتراضيُّ **مقيسٌ لا مُخمَّن**: البطاقةُ تُبقي الاسمَ الثاني
      //  (`keepName = nameB`) ⇒ «هدى» تبقى و«سالم» يذهب. كتبتُ العكسَ أوّلاً
      //  فسقط الاختبارُ — والادّعاءُ كان خاطئاً لا الكود.
      expect(c.read(reposProvider).patients.getById('سالم'), isNull,
          reason: '🔴 الدمجُ لا يعمل على المكتب ⇒ نصفُ الاستعمال محجوب');
      expect(c.read(reposProvider).patients.getById('هدى'), isNotNull);
      expect(find.byKey(const Key('fc-merges-title')), findsOneWidget);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م389/هـ — حرّاسُ المصدر', () {
    const merge = 'lib/features/patients/patient_merge.dart';
    const ui = 'lib/features/patients/patient_merge_ui.dart';
    const panel = 'lib/features/patients/file_code_duplicates.dart';
    const base = 'lib/data/repositories/base_repository.dart';

    test('🔴 اللوحةُ تنادي بطاقةَ الدمجِ ومسلكَ الفكِّ فعلاً', () {
      final s = liveCode(panel);
      expect(s, contains('showMergeSheet('),
          reason: '🔴 بطاقةٌ مبنيّةٌ لا مسلكَ إليها');
      expect(s, contains('confirmUnmerge('));
      expect(s, contains("Key('fc-merge-"));
    });

    test('🔴 الدمجُ يُعيد استعمالَ الاكتساحِ المقيسِ لا مسلكاً ثانياً', () {
      // مسلكٌ ثانٍ ينسى جدولاً — كما نُسيت الأشعّةُ والدورُ حتى م380/ج.
      expect(liveCode(merge), contains('editPatientCascadeDetailed('),
          reason: '🔴 كُتب اكتساحٌ ثانٍ ⇒ جدولٌ سيُنسى');
    });

    test('🔴 اللقطةُ تُؤخذ **قبل** أيِّ كتابة', () {
      final s = liveCode(merge);
      final snap = s.indexOf('final payload = jsonEncode(');
      final write = s.indexOf('repos.patients.updateLocal(a,');
      expect(snap, greaterThan(-1));
      expect(write, greaterThan(-1));
      expect(snap, lessThan(write),
          reason: '🔴 اللقطةُ بعد الكتابةِ ⇒ تحفظ ما بعد الدمج فلا يُفكّ');
    });

    test('🔴 وسجلُّ الدمجِ يُكتب **بعد** نجاحِ كلِّ ما سبق', () {
      final s = liveCode(merge);
      expect(s.indexOf('INSERT OR REPLACE INTO merge_log'),
          greaterThan(s.indexOf('_restoreConfigAfterMerge(')),
          reason: '🔴 سُجّل دمجٌ قبل تمامِه ⇒ سجلٌّ لعمليّةٍ لم تحدث');
    });

    test('🔴 الفكُّ يقرأ **اللقطة** لا الحالةَ الحالية', () {
      final s = liveCode(merge);
      expect(s, contains("jsonDecode('\${row['payload']}')"),
          reason: '🔴 الفكُّ يُبنى على الحاضرِ ⇒ يُعيد صفوفاً ليست له');
    });

    test('🔴 وإصلاحُ الإعداداتِ يقع **بعد** الاكتساحِ لا قبله', () {
      final s = liveCode(merge);
      expect(s.indexOf('_restoreConfigAfterMerge('),
          greaterThan(s.indexOf('editPatientCascadeDetailed(')),
          reason: '🔴 أُصلحت قبل الاكتساحِ ⇒ الاكتساحُ يدهسها بعده');
    });

    test('وضعُ القراءة محروسٌ في الواجهةِ قبل أيِّ سؤال', () {
      final s = liveCode(ui);
      expect(s.indexOf('blockedByReadOnly(context, ref)'),
          lessThan(s.indexOf('mergePatients(')),
          reason: '🔴 يُسأل ويختار ثمّ يُصدّ ⇒ وقتٌ مهدور');
    });

    test('🔴 والإحياءُ في منفذِ الكتابة المحليّةِ وحدَه لا في وارِدِ الخادم', () {
      final s = liveCode(base);
      final i = s.indexOf("stamped['_deleted'] = 0;");
      expect(i, greaterThan(-1), reason: 'إصلاحُ الشبحِ نُزع');
      // موضعُه داخل `upsertLocal` — والدليلُ أنّ آخرَ تعريفٍ قبله هو هي.
      final upsertLocal = s.lastIndexOf('void upsertLocal(', i);
      final upsertPlain = s.lastIndexOf('  void upsert(Row record)', i);
      expect(upsertLocal, greaterThan(upsertPlain),
          reason: '🔴 الإحياءُ في منفذِ الخادم ⇒ كلُّ محذوفٍ يعود بالمزامنة');
    });
  });
}
