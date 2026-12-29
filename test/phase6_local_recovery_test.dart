import 'package:flutter_test/flutter_test.dart';
import 'package:dental_clinic_flutter/data/audit/recycle_bin.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/records/visit_draft.dart';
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
