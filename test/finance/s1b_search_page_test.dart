/// س0/المرحلة 1-ب — 🔴 **البحثُ بالاسم المُرقَّم يطابق المسارَ الكامل بطاقةً
/// ببطاقةٍ وبالترتيب نفسِه**، ولا يقرأ الجداولَ كلَّها.
///
/// المرجعُ: `getAll` الكاملُ ثم `clinicPatients` ثم `filterClinicPatients`
/// (المسارُ الذي كان البحثُ يمشي عليه). والمرشَّحُ: كلُّ صفحاتِ
/// `clinicsSearchPageRowsProvider` حتى `totalNames` ثم `filterClinicPatients`.
library;

import 'package:dental_clinic_flutter/app/providers.dart' show reposProvider;
import 'package:dental_clinic_flutter/core/utils/ar_normalize.dart' show normAr;
import 'package:dental_clinic_flutter/features/appointments/appointments_logic.dart'
    show fuzzyMatch, levenshtein;
import 'package:dental_clinic_flutter/features/patients/archive_store.dart'
    show PatientArchiveStore;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart'
    show
        clinicsPageKeyOf,
        clinicsSearchPageRowsProvider,
        kClinicPageSize;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';

typedef JMap = Map<String, Object?>;

String _card(ClinicPatientRow r) => [
  r.agg.name,
  r.agg.clinic,
  r.agg.identity,
  r.archived,
  r.hasDebt,
  r.hasPros,
  r.hasReport,
  r.phones,
  (r.agg.total * 100).round(),
  (r.agg.grossTotal * 100).round(),
  (r.agg.debtTotal * 100).round(),
  (r.agg.debtRemaining * 100).round(),
  (r.agg.labTotal * 100).round(),
  (r.agg.labPaid * 100).round(),
  r.agg.visitCount,
  r.agg.lastDate,
].join('|');

