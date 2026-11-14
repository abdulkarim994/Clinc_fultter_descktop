/// م473-بحث — **تكافؤُ مسارات البحث الجديدة مع القديمة حرفياً**.
///
/// ## لماذا شرطٌ لا زينة
/// العلاجُ (تطبيعٌ محسوبٌ سلفاً + حدُّ طولٍ قبل DP + كونٌ مذكَّر + مهلةٌ)
/// يمسّ **نتائجَ البحث** — أخطرُ ما يُمسّ بعد المال: نتيجةٌ تضيع تعني مريضاً
/// لا يُفتح ملفُّه. فلا يُقبل إلا ببرهانِ تطابقٍ على بياناتٍ عدائية
/// (تشكيل · همزات · مربوطة · مقصورة · فراغات · أرقام · فارغ · استعلامٌ
/// أطولُ من الاسم · حرفٌ وحرفان).
///
/// ## ما يُحرَس
/// 1. `fuzzyMatchN(normAr(q), normAr(n)) == fuzzyMatch(q, n)` دائماً —
///    خاصيّةٌ على كلِّ زوجٍ عدائيّ (وتشمل حدَّ الطول الجديد: المرجعُ بلا حدٍّ).
/// 2. `fuzzyScoreN == fuzzyScore` على نفس الأزواج.
/// 3. `matchedClinicNamesForQuery` بأسماءٍ مذكَّرة == باستعلام SQL.
/// 4. `landingSearchResults` (المسار N) == مرجعٍ ساذجٍ بالدوال الأصلية.
/// 5. بنيويّ: مهلةُ البوابة + `_appliedQuery` + تمريرُ المذكَّر في المزوّدين.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/utils/ar_normalize.dart'
    show normAr;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_logic.dart'
    show fuzzyMatch, fuzzyMatchN, levenshtein;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart'
    show
        buildPatientMap,
        fuzzyScore,
        fuzzyScoreN,
        kLandingLimit,
        landingSearchResults;
import 'package:dental_clinic_flutter/features/patients/scoped_list_rows.dart'
    show matchedClinicNamesForQuery;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef JMap = Map<String, Object?>;

String liveCode(String path) => File(path).readAsStringSync();

/// المرجعُ الساذجُ بلا أيِّ تحسين (ولا حدِّ طول): الدلالةُ المقصودةُ حرفياً.
bool _refMatch(String q, String n) {
  if (q.isEmpty) return true;
  if (n.isEmpty) return false;
  if (n.contains(q)) return true;
  if (q.length <= 2) return n.startsWith(q);
  final maxDist = q.length ~/ 3 > 2 ? q.length ~/ 3 : 2;
  return levenshtein(q, n) <= maxDist;
}

int _refScore(String q, String n) {
  if (n == q) return 0;
  if (n.startsWith(q)) return 1;
  if (n.contains(q)) return 2;
  return 3 + levenshtein(q, n);
}

const _names = [
  'محمد أحمد',
  'مُحَمَّد أحمَد', // تشكيلٌ كامل
  'أحمد إبراهيم', // همزاتٌ تحتية
  'آمنة الزهراء', // مدٌّ ومربوطة
  'فاطمة الزهراء',
  'عبد الله',
  'عبدالله', // بلا فراغ
  'هدى مصطفى', // مقصورة
  'ه Bharat',
  '  سارة  ', // فراغان حوله
  '',
  'خ',
  'أ', // حرفٌ واحد
  'ليلى 0912345678',
  'Test User 123',
  'س',
];

const _queries = [
  '',
  'م',
  'مح',
  'محمد',
  'مُحمد', // تشكيلٌ في الاستعلام
  'احمد', // همزةٌ مسقَطة
  'آمنة',
  'امنة', // مدٌّ مسقَط
  'فاطمه', // مربوطةٌ هاءً
  'هدي', // مقصورةٌ ياءً
  'زقحثغض', // نادرٌ تماماً
  'محمد أحمد زيادة طويلة جداً عن الاسم',
  '  سارة',
  '0912',
  'test',
  'Bharat',
];

