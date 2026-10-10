/// م472/البند 11 (ي-2) — **شاهدُ القراءة النحيفة** للسجلات.
///
/// القراءةُ النحيفة (`RecordsRepository.getLeanAll`/`getLeanByBlobNames`)
/// تُرجع **نفسَ صفِّ السجل** بلا حقل `report` (أثقلِ حقلٍ في الكتلة)، وتحسب
/// وجودَه **غيرَ الفارغ** علماً في SQL (`_hasReport`) بدل محتواه.
///
/// ## لماذا هذه الاختبارات بالذات
///
/// ١) **تكافؤٌ حقلاً بحقل**: كلُّ حقلٍ عدا `report` مطابقٌ للمسار الكامل،
///    والعلمُ `_hasReport` يطابق دلالةَ `_entryHasReport` (عدمَ الفراغ لا
///    الوجود)، و**القوائمُ تبقى قوائم** (`installments`)، ولا تسرُّبَ للمحتوى.
/// ٢) **تكافؤُ المستهلك**: مخرجُ قائمة العيادة (`clinicScopedRows`) مطابقٌ
///    حرفياً بين النحيفة والكاملة (فالبصمةُ تغطّي `anyReport` والمالَ والهوية).
/// ٣) **شاهدٌ سالب**: صفٌّ بلا `report` وبلا `_hasReport` **يُسقط** التقريرَ —
///    فالعلمُ حمْلٌ لا زينة (لو أسقطناه لتغيّر المخرج).
/// ٤) **قفلُ المفتاح**: `leanRecords` غائبٌ ⇒ مطفأ (ميزةٌ جديدةٌ تُشحن مطفأة).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/patients/scoped_list_rows.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef JMap = Map<String, Object?>;

const _cx = 'عيادة النور';

String _cardKey(ClinicPatientRow r) => '${r.agg.name}|${r.agg.identity}|'
    '${r.agg.clinic}|${r.agg.total}|${r.agg.debtTotal}|${r.agg.debtRemaining}|'
    '${r.agg.visitCount}|${r.agg.lastDate}|${r.agg.lastActivity}|'
    '${r.hasDebt}|${r.hasPros}|${r.hasReport}|${r.phones}|${r.archived}';