void main() {
  group('س0/1-ب — بحثُ الأسماء المُرقَّم ≡ المسارُ الكامل', () {
    late MoneyFixture fx;
    setUpAll(() => fx = buildMoneyFixture(total: 20000));
    tearDownAll(() => fx.dispose());

    List<ClinicPatientRow> fullRows(List<String> clinics) {
      final r = fx.repos.records.getAll();
      final q = fx.repos.prosthetics.getAll();
      final d = fx.repos.debts.getAll();
      final map = buildPatientMap(r, q, d, collectEntries: false);
      final arch = PatientArchiveStore(fx.repos.settings).archivedKeys();
      return [
        for (final c in clinics)
          ...clinicPatients(
            c,
            patientMap: map,
            records: r.cast<JMap>(),
            prosthetics: q.cast<JMap>(),
            debts: d.cast<JMap>(),
            archivedKeys: arch,
          ),
      ];
    }

    List<ClinicPatientRow> pagedRows(
      ProviderContainer c,
      List<String> clinics,
      String query,
    ) {
      final joined = clinicsPageKeyOf(clinics);
      final out = <ClinicPatientRow>[];
      var offset = 0;
      while (true) {
        final p = c.read(clinicsSearchPageRowsProvider((
          clinicsJoined: joined,
          query: query,
          offset: offset,
          limit: kClinicPageSize,
        )));
        out.addAll(p.rows);
        offset += kClinicPageSize;
        if (offset >= p.totalNames) break;
      }
      return out;
    }

    test('كلُّ استعلامٍ: نفسُ البطاقات بنفسِ الترتيب (عيادةٌ وكلُّ العيادات)',
        () {
      final c = ProviderContainer(
        overrides: [reposProvider.overrideWithValue(fx.repos)],
      );
      addTearDown(c.dispose);

      final names = <String>{
        for (final r in fx.repos.records.getAll()) '${r['name'] ?? ''}'.trim(),
      }.where((n) => n.length >= 4).toList()..sort();
      expect(names.length, greaterThan(50));
      final queries = <String>{
        names.first,
        names[names.length ~/ 2],
        names.last,
        // أجزاءُ أسماء (بادئة/وسط)، خطأٌ إملائيٌّ، حرفٌ واحدٌ، حرفان، بلا نتيجة
        for (final n in [names[3], names[names.length ~/ 3], names[names.length - 7]]) ...[
          n.substring(0, 3),
          n.substring(1, n.length - 1),
          '${n.substring(0, 2)}x${n.substring(2)}',
        ],
        'ا',
        'من',
        'zzzzqq',
      }.toList();

      final scopes = <List<String>>[
        for (final cl in fx.clinics) [cl],
        fx.clinics,
      ];
      var compared = 0;
      var nonEmpty = 0;
      var multiPage = 0;
      for (final scope in scopes) {
        final full = fullRows(scope);
        for (final q in queries) {
          for (final sort in const ['activity', 'name', 'amount']) {
            final ref = filterClinicPatients(
              full,
              query: q,
              phoneMode: false,
              sortBy: sort,
            );
            final got = filterClinicPatients(
              pagedRows(c, scope, q.trim()),
              query: q,
              phoneMode: false,
              sortBy: sort,
            );
            expect(
              got.map(_card).toList(),
              ref.map(_card).toList(),
              reason: '🔴 بحث «$q» في $scope ($sort) يفترق عن المسار الكامل',
            );
            compared++;
            if (ref.isNotEmpty) nonEmpty++;
            if (ref.length > kClinicPageSize) multiPage++;
          }
        }
      }
      expect(compared, greaterThan(100));
      // الحارسُ يحرس شيئاً: نتائجُ حقيقيةٌ وبعضُها أكبرُ من صفحةٍ واحدة.
      expect(nonEmpty, greaterThan(compared ~/ 2));
      expect(multiPage, greaterThan(0));
    });

    test('الصفحةُ الأولى لا تجلب إلا أسماءَها (لا قراءةَ كاملة)', () {
      final c = ProviderContainer(
        overrides: [reposProvider.overrideWithValue(fx.repos)],
      );
      addTearDown(c.dispose);
      final cl = fx.clinics.first;
      final p = c.read(clinicsSearchPageRowsProvider((
        clinicsJoined: clinicsPageKeyOf([cl]),
        query: 'ا',
        offset: 0,
        limit: kClinicPageSize,
      )));
      final distinct = {for (final r in p.rows) r.agg.name};
      expect(distinct.length, lessThanOrEqualTo(kClinicPageSize));
      expect(p.totalNames, greaterThan(kClinicPageSize));
    });
  });

  test('fuzzyMatch المُسرَّع ≡ التعريفُ الأصليّ (بلا حدِّ الطول) على عيّنةٍ كبيرة',
      () {
    bool orig(String q0, String n0) {
      if (q0.isEmpty) return true;
      if (n0.isEmpty) return false;
      final q = normAr(q0), n = normAr(n0);
      if (n.contains(q)) return true;
      if (q.length <= 2) return n.startsWith(q);
      final maxDist = [2, q.length ~/ 3].reduce((x, y) => x > y ? x : y);
      return levenshtein(q, n) <= maxDist;
    }

    const abc = 'ابتثجحخدذرزسشصضطظعغفقكلمنهويأإآةىؤئ ';
    var seed = 12345;
    int next(int m) {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      return seed % m;
    }

    String word(int len) =>
        String.fromCharCodes([for (var i = 0; i < len; i++) abc.codeUnitAt(next(abc.length))]);
    var trues = 0;
    for (var i = 0; i < 6000; i++) {
      final n = word(3 + next(14));
      final q = next(3) == 0
          ? n.substring(0, 1 + next(n.length))
          : word(1 + next(8));
      expect(fuzzyMatch(q, n), orig(q, n), reason: '«$q» ضد «$n»');
      if (orig(q, n)) trues++;
    }
    expect(trues, greaterThan(200));
  });
}
