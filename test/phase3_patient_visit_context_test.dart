import 'package:flutter_test/flutter_test.dart';
import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart';
import 'support/phase3_patient_fixture.dart';

void main() {
  late Phase3PatientFixture fixture;
  late PatientReadRepository reads;

  setUp(() {
    fixture = Phase3PatientFixture();
    reads = fixture.repos.patientReads;
    fixture.repos.patients.upsert({
      'id': 'synthetic-target',
      'name': Phase3PatientFixture.name,
    });
  });

  tearDown(() => fixture.dispose());

  test(
    'linked debt uses first matching scoped debt; payment debt gets rank',
    () {
      fixture.insert('records', 'case', {
        'id': 'case',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'date': '2026-12-01',
      });
      fixture.insert('records', 'pay-1', {
        'id': 'pay-1',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'date': '2026-12-02',
        'isDebtPayment': true,
        'debtId': 'debt-first',
      });
      fixture.insert('records', 'pay-2', {
        'id': 'pay-2',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'date': '2026-12-03',
        'isDebtPayment': true,
        'debtId': 'debt-first',
      });
      fixture.insert('debts', 'debt-first', {
        'id': 'debt-first',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'recordId': 'case',
        'installments': [
          {'id': 'inst-1', 'recordId': 'pay-1', 'date': '2026-12-02'},
          {'id': 'inst-2', 'recordId': 'pay-2', 'date': '2026-12-03'},
        ],
      });
      fixture.insert('debts', 'debt-second', {
        'id': 'debt-second',
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'recordId': 'case',
      });

      final scope = fixture.scope();
      final page = reads.readVisitPage(scope);
      final contexts = reads.readVisitContexts(scope, [
        for (final row in page.items)
          PatientVisitKey(kind: row['_kind']! as String, id: '${row['id']}'),
      ]);

      expect(
        contexts[const PatientVisitKey(kind: 'r', id: 'case')]
            ?.linkedDebt?['id'],
        'debt-first',
      );
      expect(
        contexts[const PatientVisitKey(kind: 'r', id: 'pay-2')]
            ?.paymentDebt?['id'],
        'debt-first',
      );
      expect(
        contexts[const PatientVisitKey(kind: 'r', id: 'pay-2')]
            ?.installmentLabel,
        'دفعة 2',
      );
      expect(
        contexts[const PatientVisitKey(kind: 'r', id: 'pay-1')]
            ?.installmentLabel,
        'دفعة 1',
      );
    },
  );

  test('installment rank uses records beyond the visible visit page', () {
    final installments = <Map<String, Object?>>[];
    for (var i = 0; i < 21; i++) {
      final id = 'pay-$i';
      fixture.insert('records', id, {
        'id': id,
        'name': Phase3PatientFixture.name,
        'clinic': Phase3PatientFixture.clinic,
        'date': '2026-12-${(i + 1).toString().padLeft(2, '0')}',
        'isDebtPayment': true,
        'debtId': 'large-debt',
      });
      installments.add({
        'id': 'inst-$i',
        'recordId': id,
        'date': '2026-12-${(i + 1).toString().padLeft(2, '0')}',
      });
    }
    fixture.insert('debts', 'large-debt', {
      'id': 'large-debt',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'installments': installments,
    });

    final scope = fixture.scope();
    final page = reads.readVisitPage(scope);
    expect(page.items, hasLength(20));
    final newest = page.items.first;
    final key = PatientVisitKey(kind: 'r', id: '${newest['id']}');
    final context = reads.readVisitContexts(scope, [key])[key]!;

    expect(newest['id'], 'pay-20');
    expect(context.installmentLabel, 'دفعة 21');
  });

  test('unscoped parents are not returned as context', () {
    fixture.insert('records', 'orphan-pay', {
      'id': 'orphan-pay',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'date': '2026-12-01',
      'isDebtPayment': true,
      'debtId': 'foreign-debt',
    });
    fixture.insert('debts', 'foreign-debt', {
      'id': 'foreign-debt',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.parentClinic,
      'patient_id': 'someone-else',
    });
    final scope = fixture.scope();
    final key = const PatientVisitKey(kind: 'r', id: 'orphan-pay');

    final contexts = reads.readVisitContexts(scope, [key]);

    expect(contexts, contains(key));
    expect(contexts[key]!.paymentDebt, isNull);
    expect(contexts[key]!.installmentLabel, 'دفعة 1');
  });

  test('missing or invisible visit keys have no context entry', () {
    fixture.insert('records', 'visible', {
      'id': 'visible',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'date': '2026-12-01',
    });
    fixture.insert('records', 'hidden', {
      'id': 'hidden',
      'name': Phase3PatientFixture.name,
      'clinic': Phase3PatientFixture.clinic,
      'date': '2026-12-02',
      'isAnalysis': true,
    });
    final scope = fixture.scope();

    final contexts = reads.readVisitContexts(scope, const [
      PatientVisitKey(kind: 'r', id: 'visible'),
      PatientVisitKey(kind: 'r', id: 'hidden'),
      PatientVisitKey(kind: 'p', id: 'missing'),
    ]);

    expect(contexts.keys, {const PatientVisitKey(kind: 'r', id: 'visible')});
  });

  test('context requests are bounded to one 20-visit page', () {
    final keys = [
      for (var i = 0; i < 21; i++) PatientVisitKey(kind: 'r', id: 'visit-$i'),
    ];

    expect(
      () => reads.readVisitContexts(fixture.scope(), keys),
      throwsArgumentError,
    );
  });
}