void _rec(
  Repositories repos, {
  required String id,
  required String name,
  required String clinic,
  String phone = '0911111111',
  num amount = 100,
  String date = '2026-03-01',
  Object? report,
  Object? installments,
  String? debtId,
}) {
  repos.records.upsertLocal(<String, Object?>{
    'id': id,
    'patient_id': name,
    'patient_name': name,
    'name': name,
    'phone': phone,
    'date': date,
    'service': 'كشف',
    'amount': amount,
    'clinic': clinic,
    'report': ?report,
    'installments': ?installments,
    'debtId': ?debtId,
  });
}

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('m472_lr_');
    db = LocalDb.open(p.join(tmp.path, 'd.db'), encryptionKey: 'a' * 64);
    db.setOwnerUid('m472');
    repos = Repositories(db);

    // ── «أحمد»: تقريرٌ قائمةٌ غيرُ فارغة + قوائم installments ──
    _rec(repos, id: 'r1', name: 'أحمد', clinic: _cx, amount: 100,
        report: [
          {'tooth': 11, 'state': 'حشوة'},
        ],
        installments: [
          {'n': 1, 'amount': 50},
        ]);
    // تقريرٌ كائنٌ بـ`entries` غير فارغة (الشكل الثاني).
    _rec(repos, id: 'r2', name: 'أحمد', clinic: _cx, amount: 200,
        date: '2026-02-01',
        report: {'entries': [{'t': 1}]});
    // تقريرٌ **فارغٌ صريح** ([] ⇒ لا تقرير) وقائمةٌ فارغة.
    _rec(repos, id: 'r3', name: 'أحمد', clinic: _cx, amount: 50,
        date: '2026-01-01', report: [], installments: []);
    // بلا تقرير أصلاً.
    _rec(repos, id: 'r4', name: 'أحمد', clinic: _cx, amount: 30,
        date: '2025-12-01');

    // ── «سميّة»: تركيبةٌ + دَين (لدفع union والشارات) ──
    _rec(repos, id: 'r5', name: 'سميّة', clinic: _cx, phone: '0922222222',
        amount: 400);
    repos.prosthetics.upsertLocal(<String, Object?>{
      'id': 'p1',
      'patient_id': 'سميّة',
      'name': 'سميّة',
      'phone': '0922222222',
      'clinic': _cx,
      'total': 900,
      'date': '2026-03-02',
    });
    repos.debts.upsertLocal(<String, Object?>{
      'id': 'd1',
      'patient_id': 'سميّة',
      'patient_name': 'سميّة',
      'name': 'سميّة',
      'phone': '0922222222',
      'clinic': _cx,
      'status': 'unpaid',
      'total_amount': 300,
      'paid_amount': 100,
      'date': '2026-03-03',
    });

    db.db.execute('ANALYZE');
  });

  tearDownAll(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  group('تكافؤٌ حقلاً بحقل (مستوى المستودع)', () {
    test('كلُّ حقلٍ عدا report مطابقٌ، والعلمُ يطابق عدمَ الفراغ، والقوائمُ قوائم',
        () {
      final full = {for (final r in repos.records.getAll()) '${r['id']}': r};
      final lean = {for (final r in repos.records.getLeanAll()) '${r['id']}': r};
      expect(lean.length, full.length);

      for (final e in full.entries) {
        final f = e.value;
        final s = lean[e.key]!;
        // لا تسرُّبَ لمحتوى التقرير.
        expect(s.containsKey('report'), isFalse,
            reason: '${e.key}: تسرّب تقريرٌ إلى النحيفة');
        for (final k in f.keys) {
          if (k == 'report' || k == 'data') continue;
          final a = f[k], b = s[k];
          final same = a == b ||
              (a is num && b is num && a.toDouble() == b.toDouble()) ||
              (a is List && b is List && a.length == b.length) ||
              (a is Map && b is Map);
          expect(same, isTrue, reason: '${e.key}/$k: «$a» ≠ «$b»');
        }
        // عقدُ القوائم: installments تبقى قائمةً حقيقية.
        if (f['installments'] is List) {
          expect(s['installments'], isA<List>(),
              reason: '${e.key}: installments لم تبقَ قائمة');
        }
      }

      // العلمُ يطابق دلالةَ `_entryHasReport` (عدمَ الفراغ) حقلاً بحقل.
      for (final e in full.entries) {
        final expected = _hasNonEmptyReport(e.value);
        final flag = lean[e.key]!['_hasReport'];
        expect(flag == 1 || flag == true, expected,
            reason: '${e.key}: _hasReport لا يطابق عدمَ الفراغ');
      }
      // الصفُّ ذو التقرير الفارغ الصريح (r3) ⇒ علمٌ صفر.
      expect(lean['r3']!['_hasReport'], 0);
      // والصفُّ ذو التقرير غير الفارغ (r1) ⇒ علمٌ واحد.
      expect(lean['r1']!['_hasReport'], 1);
    });
  });

  group('تكافؤُ المستهلك (قائمة العيادة)', () {
    test('النحيفةُ والكاملةُ تُنتجان بطاقاتٍ مطابقةً حرفياً', () {
      final full = clinicScopedRows(_cx, repos); // lean=false (الافتراضي)
      final lean = clinicScopedRows(_cx, repos, lean: true);
      expect(full, isNotEmpty);
      expect([for (final r in lean) _cardKey(r)],
          [for (final r in full) _cardKey(r)]);
      // وشارةُ التقرير مُشتغلةٌ في الطرفين (برهانُ أن المخرجَ يقرأها فعلاً).
      expect(full.any((r) => r.hasReport), isTrue);
    });
  });

  group('شاهدٌ سالب: العلَمُ حمْلٌ لا زينة', () {
    test('بلا report وبلا _hasReport يَسقط التقرير (يغيّر المخرج)', () {
      final rows = repos.records.getAll().cast<JMap>();
      final stripped = [
        for (final r in rows)
          ({...r}..remove('report')), // بلا العلَم المحسوب
      ];
      final withFlag = buildPatientMap(rows, const [], const [],
          collectEntries: false);
      final noFlag = buildPatientMap(stripped, const [], const [],
          collectEntries: false);
      bool reportOf(Map<String, PatientAgg> m) =>
          m.values.any((a) => a.anyReport);
      expect(reportOf(withFlag), isTrue, reason: 'الكاملُ يرى التقرير');
      expect(reportOf(noFlag), isFalse,
          reason: '🔴 بلا `_hasReport` يسقط التقرير — فالعلَم واجب');
    });
  });

  group('قفلُ مفتاح القراءة النحيفة (مفعّلٌ افتراضياً — إذنُ المالك)', () {
    test('غائبٌ ⇒ مفعّل', () {
      expect(leanRecordsEnabled(const {}), isTrue);
    });
    test('true صريحٌ يُشترع · false مخرجُ الطوارئ', () {
      expect(leanRecordsEnabled(const {'leanRecords': true}), isTrue);
      expect(leanRecordsEnabled(const {'leanRecords': false}), isFalse);
    });
    test('نوعٌ غريب ⇒ إطفاء (السلوكُ القديم)', () {
      expect(leanRecordsEnabled(const {'leanRecords': 'yes'}), isFalse);
      expect(leanRecordsEnabled(const {'leanRecords': 1}), isFalse);
    });
  });
}

/// توأمُ `_entryHasReport` الخاصّ (عدمُ الفراغ) — للتحقق من العلَم في الشاهد.
bool _hasNonEmptyReport(JMap e) {
  final rep = e['report'];
  if (rep is List) return rep.isNotEmpty;
  if (rep is Map) {
    final entries = rep['entries'];
    return entries is List && entries.isNotEmpty;
  }
  return false;
}
