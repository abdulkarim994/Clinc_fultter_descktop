/// ============================================================================
///  اختبارات السلامة المالية وسجل التدقيق وحارس منتصف الشهر (speed-scale)
/// ============================================================================
///
/// يغطي:
///  • PROV-01: سباق رفع اللقطات السحابية (`uploadMoneySnapshots`) عند تحوّل القاعدة
///  • PROV-02: تعدد الأجهزة في أقساط التركيبات (`docAmount` + `mergeIntentRow` + `recomputeDebts` + `editDebt`)
///  • PROV-03: الإلغاء والتتبع (`deleteEntryCascade` بالذرية + شاهد القسط `_deleted: 1` + `audit_events` + `updateRecAmount`)
///  • PROV-04 & PROV-05: دقة العملات 3 خانات، `formatEditableAmount`، الأرقام العربية `'١٥٠٠'`،
///    `doctorPct: 0` الصريح، استبعاد `isAnalysis` من `usesFallback`، وتكافؤ `SUM(raw) == SUM(snapshots)`
library;

import 'package:dental_clinic_flutter/core/money.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart';
import 'package:dental_clinic_flutter/data/audit/audit_trail.dart';
import 'package:dental_clinic_flutter/data/rates/rate_snapshot.dart';
import 'package:dental_clinic_flutter/data/repositories/intent_row_merge.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart' show getMetaValue;
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/merge/recompute.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/archive/month_stats.dart'
    show monthData;
import 'package:dental_clinic_flutter/features/finance/analyses_filter.dart'
    show currentMonthTotal, monthAnalysesTotals;
import 'package:dental_clinic_flutter/features/finance/debt_actions.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshot_sync.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart'
    show getMonthlyReport;
import 'package:dental_clinic_flutter/features/finance/profits_section.dart'
    show buildHybridYearView;
import 'package:dental_clinic_flutter/features/finance/treasury_logic.dart'
    hide activeInstallments;
import 'package:dental_clinic_flutter/features/patients/profile_actions.dart';
import 'package:dental_clinic_flutter/features/records/home_logic.dart'
    hide JMap, pdDocAmt, prosDocEarnings;
import 'package:dental_clinic_flutter/features/records/record_saver.dart'
    hide JMap;
import 'package:dental_clinic_flutter/features/staff/activity_log_screen.dart'
    show auditActionLabel;
import 'package:flutter_test/flutter_test.dart';

import '../m164_sync_device.dart' show SyncDevice;
import '../m164_sync_device.dart' as m164 show FakeServerBundle;
import 'money_snapshot_support.dart';

class _RaceFakeServer extends FakeSyncServer {
  void Function(String month)? onDuringUpsert;
  int upsertAttempts = 0;

  @override
  Future<bool?> upsertMoneySnapshots({
    required String expectedFp,
    required String month,
    required List<ServerSnapshotRow> rows,
  }) async {
    upsertAttempts++;
    onDuringUpsert?.call(month);
    return super.upsertMoneySnapshots(
      expectedFp: expectedFp,
      month: month,
      rows: rows,
    );
  }
}

class _HookedSnapshotService extends MoneySnapshotService {
  _HookedSnapshotService(
    super.repos, {
    super.now,
    this.onAfterBuild,
  });

  void Function(String month)? onAfterBuild;

  @override
  MonthMoney buildMonth(String month, num doctorPct) {
    final res = super.buildMonth(month, doctorPct);
    onAfterBuild?.call(month);
    return res;
  }
}