void main() {
  group('م473-بحث/أ — الخاصيّة: N == الأصل == المرجع', () {
    test('fuzzyMatchN مطابِقٌ للأصل والمرجع على كلِّ زوجٍ عدائيّ', () {
      for (final rawQ in _queries) {
        for (final rawN in _names) {
          final want = _refMatch(normAr(rawQ), normAr(rawN));
          expect(fuzzyMatch(rawQ, rawN), want,
              reason: 'الأصلُ خالف المرجعَ: q=$rawQ n=$rawN');
          expect(fuzzyMatchN(normAr(rawQ), normAr(rawN)), want,
              reason: 'N خالف المرجعَ: q=$rawQ n=$rawN');
        }
      }
    });

    test('fuzzyScoreN مطابِقٌ للأصل والمرجع', () {
      for (final rawQ in _queries) {
        for (final rawN in _names) {
          final want = _refScore(normAr(rawQ), normAr(rawN));
          expect(fuzzyScore(rawQ, rawN), want,
              reason: 'الأصلُ خالف المرجعَ: q=$rawQ n=$rawN');
          expect(fuzzyScoreN(normAr(rawQ), normAr(rawN)), want,
              reason: 'N خالف المرجعَ: q=$rawQ n=$rawN');
        }
      }
    });

    test('🔴 وحدُّ الطول لا يسقط مطابَقاً حقيقياً (فحصٌ إضافيٌّ بأطوالٍ متدرّجة)',
        () {
      // أسماءُ بأطوالٍ 1..30 ضد استعلاماتٍ بأطوالٍ 1..12: أيُّ فروقٍ تُفحَص كلُّها.
      for (var nl = 1; nl <= 30; nl++) {
        final n = 'ا' * nl;
        for (var ql = 1; ql <= 12; ql++) {
          final q = 'ا' * ql;
          expect(fuzzyMatch(q, n), _refMatch(normAr(q), normAr(n)),
              reason: 'طولُ الاسم $nl ضد طولِ الاستعلام $ql');
        }
      }
    });
  });

  group('م473-بحث/ب — التكافؤُ على قاعدةٍ حقيقية', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m473_eq_');
      db = LocalDb.open(p.join(tmp.path, 'd.db'));
      repos = Repositories(db);
      var i = 0;
      for (final n in _names) {
        if (n.trim().isEmpty) continue;
        repos.records.upsertLocal(<String, Object?>{
          'id': 'r${i++}',
          'name': n,
          'patient_name': n,
          'clinic': i.isEven ? 'A' : 'B',
          'date': '2026-05-0${(i % 9) + 1}',
          'service': 'كشف',
          'amount': 10,
        });
      }
    });

    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    test('المذكَّر == SQL في مطابقة أسماء العيادة', () {
      for (final clinic in ['A', 'B']) {
        final names = repos.patients.clinicOrderedNames(clinic);
        final norms = [for (final n in names) normAr(n)];
        for (final q in _queries) {
          expect(
            matchedClinicNamesForQuery(clinic, q, repos,
                names: names, normNames: norms),
            matchedClinicNamesForQuery(clinic, q, repos),
            reason: 'عيادة $clinic استعلام $q',
          );
        }
      }
    });

    test('نتائجُ البوابة N == المرجعِ الساذجِ بالأصل', () {
      final map = buildPatientMap(
        repos.records.getAll(),
        repos.prosthetics.getAll(),
        repos.debts.getAll(),
        collectEntries: false,
      );
      for (final rawQ in _queries) {
        final q = rawQ.trim();
        if (q.isEmpty) continue;
        final got = landingSearchResults(rawQ,
            patientMap: map, phoneMode: false);
        // المرجع: نفسُ الخوارزمية بالدوال الأصلية والترتيب نفسُه.
        final cands = [
          for (final agg in map.values)
            if (fuzzyMatch(q, agg.name)) agg,
        ]..sort((a, b) {
            final s = fuzzyScore(q, a.name).compareTo(fuzzyScore(q, b.name));
            if (s != 0) return s;
            final n = a.name.compareTo(b.name);
            return n != 0 ? n : a.clinic.compareTo(b.clinic);
          });
        final want = [for (final a in cands.take(kLandingLimit)) a.name];
        expect([for (final r in got) r.agg.name], want,
            reason: 'استعلام $rawQ');
      }
    });

    test('🔴 الشاهدُ السالب: استعلامٌ نادرٌ يعيد فراغاً في المسارين', () {
      final map = buildPatientMap(
        repos.records.getAll(),
        repos.prosthetics.getAll(),
        repos.debts.getAll(),
        collectEntries: false,
      );
      expect(
        landingSearchResults('زقحثغضطظ', patientMap: map, phoneMode: false),
        isEmpty,
      );
    });
  });

  group('م473-بحث/ج — حرّاسٌ بنيويّون', () {
    const tab = 'lib/features/patients/patients_tab.dart';

    test('مهلةُ البوابة موجودةٌ والحقلُ لا يسقط المزوّدَ فوراً', () {
      final live = liveCode(tab);
      expect(live.contains('Timer? _searchDebounce'), isTrue);
      expect(live.contains('_searchDebounceMs = 280'), isTrue);
      expect(live.contains('onChanged: _onSearchChanged'), isTrue);
      expect(live.contains('_appliedQuery'), isTrue,
          reason: 'بلا حارسِ المطبَّق تُمحى الحروفُ بإعادةِ رسمٍ في نافذة المهلة');
      expect(
          live.contains('onChanged: (v) =>\n'
              '                      ref.read(patientSearchProvider.notifier).state = v,'),
          isFalse,
          reason: 'الإسقاطُ الفوريُّ القديم ما زال موجوداً');
    });

    test('المزوّدان يمرّران الكونَ المذكَّر', () {
      final live = liveCode(tab);
      expect(live.contains('clinicActivityNormNamesProvider'), isTrue);
      expect(live.contains('names: ref.watch(clinicActivityNamesProvider('),
          isTrue);
      expect(live.contains('normNames: ref.watch(clinicActivityNormNamesProvider('),
          isTrue);
    });
  });
}
