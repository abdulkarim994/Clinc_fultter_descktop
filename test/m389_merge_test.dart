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

String dumpDatabase(LocalDb db) => jsonEncode({
  for (final row in db.query(
    "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
  ))
    '${row['name']}': db.query('SELECT * FROM "${row['name']}"'),
});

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

    void seedPair({String? codeA = '150AB', String? codeB = '150AB'}) {
      repos.patients.upsertLocal({
        'id': 'سالم',
        'name': 'سالم',
        'phone': '0911',
        'file_code': ?codeA,
      });
      repos.patients.upsertLocal({
        'id': 'سالم ع',
        'name': 'سالم ع',
        'phone': '0922',
        'file_code': ?codeB,
      });
      repos.records.upsertLocal({
        'id': 'r1',
        'name': 'سالم',
        'clinic': 'ع1',
        'date': '2026-01-01',
        'amount': 100.5,
        'paid': 40.25,
      });
      repos.records.upsertLocal({
        'id': 'r2',
        'name': 'سالم ع',
        'clinic': 'ع1',
        'date': '2026-01-02',
        'amount': 200.75,
        'paid': 0,
      });
      repos.debts.upsertLocal({
        'id': 'd1',
        'name': 'سالم',
        'clinic': 'ع1',
        'total_amount': 300.0,
        'paid_amount': 0,
        'remaining': 300.0,
      });
      // 🔴 والأشعّةُ: اسمُ المريض في `patient_name` و`name` عنوانُ الصورة.
      repos.xrays.upsertLocal({
        'id': 'x1',
        'name': 'أ',
        'patient_name': 'سالم',
        'clinic': 'ع1',
      });
    }

    test('ينقل كلَّ ما يرتبط بالاسم إلى الملفِّ الباقي', () {
      seedPair();
      final out = mergePatients(
        repos,
        from: 'سالم',
        into: 'سالم ع',
        keptCode: '150AB',
      );
      expect(out.outcome, MergeOutcome.done);
      expect(
        repos.records.getAll().where((r) => '${r['name']}' == 'سالم ع').length,
        2,
      );
      expect(
        repos.debts.getAll().where((r) => '${r['name']}' == 'سالم ع').length,
        1,
      );
      expect(
        repos.patients.getById('سالم'),
        isNull,
        reason: 'الذاهبُ لم يُختم',
      );
    });

    test('🔴 والأشعّةُ تنتقل بلا دهسِ عنوانِ الصورة', () {
      seedPair();
      mergePatients(repos, from: 'سالم', into: 'سالم ع', keptCode: '150AB');
      final x = repos.xrays.getAll().firstWhere((r) => '${r['id']}' == 'x1');
      expect(x['patient_name'], 'سالم ع');
      expect(
        x['name'],
        'أ',
        reason: '🔴 عنوانُ الصورة دُهس باسم المريض (م355)',
      );
    });

    test(
      'm399: owner chooses surviving identity; equal code survives either direction',
      () {
        seedPair();
        mergePatients(repos, from: 'سالم', into: 'سالم ع', keptCode: '150AB');
        expect(
          repos.patients.getById('سالم ع')?['file_code'],
          '150AB',
          reason: 'اختار رقمَ الذاهبِ فلم يُحترم',
        );

        // ومرّةً أخرى بالعكس على قاعدةٍ نظيفة.
        db.execute('DELETE FROM patients');
        db.execute('DELETE FROM records');
        db.execute('DELETE FROM debts');
        db.execute('DELETE FROM xrays');
        db.execute('DELETE FROM merge_log');
        seedPair();
        final reverse = mergePatients(
          repos,
          from: 'سالم ع',
          into: 'سالم',
          keptCode: '150AB',
        );
        expect(reverse.outcome, MergeOutcome.done);
        expect(repos.patients.getById('سالم')?['file_code'], '150AB');
        expect(repos.patients.getById('سالم ع'), isNull);
      },
    );

    test('🔴 يرفض رقماً من خارج الملفَّين — وإلا تخطّى حرّاسَ م388', () {
      seedPair();
      repos.patients.upsertLocal({
        'id': 'ثالث',
        'name': 'ثالث',
        'file_code': '199ZZ',
      });
      final before = dumpDatabase(db);
      final writes = db.queryFirst('SELECT total_changes() AS n')!['n'];
      final out = mergePatients(
        repos,
        from: 'سالم',
        into: 'سالم ع',
        keptCode: '199ZZ',
      );
      expect(out.outcome, MergeOutcome.codeMismatch);
      expect(out.rows, 0);
      expect(out.mergeId, isNull);
      expect(dumpDatabase(db), before);
      expect(db.queryFirst('SELECT total_changes() AS n')!['n'], writes);
      // ولا شيءَ حدث.
      expect(repos.patients.getById('سالم'), isNotNull);
      expect(repos.patients.getById('ثالث')?['file_code'], '199ZZ');
    });

    // م413 — العقد تعمّم بطلب المالك: الرقم الباقي يختاره المالك من رقمَي
    // الملفين. هذه الحلقة توثّق العقد الجديد: kept يطابق أحد الملفين ⇒ دمج،
    // وإلا رفضٌ ذرّيٌّ بلا كتابة ولا ركلة مزامنة ولا قيد دمج.
    for (final policy
        in <
          ({
            String? a,
            String? b,
            String kept,
            bool applies, // true ⇒ يندمج، false ⇒ رفض ذرّي
          })
        >[
          (a: '150AB', b: '151CD', kept: '150AB', applies: true),
          (a: '150AB', b: '151CD', kept: '151CD', applies: true),
          (a: '150AB', b: '150AB', kept: '150AB', applies: true),
          (a: '150AB', b: '', kept: '150AB', applies: true),
          (a: '', b: '150AB', kept: '150AB', applies: true),
          (a: '', b: '', kept: '', applies: true),
          (a: null, b: null, kept: '', applies: true),
          // 🔴 الشواهد السالبة الحقيقية — رقمٌ لا يطابق أيّ ملف:
          (a: '150AB', b: '151CD', kept: '999ZZ', applies: false),
          (
            a: '150AB',
            b: '150AB',
            kept: '',
            applies: false,
          ), // لا نمحو رقماً قائماً
          (a: '', b: '150AB', kept: '', applies: false),
        ]) {
      test('m413 merge codes ${policy.applies ? "apply" : "reject"}: '
          '(a: ${policy.a}, b: ${policy.b}, kept: ${policy.kept})', () {
        seedPair(codeA: policy.a, codeB: policy.b);
        final before = dumpDatabase(db);
        final writes = db.queryFirst('SELECT total_changes() AS n')!['n'];
        var kicks = 0;
        db.setSyncKicker(() => kicks++);
        final out = mergePatients(
          repos,
          from: 'سالم',
          into: 'سالم ع',
          keptCode: policy.kept,
        );
        if (policy.applies) {
          expect(
            out.outcome,
            MergeOutcome.done,
            reason: 'الرقم المختار يطابق أحد الملفين ⇒ يندمج',
          );
          expect(out.mergeId, isNotNull, reason: 'قابلٌ للفك — قيدٌ كُتب');
        } else {
          expect(out.outcome, MergeOutcome.codeMismatch);
          expect(out.rows, 0);
          expect(out.mergeId, isNull);
          expect(dumpDatabase(db), before);
          expect(db.queryFirst('SELECT total_changes() AS n')!['n'], writes);
          expect(kicks, 0);
          expect(listMerges(repos), isEmpty);
        }
      });
    }

    test('يرفض دمجَ ملفٍّ في نفسِه', () {
      seedPair();
      expect(
        mergePatients(
          repos,
          from: 'سالم',
          into: 'سالم',
          keptCode: '150AB',
        ).outcome,
        MergeOutcome.sameFile,
      );
    });

    test('🔴 لكنّه **يقبل** ملفَّين يفترقان بـ«ي/ى» — أشهرُ حالةِ دمج', () {
      // كشفه شاهدُ التكافؤ المالي: `normAr` تطويهما فبدا الملفّان واحداً.
      repos.patients.upsertLocal({
        'id': 'المرزوقي',
        'name': 'المرزوقي',
        'file_code': '150AB',
      });
      repos.patients.upsertLocal({
        'id': 'المرزوقى',
        'name': 'المرزوقى',
        'file_code': '150AB',
      });
      repos.records.upsertLocal({
        'id': 'r9',
        'name': 'المرزوقي',
        'clinic': 'ع1',
        'amount': 50.0,
      });
      final out = mergePatients(
        repos,
        from: 'المرزوقي',
        into: 'المرزوقى',
        keptCode: '150AB',
      );
      expect(
        out.outcome,
        MergeOutcome.done,
        reason: '🔴 رُفض دمجٌ حقيقيٌّ بحجّةِ «الملفان واحد»',
      );
      expect(repos.records.getAll().first['name'], 'المرزوقى');
    });

    test('يرفض ملفاً غيرَ موجود', () {
      seedPair();
      expect(
        mergePatients(
          repos,
          from: 'لا-أحد',
          into: 'سالم',
          keptCode: '150AB',
        ).outcome,
        MergeOutcome.noSuchFile,
      );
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
          }),
        ],
      );
      final out = mergePatients(
        repos,
        from: 'سالم',
        into: 'سالم ع',
        keptCode: '150AB',
      );
      expect(out.outcome, MergeOutcome.readOnly);
      expect(
        jsonEncode(repos.records.getAll()),
        before,
        reason: '🔴 نُفّذ نصفُ الدمج ثمّ صُدّ ⇒ حالةٌ وسطى لا تُفكّ',
      );
      expect(listMerges(repos), isEmpty, reason: 'سُجّل دمجٌ لم يحدث');
    });

    test('المعاينةُ تعدّ ما سينتقل قبل التنفيذ', () {
      seedPair(codeB: '151CD');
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
      expect(
        describeMergeRows(const {'records': 47, 'debts': 3}),
        '47 سجل · 3 دين',
      );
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
      repos.patients.upsertLocal({
        'id': 'أ',
        'name': 'أ',
        'file_code': '150AB',
      });
      repos.patients.upsertLocal({
        'id': 'ب',
        'name': 'ب',
        'file_code': '150AB',
      });
      repos.settings.set('app.config', {
        'patientMedical': {
          'أ': {'note': 'حساسية بنسلين'},
          'ب': {'note': 'سكري'},
        },
      });

      mergePatients(repos, from: 'أ', into: 'ب', keptCode: '150AB');

      final cfg = repos.settings.get('app.config') as Map;
      final med = cfg['patientMedical'] as Map;
      expect(med['ب'], {
        'note': 'سكري',
      }, reason: '🔴🔴 معلوماتُ الملفِّ الباقي دُهست بمعلوماتِ الذاهب');
    });

    test('وحيث لا معلوماتَ للباقي تُنقل معلوماتُ الذاهبِ فلا تضيع', () {
      repos.patients.upsertLocal({
        'id': 'أ',
        'name': 'أ',
        'file_code': '150AB',
      });
      repos.patients.upsertLocal({
        'id': 'ب',
        'name': 'ب',
        'file_code': '150AB',
      });
      repos.settings.set('app.config', {
        'patientMedical': {
          'أ': {'note': 'حساسية بنسلين'},
        },
      });
      final merged = mergePatients(
        repos,
        from: 'أ',
        into: 'ب',
        keptCode: '150AB',
      );
      expect(merged.outcome, MergeOutcome.done);
      final med =
          (repos.settings.get('app.config') as Map)['patientMedical'] as Map;
      expect(med['ب'], {
        'note': 'حساسية بنسلين',
      }, reason: '🔴 معلوماتٌ طبيّةٌ ضاعت بالدمج');
    });

    test('والمعاينةُ تُعلن التعارضَ فيُخبَر المالكُ قبل أن يقرّر', () {
      repos.patients.upsertLocal({
        'id': 'أ',
        'name': 'أ',
        'file_code': '150AB',
      });
      repos.patients.upsertLocal({
        'id': 'ب',
        'name': 'ب',
        'file_code': '150AB',
      });
      repos.settings.set('app.config', {
        'patientMedical': {
          'أ': {'n': 1},
          'ب': {'n': 2},
        },
      });
      expect(previewMerge(repos, from: 'أ', into: 'ب').medicalConflict, isTrue);
      repos.settings.set('app.config', {
        'patientMedical': {
          'أ': {'n': 1},
        },
      });
      expect(
        previewMerge(repos, from: 'أ', into: 'ب').medicalConflict,
        isFalse,
      );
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
        'id': 'أ',
        'name': 'أ',
        'phone': '0911',
        'file_code': '150AB',
        'notes': 'ملاحظةٌ مهمّة',
      });
      repos.patients.upsertLocal({
        'id': 'ب',
        'name': 'ب',
        'file_code': '150AB',
      });
      repos.records.upsertLocal({
        'id': 'r1',
        'name': 'أ',
        'clinic': 'ع1',
        'amount': 100.5,
      });
      repos.records.upsertLocal({
        'id': 'r2',
        'name': 'ب',
        'clinic': 'ع1',
        'amount': 200.75,
      });
      repos.xrays.upsertLocal({'id': 'x1', 'name': 'ص', 'patient_name': 'أ'});
    });
    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
      syncFlags.resetForTest();
    });

    test('🔴 يُعيد الملفَّ بصفِّه ورقمِه وملاحظاته', () {
      final m = mergePatients(repos, from: 'أ', into: 'ب', keptCode: '150AB');
      expect(
        unmergePatients(repos, mergeId: m.mergeId!).outcome,
        UnmergeOutcome.done,
      );
      final a = repos.patients.getById('أ');
      expect(a, isNotNull, reason: '🔴 الملفُّ لم يعد');
      expect(a?['file_code'], '150AB');
      expect(a?['phone'], '0911');
      expect(a?['notes'], 'ملاحظةٌ مهمّة');
      expect(
        repos.patients.getById('ب')?['file_code'],
        '150AB',
        reason: 'رقمُ الباقي لم يعد لما كان',
      );
    });

    test('🔴 ويُعيد صفوفَه هي وحدَها — لا صفوفَ الملفِّ الباقي', () {
      final m = mergePatients(repos, from: 'أ', into: 'ب', keptCode: '150AB');
      unmergePatients(repos, mergeId: m.mergeId!);
      final r1 = repos.records.getAll().firstWhere((r) => r['id'] == 'r1');
      final r2 = repos.records.getAll().firstWhere((r) => r['id'] == 'r2');
      expect(r1['name'], 'أ');
      expect(
        r2['name'],
        'ب',
        reason: '🔴🔴 صفُّ الملفِّ الباقي نُقل إلى الذاهب ⇒ حسابُ مريضٍ فُسد',
      );
      expect(repos.xrays.getAll().first['patient_name'], 'أ');
      expect(repos.xrays.getAll().first['name'], 'ص');
    });

    test('🔴 وما أُضيف **بعد** الدمج يبقى للباقي — لا تخمين', () {
      final m = mergePatients(repos, from: 'أ', into: 'ب', keptCode: '150AB');
      repos.records.upsertLocal({
        'id': 'r3',
        'name': 'ب',
        'clinic': 'ع1',
        'amount': 9.99,
      });
      unmergePatients(repos, mergeId: m.mergeId!);
      expect(
        repos.records.getAll().firstWhere((r) => r['id'] == 'r3')['name'],
        'ب',
        reason: 'خُمِّن انتماءُ زيارةٍ بعد الدمج ⇒ تخمينٌ على بياناتِ مريض',
      );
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
      repos.patients.upsertLocal({
        'id': 'المرزوقي',
        'name': 'المرزوقي',
        'file_code': '160AB',
      });
      repos.patients.upsertLocal({
        'id': 'المرزوقى',
        'name': 'المرزوقى',
        'file_code': '160AB',
      });
      repos.records.upsertLocal({
        'id': 'ra',
        'name': 'المرزوقي',
        'clinic': 'ع1',
        'amount': 11.11,
      });
      repos.records.upsertLocal({
        'id': 'rb',
        'name': 'المرزوقى',
        'clinic': 'ع1',
        'amount': 22.22,
      });

      final m = mergePatients(
        repos,
        from: 'المرزوقي',
        into: 'المرزوقى',
        keptCode: '160AB',
      );
      expect(m.outcome, MergeOutcome.done);
      expect(
        unmergePatients(repos, mergeId: m.mergeId!).outcome,
        UnmergeOutcome.done,
      );

      expect(
        repos.records.getAll().firstWhere((r) => r['id'] == 'ra')['name'],
        'المرزوقي',
      );
      expect(
        repos.records.getAll().firstWhere((r) => r['id'] == 'rb')['name'],
        'المرزوقى',
        reason:
            '🔴🔴 صفُّ الملفِّ الباقي انتقل إلى الذاهبِ — والمجموعُ '
            'لم يتغيّر فلا يمسكه إلا فحصُ الاسم',
      );
    });

    test('الفكُّ مرّتين لا يكرّر شيئاً', () {
      final m = mergePatients(repos, from: 'أ', into: 'ب', keptCode: '150AB');
      expect(
        unmergePatients(repos, mergeId: m.mergeId!).outcome,
        UnmergeOutcome.done,
      );
      expect(
        unmergePatients(repos, mergeId: m.mergeId!).outcome,
        UnmergeOutcome.alreadyUndone,
      );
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
      expect(
        liveCode('lib/data/sync/entities.dart').contains('merge_log'),
        isFalse,
        reason: '🔴 سجلُّ الدمج صار يُرفع ⇒ مساحةُ حسابِ المالك (86٪)',
      );
      expect(
        db.query("SELECT name FROM sqlite_master WHERE name='merge_log'"),
        isNotEmpty,
        reason: 'الجدولُ غيرُ منشأ',
      );
    });

    test('كلُّ رسالةٍ فيها مخرج — دمجاً وفكّاً', () {
      for (final o in MergeOutcome.values) {
        final msg = mergeOutcomeMessage(o, rows: 3, into: 'ب');
        expect(msg.trim(), isNotEmpty, reason: '$o');
      }
      for (final o in UnmergeOutcome.values) {
        expect(
          unmergeOutcomeMessage(o, rows: 3).trim(),
          isNotEmpty,
          reason: '$o',
        );
      }
      // ورسالةُ النجاحِ تُطمئن على المال صريحاً.
      expect(
        mergeOutcomeMessage(MergeOutcome.done, rows: 3, into: 'ب'),
        contains('مبلغ'),
      );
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
          'file_code': e.code,
        });
        repos.records.upsertLocal({
          'id': 'r-${e.id}',
          'name': e.id,
          'clinic': 'ع1',
          'amount': 10.0,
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

    Future<void> acceptMerge(WidgetTester tester, Repositories repos) async {
      final before = dumpDatabase(repos.db);
      final writes = repos.db.queryFirst('SELECT total_changes() AS n')!['n'];
      final ok = find.byKey(const Key('merge-ok'));
      final accept = find.byKey(const Key('merge-confirm-pair'));
      expect(tester.widget<TextButton>(ok).onPressed, isNull);
      await tester.ensureVisible(ok);
      await tester.tap(ok);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('merge-sheet')), findsOneWidget);
      expect(dumpDatabase(repos.db), before);
      expect(repos.db.queryFirst('SELECT total_changes() AS n')!['n'], writes);
      await tester.ensureVisible(accept);
      expect(accept.hitTestable(), findsOneWidget);
      expect(tester.widget<CheckboxListTile>(accept).value, isFalse);
      await tester.tap(accept);
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(accept).value, isTrue);
      expect(tester.widget<TextButton>(ok).onPressed, isNotNull);
      // Accepting the statement only arms the final action; it does not write.
      expect(dumpDatabase(repos.db), before);
      expect(repos.db.queryFirst('SELECT total_changes() AS n')!['n'], writes);
      await tester.ensureVisible(ok);
    }

    testWidgets('🔴 زرُّ الدمجِ يظهر لرقمٍ يحمله ملفّان', (tester) async {
      await bootPanel(
        tester,
        people: [(id: 'سالم', code: '150AB'), (id: 'هدى', code: '150AB')],
      );
      expect(find.byKey(const Key('fc-merge-150AB')), findsOneWidget);
    });

    testWidgets('🔴 ولا يظهر لثلاثةِ ملفّاتٍ — لا يُخمَّن أيٌّ في أيّ', (
      tester,
    ) async {
      await bootPanel(
        tester,
        people: [
          (id: 'سالم', code: '150AB'),
          (id: 'هدى', code: '150AB'),
          (id: 'علي', code: '150AB'),
        ],
      );
      expect(find.byKey(const Key('fc-merge-150AB')), findsNothing);
      expect(
        find.textContaining('ثلاثة ملفات'),
        findsOneWidget,
        reason: 'حجبٌ بلا مخرجٍ — لا يقول له ما العمل',
      );
    });

    testWidgets(
      'same-name equal-code pair: manual exact ID choice, then confirmation',
      (tester) async {
        // Modern merge uses registry IDs, not the identical display names.
        // Selecting a survivor or accepting a direction must not itself write.
        final tmp2 = Directory.systemTemp.createTempSync('m389sn_');
        addTearDown(() => tmp2.deleteSync(recursive: true));
        debugForceDesktopUi = false;
        tester.view.physicalSize = const Size(420, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        final s = ProviderContainer(
          overrides: [
            staffAdminSession(),
            dbDirProvider.overrideWithValue(tmp2.path),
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
        // سميّان بمعرّفَي هويّةٍ هاتفيّةٍ يتقاسمان رقماً.
        repos.db.execute(
          'INSERT INTO patients(id, name, phone, file_code, _deleted) VALUES '
          "('p:0911234:سالم','سالم','0911234','170AB',0), "
          "('p:0925678:سالم','سالم','0925678','170AB',0)",
        );
        for (final phone in ['0911234', '0925678']) {
          repos.records.upsertLocal({
            'id': 'r-$phone',
            'patient_id': 'p:$phone:سالم',
            'name': 'سالم',
            'phone': phone,
            'clinic': 'ع1',
            'amount': 10.0,
          });
        }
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

        expect(
          find.byKey(const Key('fc-dup-170AB')),
          findsOneWidget,
          reason: 'التعارضُ نفسُه يجب أن يُعرض',
        );
        final c = ProviderScope.containerOf(
          tester.element(find.byType(FileCodesSection)),
          listen: false,
        );
        final liveRepos = c.read(reposProvider);
        final before = dumpDatabase(liveRepos.db);
        expect(find.byKey(const Key('fc-merge-170AB')), findsOneWidget);
        await tester.tap(find.byKey(const Key('fc-merge-170AB')));
        await tester.pumpAndSettle();
        const firstId = 'p:0911234:سالم', secondId = 'p:0925678:سالم';
        expect(find.byKey(const Key('merge-keep-$firstId')), findsOneWidget);
        expect(find.byKey(const Key('merge-keep-$secondId')), findsOneWidget);
        await tester.tap(find.byKey(const Key('merge-keep-$firstId')));
        await tester.pumpAndSettle();
        expect(dumpDatabase(liveRepos.db), before);
        expect(
          tester.widget<Text>(find.byKey(const Key('merge-preview'))).data,
          '1 سجل',
        );
        await acceptMerge(tester, liveRepos);
        // A new direction invalidates the earlier acceptance.
        await tester.ensureVisible(
          find.byKey(const Key('merge-keep-$secondId')),
        );
        await tester.tap(find.byKey(const Key('merge-keep-$secondId')));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<CheckboxListTile>(
                find.byKey(const Key('merge-confirm-pair')),
              )
              .value,
          isFalse,
        );
        expect(
          tester
              .widget<TextButton>(find.byKey(const Key('merge-ok')))
              .onPressed,
          isNull,
        );
        await tester.tap(find.byKey(const Key('merge-keep-$firstId')));
        await tester.pumpAndSettle();
        expect(dumpDatabase(liveRepos.db), before);
        await acceptMerge(tester, liveRepos);
        await tester.tap(find.byKey(const Key('merge-ok')));
        await tester.pumpAndSettle();
        expect(liveRepos.patients.getById(secondId), isNull);
        expect(liveRepos.patients.getById(firstId)?['file_code'], '170AB');
        for (final phone in ['0911234', '0925678']) {
          final row = liveRepos.records.getById('r-$phone')!;
          expect(row['patient_id'], firstId);
          expect(row['phone'], '0911234');
          expect(row['amount'], 10.0);
        }
        expect(listMerges(liveRepos).single.fromName, 'سالم');
      },
    );

    testWidgets(
      'merge preview shows direction/count and awaits explicit acceptance',
      (tester) async {
        final c = await bootPanel(
          tester,
          people: [(id: 'سالم', code: '150AB'), (id: 'هدى', code: '150AB')],
        );
        final repos = c.read(reposProvider);
        final before = dumpDatabase(repos.db);
        await tester.tap(find.byKey(const Key('fc-merge-150AB')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('merge-sheet')), findsOneWidget);
        expect(find.byKey(const Key('merge-keep-سالم')), findsOneWidget);
        expect(find.byKey(const Key('merge-keep-هدى')), findsOneWidget);
        expect(
          tester.widget<Text>(find.byKey(const Key('merge-preview'))).data,
          '1 سجل',
        );
        expect(
          tester.widget<Text>(find.byKey(const Key('merge-direction'))).data,
          contains('سالم'),
        );
        expect(
          tester.widget<Text>(find.byKey(const Key('merge-code-status'))).data,
          contains('150AB'),
        );
        expect(dumpDatabase(repos.db), before);
        await acceptMerge(tester, repos);
        await tester.tap(find.byKey(const Key('merge-cancel')));
        await tester.pumpAndSettle();
        expect(
          dumpDatabase(repos.db),
          before,
          reason: 'Even accepted preview is not a committed merge',
        );
      },
    );

    testWidgets('🔴 الدمجُ من اللوحة يعمل فعلاً — واختيارُ الرقمِ محترَم', (
      tester,
    ) async {
      final c = await bootPanel(
        tester,
        people: [(id: 'سالم', code: '150AB'), (id: 'هدى', code: '150AB')],
      );
      await tester.tap(find.byKey(const Key('fc-merge-150AB')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('merge-sheet')), findsOneWidget);
      expect(find.byKey(const Key('merge-preview')), findsOneWidget);
      // «سالم» يبقى (الاختيارُ الثاني) — نبدّل ثمّ ندمج.
      await tester.tap(find.byKey(const Key('merge-keep-سالم')));
      await tester.pumpAndSettle();
      await acceptMerge(tester, c.read(reposProvider));
      await tester.tap(find.byKey(const Key('merge-ok')));
      await tester.pumpAndSettle();

      final repos = c.read(reposProvider);
      expect(repos.patients.getById('هدى'), isNull, reason: '🔴 لم يُدمج شيء');
      expect(repos.patients.getById('سالم'), isNotNull);
      expect(
        repos.records.getAll().where((r) => '${r['name']}' == 'سالم').length,
        2,
      );
    });

    testWidgets('«إلغاء» لا يدمج شيئاً', (tester) async {
      final c = await bootPanel(
        tester,
        people: [(id: 'سالم', code: '150AB'), (id: 'هدى', code: '150AB')],
      );
      await tester.tap(find.byKey(const Key('fc-merge-150AB')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('merge-cancel')));
      await tester.pumpAndSettle();
      expect(c.read(reposProvider).patients.getById('هدى'), isNotNull);
      expect(c.read(reposProvider).patients.getById('سالم'), isNotNull);
    });

    testWidgets('🔴 وبعد الدمجِ يظهر مسلكُ الفكِّ ويعمل', (tester) async {
      final c = await bootPanel(
        tester,
        people: [(id: 'سالم', code: '150AB'), (id: 'هدى', code: '150AB')],
      );
      await tester.tap(find.byKey(const Key('fc-merge-150AB')));
      await tester.pumpAndSettle();
      await acceptMerge(tester, c.read(reposProvider));
      await tester.tap(find.byKey(const Key('merge-ok')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('fc-merges-title')),
        findsOneWidget,
        reason: '🔴 دُمج ولا مسلكَ للفكّ ⇒ فعلٌ لا رجعةَ فيه عملياً',
      );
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
      expect(
        repos.patients.getById('هدى'),
        isNotNull,
        reason: '🔴 الفكُّ لم يُعد الملفّ',
      );
    });

    testWidgets('و«تراجع» في تأكيدِ الفكِّ لا يفكّ', (tester) async {
      final c = await bootPanel(
        tester,
        people: [(id: 'سالم', code: '150AB'), (id: 'هدى', code: '150AB')],
      );
      await tester.tap(find.byKey(const Key('fc-merge-150AB')));
      await tester.pumpAndSettle();
      await acceptMerge(tester, c.read(reposProvider));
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
      await acceptMerge(tester, c.read(reposProvider));
      await tester.tap(find.byKey(const Key('merge-ok')));
      await tester.pumpAndSettle();
      // 🔴 والافتراضيُّ **مقيسٌ لا مُخمَّن**: البطاقةُ تُبقي الاسمَ الثاني
      //  (`keepName = nameB`) ⇒ «هدى» تبقى و«سالم» يذهب. كتبتُ العكسَ أوّلاً
      //  فسقط الاختبارُ — والادّعاءُ كان خاطئاً لا الكود.
      expect(
        c.read(reposProvider).patients.getById('سالم'),
        isNull,
        reason: '🔴 الدمجُ لا يعمل على المكتب ⇒ نصفُ الاستعمال محجوب',
      );
      expect(c.read(reposProvider).patients.getById('هدى'), isNotNull);
      expect(find.byKey(const Key('fc-merges-title')), findsOneWidget);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م389/هـ — حرّاسُ المصدر', () {
    const merge = 'lib/features/patients/patient_merge.dart';
    const guard = 'lib/features/patients/patient_identity_guard.dart';
    const ui = 'lib/features/patients/patient_merge_ui.dart';
    const panel = 'lib/features/patients/file_code_duplicates.dart';
    const base = 'lib/data/repositories/base_repository.dart';

    test('🔴 اللوحةُ تنادي بطاقةَ الدمجِ ومسلكَ الفكِّ فعلاً', () {
      final s = liveCode(panel);
      expect(
        s,
        contains('showMergeSheet('),
        reason: '🔴 بطاقةٌ مبنيّةٌ لا مسلكَ إليها',
      );
      expect(s, contains('confirmUnmerge('));
      expect(s, contains("Key('fc-merge-"));
    });

    test('🔴 الدمجُ يُعيد استعمالَ الاكتساحِ المقيسِ لا مسلكاً ثانياً', () {
      // مسلكٌ ثانٍ ينسى جدولاً — كما نُسيت الأشعّةُ والدورُ حتى م380/ج.
      expect(
        liveCode(merge),
        contains('mergePatientIdentity('),
        reason: '🔴 كُتب اكتساحٌ ثانٍ ⇒ جدولٌ سيُنسى',
      );
      final shared = liveCode(guard);
      expect(shared, contains('IdentityCascadeResult renamePatientIdentity('));
      expect(shared, contains('mergePatientIdentity('));
      final renameStart = shared.indexOf(
        'IdentityCascadeResult renamePatientIdentity(',
      );
      final mergeStart = shared.indexOf('mergePatientIdentity(');
      final engineStart = shared.indexOf('}) _apply(');
      expect(mergeStart, greaterThan(renameStart));
      expect(engineStart, greaterThan(mergeStart));
      expect(shared.substring(renameStart, mergeStart), contains('=> _apply('));
      expect(
        shared.substring(mergeStart, engineStart),
        contains('return _apply('),
      );
      expect(shared, contains('identityRepo(repos, t).upsertLocal('));
    });

    test('🔴 اللقطةُ تُؤخذ **قبل** أيِّ كتابة', () {
      final s = liveCode(guard);
      final snap = s.indexOf('final snapshot = <String, Object?>{');
      final write = s.indexOf('identityRepo(repos, t).upsertLocal(');
      expect(snap, greaterThan(-1));
      expect(write, greaterThan(-1));
      expect(
        snap,
        lessThan(write),
        reason: '🔴 اللقطةُ بعد الكتابةِ ⇒ تحفظ ما بعد الدمج فلا يُفكّ',
      );
    });

    test('🔴 وسجلُّ الدمجِ يُكتب **بعد** نجاحِ كلِّ ما سبق', () {
      final s = liveCode(merge);
      final apply = s.indexOf('final applied = mergePatientIdentity(');
      expect(apply, greaterThan(-1));
      expect(s.indexOf('repos.db.transaction<'), lessThan(apply));
      expect(
        s.indexOf('INSERT INTO merge_log'),
        greaterThan(apply),
        reason: '🔴 سُجّل دمجٌ قبل تمامِه ⇒ سجلٌّ لعمليّةٍ لم تحدث',
      );
    });

    test('🔴 الفكُّ يقرأ **اللقطة** لا الحالةَ الحالية', () {
      final s = liveCode(merge);
      expect(
        s,
        contains("jsonDecode('\${row['payload']}')"),
        reason: '🔴 الفكُّ يُبنى على الحاضرِ ⇒ يُعيد صفوفاً ليست له',
      );
    });

    test(
      'm399 config conflicts planned before writes; target values win in shared helper',
      () {
        final s = liveCode(guard);
        final plan = s.indexOf('out.putIfAbsent(mapped, () => raw[key]);');
        final write = s.indexOf('identityRepo(repos, t).upsertLocal(');
        expect(plan, greaterThan(-1));
        expect(plan, lessThan(write));
        expect(
          s.indexOf("repos.settings.set('app.config', cfg)"),
          greaterThan(write),
        );
      },
    );

    test('وضعُ القراءة محروسٌ في الواجهةِ قبل أيِّ سؤال', () {
      final s = liveCode(ui);
      expect(
        s.indexOf('blockedByReadOnly(context, ref)'),
        lessThan(s.indexOf('mergePatients(')),
        reason: '🔴 يُسأل ويختار ثمّ يُصدّ ⇒ وقتٌ مهدور',
      );
    });

    test(
      '🔴 والإحياءُ في منفذِ الكتابة المحليّةِ وحدَه لا في وارِدِ الخادم',
      () {
        final s = liveCode(base);
        final i = s.indexOf("stamped['_deleted'] = 0;");
        expect(i, greaterThan(-1), reason: 'إصلاحُ الشبحِ نُزع');
        // موضعُه داخل `upsertLocal` — والدليلُ أنّ آخرَ تعريفٍ قبله هو هي.
        final upsertLocal = s.lastIndexOf('void upsertLocal(', i);
        final upsertPlain = s.lastIndexOf('  void upsert(Row record)', i);
        expect(
          upsertLocal,
          greaterThan(upsertPlain),
          reason: '🔴 الإحياءُ في منفذِ الخادم ⇒ كلُّ محذوفٍ يعود بالمزامنة',
        );
      },
    );
  });
}
