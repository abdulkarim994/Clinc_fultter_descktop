import 'dart:async';
import 'package:dental_clinic_flutter/features/patients/treatment_plan_store.dart';
import 'package:dental_clinic_flutter/features/xrays/storage_meter.dart';
import 'package:dental_clinic_flutter/core/utils/exclusive_action.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dental_clinic_flutter/data/audit/recycle_bin.dart';
import 'package:dental_clinic_flutter/data/audit/audit_trail.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/records/visit_draft.dart';
import 'package:dental_clinic_flutter/features/records/visit_edit.dart';
import 'package:dental_clinic_flutter/features/records/record_saver.dart';
import 'package:dental_clinic_flutter/features/patients/profile_actions.dart';
import 'package:dental_clinic_flutter/features/finance/debt_actions.dart';

void main() {
  late LocalDb db;
  late Repositories r;
  const form = SaveRecordInput(
    name: 'Synthetic',
    amount: 13.65,
    clinic: 'A',
    date: '2026-10-01',
    service: 'فحص',
    payment: 'كاش',
  );
  setUp(() {
    db = LocalDb.open(':memory:')..setOwnerUid('owner');
    r = Repositories(db);
  });
  tearDown(() => db.close());
  test(
    'full file restores debt, appointment and treatment stages without overwriting a reused code',
    () {
      const id = 'p-archive';
      r.patients.upsertLocal({
        'id': id,
        'name': 'Synthetic',
        'patient_id': id,
        'file_code': '122AB',
      });
      const base = {
        'name': 'Synthetic',
        'patient_id': id,
        'clinic': 'A',
        'date': '2026-09-02',
      };
      r.records.upsertLocal({
        ...base,
        'id': 'visit',
        'amount': 15,
        'isDebt': true,
      });
      r.debts.upsertLocal({
        ...base,
        'id': 'debt',
        'totalAmount': 15,
        'remaining': 15,
        'recordId': 'visit',
      });
      r.appointments.upsertLocal({...base, 'id': 'appointment'});
      final plans = TreatmentPlanStore(r.settings);
      final stage = plans.add('Synthetic', 'A', 'stage');
      deletePatientData(
        r,
        {},
        name: 'Synthetic',
        clinic: 'A',
        patientId: id,
        db: db,
        meter: StorageMeter(db),
      );
      final group = RecycledGroup.page(db).single;
      expect(group.table, 'patients');
      expect(group.size, 4);
      expect(plans.read('Synthetic', 'A'), isEmpty);
      r.patients.upsertLocal({
        'id': 'other',
        'name': 'New',
        'file_code': '122AB',
      });
      expect(() => group.restore(r), throwsStateError);
      expect(r.records.getAll(), isEmpty);
      expect(group.preview(r), isNull);
      r.patients.delete('other');
      expect(group.incomeDays(r), {'2026-09-02'});
      group.restore(r);
      expect(r.patients.getById(id)?['file_code'], '122AB');
      expect(r.records.getAll().single['patient_id'], id);
      expect(r.debts.getAll().single['remaining'], 15);
      expect(r.appointments.getAll().single['patient_id'], id);
      expect(plans.read('Synthetic', 'A').single.id, stage.id);
      expect(RecycledGroup.page(db), isEmpty);
    },
  );

  test('a payment arriving before its debt blocks replacement', () {
    final saved = saveNewRecord(
      r,
      {},
      const SaveRecordInput(
        name: 'Synthetic',
        amount: 50,
        clinic: 'A',
        date: '2026-11-10',
        service: 'حشو',
        isDebt: true,
        firstPay: 0,
        payment: 'كاش',
      ),
    );
    final edit = VisitEdit(
      'r',
      r.records.getById(saved.entryId)!,
      r.debts.getById(saved.debtId!)!,
    );
    expect(edit.check(r), isEmpty);
    r.records.upsertLocal({
      'id': 'payment',
      'debtId': edit.debtId,
      'isDebtPayment': 1,
      'clinic': 'A',
      'date': '2026-11-11',
      'amount': 10,
      'payment': 'كاش',
    });
    expect(() => edit.check(r), throwsArgumentError);
    expect(r.records.getById('payment')?['amount'], 10);
    expect(r.records.getById(edit.id), isNotNull);
  });

  test(
    'an edit draft rejects a stale debt and survives transaction rollback',
    () {
      final saved = saveNewRecord(
        r,
        {},
        const SaveRecordInput(
          name: 'Synthetic',
          amount: 50,
          clinic: 'A',
          date: '2026-11-10',
          service: 'حشو',
          isDebt: true,
          firstPay: 10,
          payment: 'كاش',
        ),
      );
      final visit = r.records.getById(saved.entryId)!;
      final debt = r.debts.getById(saved.debtId!)!;
      final edit = VisitEdit('r', visit, debt);
      final draft = VisitDraft.edit(db, 'login', 'staff', 'r', edit.id);
      draft.write({'original': edit.version, 'notes': 'private'});
      expect(
        VisitDraft.edit(db, 'login', 'staff', 'p', edit.id).load(),
        isNull,
      );
      expect(
        VisitDraft.edit(db, 'login', 'other', 'r', edit.id).load(),
        isNull,
      );
      expect(VisitDraft(db, 'login', 'staff').load(), isNull);
      expect(edit.check(r), isEmpty);
      expect(
        () => db.transaction(() {
          draft.consume();
          throw StateError('abort');
        }),
        throwsStateError,
      );
      expect(draft.load()?['original'], edit.version);
      payDebtInstallment(
        r,
        {},
        debt,
        amount: 10,
        date: '2026-11-15',
        payment: 'كاش',
      );
      expect(() => edit.check(r), throwsArgumentError);
      expect(r.debts.getById(edit.debtId)?['paidAmount'], 20);
      expect(draft.load()?['notes'], 'private');
    },
  );

  test(
    'draft is private to the active login and staff, committed with visit',
    () {
      final draft = VisitDraft(db, 'login', 'staff');
      draft.write({'notes': 'private'});
      expect(VisitDraft(db, 'other', 'staff').load(), isNull);
      expect(VisitDraft(db, 'login', 'other').load(), isNull);
      db.setOwnerUid('other');
      expect(draft.load(), isNull);
      db.setOwnerUid('owner');
      expect(
        () => saveNewRecord(
          r,
          {},
          form,
          onCommit: () {
            draft.clearIfUnchanged();
            throw StateError('abort');
          },
        ),
        throwsStateError,
      );
      expect(r.records.getAll(), isEmpty);
      expect(draft.load()?['notes'], 'private');
      saveNewRecord(r, {}, form, onCommit: draft.clearIfUnchanged);
      expect(draft.load(), isNull);
      expect(r.records.getAll(), hasLength(1));
    },
  );
  test(
    'a resumed draft commits once and cannot replace another patient draft',
    () {
      VisitDraft patient(String id) =>
          VisitDraft(db, 'login', 'staff', sourcePatient: id);
      final first = patient('a')..write({'amount': '13.65'});
      final second = patient('a')..load();
      patient('b').write({'amount': '1.25'});
      expect(VisitDraft(db, 'login', 'staff').load(), isNull);
      saveNewRecord(r, {}, form, onCommit: first.consume);
      expect(
        () => saveNewRecord(r, {}, form, onCommit: second.consume),
        throwsArgumentError,
      );
      expect(r.records.getAll(), hasLength(1));
      expect(patient('a').load(), isNull);
      expect(patient('b').load()?['amount'], '1.25');
    },
  );

  test(
    'same action stays locked across awaits and is released after errors',
    () async {
      final wait = Completer<void>();
      var calls = 0;
      Future<void> action() async {
        calls++;
        await wait.future;
      }

      final first = runExclusive(r, 'visit', action);
      await runExclusive(r, 'visit', action);
      expect(calls, 1);
      wait.complete();
      await first;
      await expectLater(
        runExclusive(r, 'visit', () async => throw StateError('disk')),
        throwsStateError,
      );
      await runExclusive(r, 'visit', action);
      expect(calls, 2);
    },
  );

  test(
    'audit write failure rolls back mutations and retries read events once',
    () {
      db.execute(
        "create trigger reject_event before insert on audit_events begin select raise(abort,'full'); end",
      );
      recordAudit(db, action: 'view.patient');
      expect(retryAudit(db), 1);
      expect(
        () => db.transaction(
          () => r.appointments.upsertLocal({
            'id': 'a',
            'date': '2026-12-01',
            'name': 'A',
          }),
        ),
        throwsA(anything),
      );
      expect(r.appointments.getById('a'), isNull);
      db.execute('drop trigger reject_event');
      expect(retryAudit(db), 0);
      expect(retryAudit(db), 0);
      expect(
        readAudit(db).where((e) => e['action'] == 'view.patient'),
        hasLength(1),
      );
      expect(
        readAudit(db).where((e) => e['action'] == 'appointment.add'),
        isEmpty,
      );
    },
  );

  test(
    'audit filters before pagination, respects account switches and omits synced writes',
    () {
      addTearDown(() => currentAuditStaff = '');
      currentAuditStaff = 'manager';
      r.appointments.upsertLocal({
        'id': 'a',
        'name': 'Hidden',
        'date': '2026-12-01',
      });
      r.appointments.upsertLocal({
        'id': 'a',
        'name': 'Hidden',
        'date': '2026-12-02',
      });
      recycleSingle(r.appointments, 'a');
      r.appointments.upsert({'id': 'b', 'name': 'Cloud', 'date': '2026-12-03'});
      currentAuditStaff = '';
      db.transaction(() {
        for (var i = 0; i < 605; i++) {
          recordAudit(db, action: 'view.patient');
        }
      });
      final page = auditPage(
        db,
        since: 0,
        prefixes: ['appointment.'],
        staff: 'manager',
      );
      expect(page.map((r) => r['action']), [
        'appointment.delete',
        'appointment.edit',
        'appointment.add',
      ]);
      expect(page.toString(), isNot(contains('Hidden')));
      expect(
        auditPage(db, since: 0, prefixes: [], staff: '', limit: 3, offset: 605),
        page,
      );
      db.setOwnerUid('other');
      expect(readAudit(db), isEmpty);
      expect(unpushedAudit(db), isEmpty);
      expect(unpushedAuditCount(db), 0);
      expect(auditPage(db, since: 0, prefixes: [], staff: ''), isEmpty);
    },
  );

  test('stale window cannot clear a more recent draft', () {
    final first = VisitDraft(db, 'login', 'a')..write({'amount': '0.10'});
    final second = VisitDraft(db, 'login', 'a')..load();
    second.write({'amount': '0.11'});
    first.clearIfUnchanged();
    expect(() => first.write({'amount': '0.12'}), throwsStateError);
    expect(second.load()?['amount'], '0.11');
  });
  test('new visit is recoverable once with original ID and pending upload', () {
    final id = saveNewRecord(r, {}, form).entryId;
    deleteEntryCascade(r, {}, id: id, source: 'r');
    final group = RecycledGroup.page(db).single;
    expect(group.preview(r), isNotNull);
    db.setOwnerUid('another');
    expect(RecycledGroup.page(db), isEmpty);
    expect(() => group.restore(r), throwsStateError);
    db.setOwnerUid('owner');
    group.restore(r);
    expect(r.records.getById(id)?['amount'], 13.65);
    expect(r.records.getById(id)?['_dirty'], 1);
    expect(() => group.restore(r), throwsStateError);
    expect(
      db.query("select * from audit_events where action='trash.restore'"),
      hasLength(1),
    );
    deleteEntryCascade(r, {}, id: id, source: 'r', replacing: true);
    expect(RecycledGroup.page(db), isEmpty);
  });
  test('debt, original record and payment roll back together on failure', () {
    final result = saveNewRecord(
      r,
      {},
      const SaveRecordInput(
        name: 'Test',
        amount: 5.25,
        firstPay: 1.25,
        isDebt: true,
        clinic: 'A',
        date: '2026-10-02',
        service: 'علاج',
        payment: 'كاش',
      ),
    );
    final id = r.debts.getAll().single['id'] as String;
    deleteDebtCascade(r, id);
    final group = RecycledGroup.page(db).single;
    expect(group.size, 3);
    db.execute(
      "create trigger deny_restore before insert on debts begin select raise(abort,'blocked'); end;",
    );
    expect(() => group.restore(r), throwsA(anything));
    expect(r.records.getAll(), isEmpty);
    db.execute('drop trigger deny_restore');
    group.restore(r);
    expect(r.debts.getById(id), isNotNull);
    expect(r.records.getById(result.entryId), isNotNull);
    expect(r.records.getAll(), hasLength(2));
  });
  test(
    'deleted appointment or expense with a changed version is never overwritten',
    () {
      for (final repo in [r.appointments, r.expenses]) {
        repo.upsertLocal({
          'id': 'old',
          'name': 'Test',
          'date': '2026-10-02',
          'amount': 10,
        });
        recycleSingle(repo, 'old');
        final group = RecycledGroup.page(
          db,
        ).firstWhere((x) => x.table == repo.tableName);
        expect(group.preview(r), isNotNull);
        db.execute("update ${repo.tableName} set _hlc='new' where id='old'");
        expect(() => group.restore(r), throwsStateError);
        expect(repo.getById('old'), isNull);
      }
    },
  );
}