void main() {
  group('PROV-01 — Cloud Snapshot Upload Mutation Race', () {
    setUp(() {
      syncFlags.resetForTest();
      syncFlags.fastFirstSync = false;
    });
    tearDown(syncFlags.resetForTest);

    test('aborts upload cleanly when DB mutates after build before upsert',
        () async {
      final server = _RaceFakeServer();
      final dev = SyncDevice('Race1', server);
      addTearDown(dev.dispose);

      dev.repos.records.upsertLocal({
        'id': 'r1',
        'date': '2024-01-10',
        'name': 'سالم',
        'clinic': 'ع1',
        'payment': 'كاش',
        'amount': 200,
        'service': 'حشو',
      });
      // تصريف للدفع والمزامنة حتى يثبت المؤشر ونظافة الصفوف.
      for (var i = 0; i < 10; i++) {
        await dev.sync();
        if (dev.engine.getEngineStatus().pending == 0) break;
      }

      var built = false;
      final svc = _HookedSnapshotService(
        dev.repos,
        now: () => DateTime(2031, 1, 15),
        onAfterBuild: (m) {
          built = true;
          // تحوّل محلي متزامن فور البناء وقبل الرفع السحابي.
          dev.repos.records.upsertLocal({
            'id': 'r_race',
            'date': '2024-01-15',
            'name': 'طارق',
            'clinic': 'ع1',
            'payment': 'كاش',
            'amount': 999,
            'service': 'حشو',
          });
        },
      );
      final seqBefore = svc.mutationSeq;
      final res = await uploadMoneySnapshots(dev.ctx, svc, ['2024-01'], 50);

      expect(built, isTrue);
      expect(svc.mutationSeq, greaterThan(seqBefore));
      expect(svc.readValid('2024-01', 50), isNull);
      expect(res.uploaded, isEmpty);
      expect(res.skipped, greaterThanOrEqualTo(1));
      expect(server.upsertAttempts, 0,
          reason: 'يجب أن يُجهَض الرفع قبل إرسال اللقطة المسمومة للخادم');
      expect(getMetaValue(dev.db, kSnapshotUploadedKey), isNull);
    });

    test('does not record uploaded fp when DB mutates while awaiting upsert',
        () async {
      final server = _RaceFakeServer();
      final dev = SyncDevice('Race2', server);
      addTearDown(dev.dispose);

      dev.repos.records.upsertLocal({
        'id': 'r2',
        'date': '2024-02-10',
        'name': 'علي',
        'clinic': 'ع1',
        'payment': 'كاش',
        'amount': 300,
        'service': 'كشف',
      });
      for (var i = 0; i < 10; i++) {
        await dev.sync();
        if (dev.engine.getEngineStatus().pending == 0) break;
      }

      final svc = MoneySnapshotService(
        dev.repos,
        now: () => DateTime(2031, 1, 15),
        shadowSampleRate: 0.0,
        buildOnServe: false,
      );
      svc.buildMonth('2024-02', 50);
      server.onDuringUpsert = (_) {
        dev.repos.records.upsertLocal({
          'id': 'r2_during',
          'date': '2024-02-20',
          'name': 'علي',
          'clinic': 'ع1',
          'payment': 'كاش',
          'amount': 50,
          'service': 'حشو',
        });
      };

      final res = await uploadMoneySnapshots(dev.ctx, svc, ['2024-02'], 50);
      expect(server.upsertAttempts, 1);
      expect(res.uploaded, isEmpty);
      expect(res.skipped, greaterThanOrEqualTo(1));
      expect(getMetaValue(dev.db, kSnapshotUploadedKey), isNull);
    });
  });

  group('PROV-02 — Multi-Device Debt & Intent Row Merge', () {
    test('multi-device prosthetic installments preserve doctorEarned on both',
        () async {
      final b = m164.FakeServerBundle();
      addTearDown(b.dispose);
      syncFlags.fieldMerge = true;

      final cfg = <String, Object?>{
        'centerName': 'مركز',
        'ratesEnabled': true,
        'doctorPct': 50,
        'clinics': ['ع1'],
        'services': ['تركيبة'],
        'payments': ['كاش', 'تحويل'],
      };

      final save = saveNewRecord(
        b.a.repos,
        cfg,
        SaveRecordInput(
          name: 'مريم',
          date: '2026-03-01',
          amount: 1000,
          clinic: 'ع1',
          service: 'تركيبة',
          payment: 'كاش',
          isDebt: true,
          firstPay: 0,
          labValue: 200,
        ),
      );
      await b.converge();

      final debtId = save.debtId!;
      final snapA = Map<String, Object?>.from(b.a.repos.debts.getById(debtId)!);
      final snapB = Map<String, Object?>.from(b.b.repos.debts.getById(debtId)!);

      // جهاز A يسدد 400 (200 للمخبر + 200 للربح => نصيب الطبيب 100)
      payDebtInstallment(
        b.a.repos,
        cfg,
        snapA,
        amount: 400,
        date: '2026-03-02',
        payment: 'كاش',
      );
      // جهاز B يسدد 500 أوفلاين من نسخته (200 للمخبر + 300 للربح => نصيب الطبيب 150)
      payDebtInstallment(
        b.b.repos,
        cfg,
        snapB,
        amount: 500,
        date: '2026-03-03',
        payment: 'تحويل',
      );

      await b.converge();

      final convergedA = b.a.repos.debts.getById(debtId)!;
      final convergedB = b.b.repos.debts.getById(debtId)!;
      for (final d in [convergedA, convergedB]) {
        final insts = (d['installments'] as List).cast<Map>();
        expect(insts.length, 2);
        expect(insts.every((e) => e['docAmount'] != null), isTrue);
        expect(jsNumOr0(d['paidAmount']), 900);
        expect(jsNumOr0(d['remaining']), 100);
        expect(d['status'], 'partial');
        expect(jsNumOr0(d['doctorEarned']), 250,
            reason: 'حصة الطبيب من كلتا الدفعتين محفوظة عبر recomputeDebts');
      }
    });

    test('mergeIntentRow recomputes debts & prosthetics after merging fields',
        () {
      final base = <String, Object?>{
        'id': 'd1',
        'type': 'prosthetic',
        'total': 1000,
        'labValue': 200,
        'paidAmount': 0,
        'remaining': 1000,
        'doctorEarned': 0,
        'status': 'unpaid',
        'installments': <Object?>[],
      };
      final stored = <String, Object?>{
        ...base,
        'paidAmount': 400,
        'remaining': 600,
        'doctorEarned': 100,
        'status': 'partial',
        'installments': [
          {'id': 'i1', 'amount': 400, 'docAmount': 100, 'date': '2026-03-01'},
        ],
      };
      final incoming = <String, Object?>{
        ...base,
        'paidAmount': 500,
        'remaining': 500,
        'doctorEarned': 150,
        'status': 'partial',
        'installments': [
          {'id': 'i2', 'amount': 500, 'docAmount': 150, 'date': '2026-03-02'},
        ],
      };
      final out = mergeIntentRow(
        stored: stored,
        base: base,
        incoming: incoming,
        entity: 'debts',
      );
      expect(jsNumOr0(out['paidAmount']), 900);
      expect(jsNumOr0(out['remaining']), 100);
      expect(jsNumOr0(out['doctorEarned']), 250);
      expect(out['status'], 'partial');

      final prosMerged = mergeIntentRow(
        stored: {
          'id': 'p1',
          'total': 500,
          'labValue': 100,
          'doctorShare': 200,
          'clinicShare': 200,
          '_rateSnapshot': {'doctorPct': 50},
        },
        base: {
          'id': 'p1',
          'total': 500,
          'labValue': 100,
          'doctorShare': 200,
          'clinicShare': 200,
          '_rateSnapshot': {'doctorPct': 50},
        },
        incoming: {
          'id': 'p1',
          'total': 600,
          'labValue': 100,
          'doctorShare': 999, // قادم خاطئ يجب أن تصححه recomputeProsthetics
          'clinicShare': 999,
          '_rateSnapshot': {'doctorPct': 50},
        },
        entity: 'prosthetics',
      );
      expect(jsNumOr0(prosMerged['doctorShare']), 250);
      expect(jsNumOr0(prosMerged['clinicShare']), 250);
    });

    test('recomputeDebts skips both _deleted: 1 and _deleted: true', () {
      final out = recomputeDebts({
        'id': 'd-del',
        'type': 'prosthetic',
        'total': 500,
        'labValue': 100,
        'installments': [
          {'id': 'a', 'amount': 200, 'docAmount': 50, '_deleted': true},
          {'id': 'b', 'amount': 100, 'docAmount': 25, '_deleted': 1},
          {'id': 'c', 'amount': 150, 'docAmount': 37.5},
        ],
      });
      expect(jsNumOr0(out['paidAmount']), 150);
      expect(jsNumOr0(out['remaining']), 350);
      expect(jsNumOr0(out['doctorEarned']), 37.5);
    });

    test('editDebt rejects newTotal < paidAmount', () {
      final g = GenDb.open();
      addTearDown(g.dispose);
      final cfg = <String, Object?>{'doctorPct': 50};
      final res = saveNewRecord(
        g.repos,
        cfg,
        SaveRecordInput(
          name: 'ليلى',
          date: '2026-04-01',
          amount: 500,
          clinic: 'ع1',
          service: 'حشو',
          payment: 'كاش',
          isDebt: true,
          firstPay: 300,
        ),
      );
      expect(
        () => editDebt(
          g.repos,
          cfg,
          res.debtId!,
          name: 'ليلى',
          phone: '',
          notes: '',
          total: 200,
        ),
        throwsArgumentError,
      );

      final forgivenTotal = forgiveDebt(g.repos, cfg, res.debtId!);
      expect(forgivenTotal, 300);
      final afterForgive = g.repos.debts.getById(res.debtId!)!;
      expect(afterForgive['status'], 'paid');
      expect(jsNumOr0(afterForgive['remaining']), 0);
      expect(
        g.db.query(
          "SELECT 1 FROM audit_events WHERE action = 'debt.forgive' AND entity_id = ?",
          [res.debtId!],
        ),
        isNotEmpty,
      );
    });
  });

  group('PROV-03 — Void + Tombstones + Audit Log + Atomic Rollback', () {
    test(
        'deleteEntryCascade tombstones identified installment & logs void audit',
        () {
      final g = GenDb.open();
      addTearDown(g.dispose);
      final cfg = <String, Object?>{'ratesEnabled': true, 'doctorPct': 50};
      final save = saveNewRecord(
        g.repos,
        cfg,
        SaveRecordInput(
          name: 'هند',
          date: '2026-04-01',
          amount: 1000,
          clinic: 'ع1',
          service: 'تركيبة',
          payment: 'كاش',
          isDebt: true,
          firstPay: 0,
          labValue: 200,
        ),
      );
      final debt0 = g.repos.debts.getById(save.debtId!)!;
      final pay1 = payDebtInstallment(
        g.repos,
        cfg,
        debt0,
        amount: 300,
        date: '2026-04-02',
        payment: 'كاش',
      );
      final pay2 = payDebtInstallment(
        g.repos,
        cfg,
        g.repos.debts.getById(save.debtId!)!,
        amount: 200,
        date: '2026-04-03',
        payment: 'تحويل',
      );

      // يجعل الصف قد تزامن مرة ليحتفظ بشاهد الحذف في جدول records.
      g.db.execute(
          "UPDATE records SET server_seq = 1, _origin = 'cloud' WHERE id = ?",
          [pay1.payRecordId]);

      final touched = deleteEntryCascade(
        g.repos,
        cfg,
        id: pay1.payRecordId,
        source: 'r',
      );
      expect(touched, 2);

      final debtAfter = g.repos.debts.getById(save.debtId!)!;
      final rawInsts = (debtAfter['installments'] as List).cast<Map>();
      expect(rawInsts.length, 2,
          reason: 'يجب الاحتفاظ بشاهد القسط المحذوف _deleted: 1');
      final deletedInst =
          rawInsts.firstWhere((e) => e['recordId'] == pay1.payRecordId);
      expect(deletedInst['_deleted'], 1);
      expect(jsNumOr0(debtAfter['paidAmount']), 200);
      expect(jsNumOr0(debtAfter['remaining']), 800);

      final deletedRow = g.db.queryFirst(
          'SELECT _deleted, data FROM records WHERE id = ?',
          [pay1.payRecordId])!;
      expect(deletedRow['_deleted'], 1);
      expect('${deletedRow['data']}', contains('إلغاء القيد'));
      expect('${deletedRow['data']}', contains('_voidedAt'));

      final audits = g.db.query(
          'SELECT action, detail FROM audit_events WHERE entity_id = ?',
          [pay1.payRecordId]);
      expect(audits.any((a) => a['action'] == AuditAction.deleteRecord), isTrue);
      expect(pay2.payRecordId, isNotEmpty);

      expect(auditActionLabel('debt.pay'), isNot('debt.pay'));
      expect(auditActionLabel('debt.void'), isNot('debt.void'));
      expect(auditActionLabel('record.void'), isNot('record.void'));
      expect(auditActionLabel('record.replace'), isNot('record.replace'));
    });

    test('deleteEntryCascade rolls back cleanly inside transaction on failure',
        () {
      final g = GenDb.open();
      addTearDown(g.dispose);
      final cfg = <String, Object?>{'ratesEnabled': true, 'doctorPct': 50};
      final save = saveNewRecord(
        g.repos,
        cfg,
        SaveRecordInput(
          name: 'نور',
          date: '2026-04-05',
          amount: 500,
          clinic: 'ع1',
          service: 'حشو',
          payment: 'كاش',
          isDebt: true,
          firstPay: 0,
        ),
      );
      final pay = payDebtInstallment(
        g.repos,
        cfg,
        g.repos.debts.getById(save.debtId!)!,
        amount: 200,
        date: '2026-04-06',
        payment: 'كاش',
      );
      // نزرع محفّزاً يُسقط شطب السجل بعد تحديث الدين منتصفَ deleteEntryCascade لاختبار التراجع الذري
      g.db.execute('''
        CREATE TRIGGER trg_abort_void_test
        BEFORE UPDATE ON records
        WHEN NEW._deleted = 1
        BEGIN
          SELECT RAISE(ABORT, 'simulated failure mid-cascade');
        END;
      ''');

      expect(
        () => deleteEntryCascade(
          g.repos,
          cfg,
          id: pay.payRecordId,
          source: 'r',
        ),
        throwsA(anything),
      );

      // التراجع الذري: يجب أن تبقى الدفعة وسجلها وسليمة ولم يُشطب القسط.
      final debtStill = g.repos.debts.getById(save.debtId!)!;
      expect(jsNumOr0(debtStill['paidAmount']), 200);
      expect(
        (debtStill['installments'] as List)
            .whereType<Map>()
            .every((e) => !jsTruthy(e['_deleted'])),
        isTrue,
      );
      expect(g.repos.records.getById(pay.payRecordId), isNotNull);
    });

    test('updateRecAmount updates linked unpaid origin debt and writes audit',
        () {
      final g = GenDb.open();
      addTearDown(g.dispose);
      final cfg = <String, Object?>{'doctorPct': 50};
      final res = saveNewRecord(
        g.repos,
        cfg,
        SaveRecordInput(
          name: 'كريم',
          date: '2026-04-10',
          amount: 400,
          clinic: 'ع1',
          service: 'حشو',
          payment: 'كاش',
          isDebt: true,
          firstPay: 0,
        ),
      );
      final ok = updateRecAmount(
        g.repos,
        cfg,
        id: res.entryId,
        type: 'r',
        newAmount: 650,
      );
      expect(ok, isTrue);
      final debt = g.repos.debts.getById(res.debtId!)!;
      expect(jsNumOr0(debt['totalAmount']), 650);
      expect(jsNumOr0(debt['remaining']), 650);
      final audit = g.db.query(
        "SELECT 1 FROM audit_events WHERE action = 'record.edit' AND entity_id = ?",
        [res.entryId],
      );
      expect(audit, isNotEmpty);
    });
  });

  group('PROV-04 & PROV-05 — Precision, Rates, isAnalysis, Arabic & Parity',
      () {
    test('resolveDoctorPct respects explicit 0 and "0" without falling back to 50',
        () {
      expect(resolveDoctorPct({'doctorPct': 0}), 0);
      expect(resolveDoctorPct({'doctorPct': '0'}), 0);
      expect(resolveDoctorPct({'doctorPct': '٠'}), 0);
      expect(resolveDoctorPct({'doctorPct': null, 'ratesEnabled': true}), 50);
    });

    test('isAnalysis rows never mark MoneySnapshot usesFallback = true', () {
      final g = GenDb.open();
      addTearDown(g.dispose);
      g.repos.records.upsertLocal({
        'id': 'rec-snap',
        'date': '2024-05-10',
        'name': 'علي',
        'clinic': 'ع1',
        'service': 'حشو',
        'amount': 200,
        'payment': 'كاش',
        '_rateSnapshot': {'doctorPct': 40},
      });
      g.repos.records.upsertLocal({
        'id': 'anal-1',
        'date': '2024-05-11',
        'name': 'علي',
        'clinic': 'ع1',
        'service': 'تحليل',
        'amount': 50,
        'payment': 'كاش',
        'isAnalysis': 1,
      });

      final svc = MoneySnapshotService(
        g.repos,
        now: () => DateTime(2031, 1, 15),
        shadowSampleRate: 0.0,
      );
      final live = svc.computeLive('2024-05', 50);
      expect(live.usesFallback, isFalse);
      svc.buildMonth('2024-05', 50);
      // قراءة بنسبتَي طبيب مختلفتين تنجح لأن التحليل لا يعتمد على النسبة الحية.
      expect(svc.readValid('2024-05', 30), isNotNull);
      expect(svc.readValid('2024-05', 70), isNotNull);
    });

    test('formatEditableAmount preserves fractional decimals cleanly', () {
      expect(formatEditableAmount(150.50), '150.5');
      expect(formatEditableAmount(150.0), '150');
      expect(formatEditableAmount(10.125), '10.125');
      expect(formatEditableAmount(0), '0');
    });

    test('Arabic digits ١٥٠٠ parse cleanly across analyses, expenses & logic',
        () {
      expect(jsNumOr0('١٥٠٠'), 1500);
      expect(
        currentMonthTotal(
          [
            {'date': '2026-04-10', 'amount': '١٥٠٠'},
            {'date': '2026-04-12', 'amount': '٢٥٠.٥'},
          ],
          today: '2026-04-15',
        ),
        1750.5,
      );
      final t = monthAnalysesTotals(
        [
          {
            'id': 'a1',
            'isAnalysis': 1,
            'date': '2026-04-03',
            'amount': '١٥٠٠',
            'payment': 'كاش',
          },
          {
            'id': 'a2',
            'isAnalysis': 1,
            'date': '2026-04-04',
            'amount': '٥٠٠',
            'payment': 'تحويل',
          },
        ],
        month: '2026-04',
      );
      expect(t.cash, 1500);
      expect(t.transfer, 500);
    });

    test('minorScaleForCurrency & kMinorPerUnit & serverMoneyCalcEnabled defaults',
        () {
      expect(kMinorPerUnit, 100);
      expect(serverMoneyCalcEnabled({}), isFalse);
      expect(minorScaleForCurrency('د.ل'), 1000);
      expect(minorScaleForCurrency('LYD'), 1000);
      expect(minorScaleForCurrency('TND'), 1000);
      expect(minorScaleForCurrency('KWD'), 1000);
      expect(minorScaleForCurrency('USD'), 100);
      expect(minorScaleForCurrency(null), 100);

      final m = toMinor(1.235, scale: 1000);
      expect(m, 1235);
      expect(fromMinor(m, scale: 1000), 1.235);
      expect(
        sumMinor(
          [
            {'amount': 1.111},
            {'amount': 2.222},
          ],
          'amount',
          scale: 1000,
        ),
        3.333,
      );
    });

    test('SUM(raw) == SUM(snapshots) parity & per-month hybrid yearly reuse',
        () {
      final g = GenDb.open();
      addTearDown(g.dispose);
      final gen = RowGen(19);
      const months = ['2024-01', '2024-02', '2024-03'];
      seedGenerated(g.repos, gen, months, perMonth: 12);

      // إثبات عدم وجود انجراف IEEE-754 على مبالغ 0.01 * 100 في التقارير الخام أيضاً.
      final allRecs = g.repos.records.getAll().cast<Map<String, Object?>>();
      final allPros = g.repos.prosthetics.getAll().cast<Map<String, Object?>>();
      final allDebts = g.repos.debts.getAll().cast<Map<String, Object?>>();

      final svc = MoneySnapshotService(
        g.repos,
        now: () => DateTime(2031, 1, 15),
        shadowSampleRate: 0.0,
        buildOnServe: false,
      );
      for (final m in months) {
        svc.buildMonth(m, 40);
      }

      var rawRevC = 0;
      var snapRevC = 0;
      var rawExpC = 0;
      var snapExpC = 0;
      for (final m in months) {
        final rawRep = getMonthlyReport(allRecs, allPros, allDebts, m, 40);
        rawRevC += toCents(rawRep.grandTotal);
        rawExpC += toCents(g.repos.expenses.monthExpenseTotals(m).total);
        final snap = svc.readValid(m, 40)!;
        snapRevC += snap.main['report/grandTotal']!;
        snapExpC += snap.main['exp/total']!;
      }
      expect(snapRevC, rawRevC);
      expect(snapExpC, rawExpC);

      // نحذف لقطة 2024-03 لنحاكي شهراً غير محلي (needsFetch)، بينما تبقى 2024-01 و 2024-02 في money_snapshots.
      g.db.execute("DELETE FROM money_snapshots WHERE month = '2024-03'");
      final partialSvc = MoneySnapshotService(
        g.repos,
        now: () => DateTime(2031, 1, 15),
        rowsPresent: (m) => m != '2024-03',
        shadowSampleRate: 0.0,
        buildOnServe: false,
      );
      final ys = partialSvc.serveYear('2024', 40);
      expect(ys.report, isNull,
          reason: 'الشهر 2024-03 غير محلي فالسنة غير مكتملة للخدمة الكاملة');
      expect(ys.months[0].source, MoneySource.snapshot);
      expect(ys.months[1].source, MoneySource.snapshot);
      expect(ys.months[2].source, MoneySource.needsFetch);

      // تمرير صفوف 2024-03 وحدها يثبت أن 2024-01 و 2024-02 قرآ من اللقطات مباشرة.
      final m3Recs = g.repos.records.getForMonth('2024-03').cast<Map<String, Object?>>();
      final m3Pros = g.repos.prosthetics.getForMonth('2024-03').cast<Map<String, Object?>>();
      final hybrid = buildHybridYearView(
        '2024',
        yearServe: ys,
        records: m3Recs,
        prosthetics: m3Pros,
        debts: allDebts,
        clinics: const [],
        doctorPct: 40,
        expensesOf: (m) => g.repos.expenses.monthExpenseTotals(m).total,
        frozenRowsOf: (_) => const [],
        sourceFrom: '2024-01',
        sourceToExcl: '2025-01',
      );
      expect(toCents(hybrid.report.revenue), rawRevC);
      expect(toCents(hybrid.report.expenses), rawExpC);
    });
  });

  group('Pure monetary helpers — monthData & treasury_logic & home_logic', () {
    test('zero float drift across treasury and monthData helpers', () {
      final rows = [
        for (var i = 0; i < 100; i++)
          <String, Object?>{
            'id': 'r-$i',
            'date': '2026-04-01',
            'amount': 0.1,
            'payment': 'كاش',
            'clinic': 'ع1',
            'service': 'كشف',
          },
      ];
      final md = monthData(
        '2026-04',
        records: rows,
        prosthetics: const [],
        debts: const [],
      );
      expect(md.cash, 10);
      expect(filteredDetailTotal(rows), 10);
      expect(todayIncome(rows, const [], const []), greaterThanOrEqualTo(0));
    });
  });
}
