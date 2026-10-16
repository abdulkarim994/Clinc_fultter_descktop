/// م484 — اختبارُ اللقطاتِ الشهريةِ المختومةِ.
///
/// 1. تسلسلُ MonthlyReport/ClinicProfitRow بالقروشِ (لا double).
/// 2. اللقطةُ الصالحةُ تُقبَل، والقديمةُ النسخةِ تُرفَض.
/// 3. **التطابقُ الذهبيُّ**: لقطةُ كلِّ شهرٍ == getMonthlyReport بالقرش،
///    ومجموعُ الأشهرِ الاثني عشر == إجمالياتِ السنة (yearTotals).
/// 4. تعديلٌ رجعيٌّ يغيّر البصمةَ ⇒ التحقق `false` ⇒ إعادةُ الختمِ تعطي الرقمَ
///    الجديدَ الصحيح. وحذفُ سجلٍّ يُكتشف.
/// 5. رفعُ `kProfitsLogicVersion` (لقطةٌ بنسخةٍ أقدم) يجعلها `stale`.
/// 6. جهازان يختمان الشهرَ نفسَه فيحصلان على الحمولةِ الماليةِ نفسِها بالقرش.
/// 7. الشهرُ الذي فيه صفٌّ متسخٌ لا يُختم.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:dental_clinic_flutter/features/finance/rollups_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// نقلٌ مزيّفٌ (لا يُستعمل في هذه الاختبارات — البصماتُ تُمرَّر صراحةً).
class _NoopSync implements SyncTransport {
  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async => const [];

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async =>
      const PullPage(rows: [], safe: 0);
}

/// خادمُ بصماتٍ في الذاكرة: يحسب البصمةَ بالصيغةِ نفسِها من صفوفهِ المُبذورة.
class _FakeFp implements MonthFingerprintsTransport, MonthFetchTransport {
  final Map<String, List<FingerprintRow>> rows = {};

  void seed(String month, List<FingerprintRow> rs) => rows[month] = [...rs];

  void addRow(String month, String entity, String id, int txid) =>
      (rows[month] ??= []).add(FingerprintRow(entity, id, txid));

  void removeRow(String month, String entity, String id) =>
      rows[month]?.removeWhere((r) => r.entity == entity && r.id == id);

  void setTxid(String month, String entity, String id, int txid) {
    final list = rows[month];
    if (list == null) return;
    for (var i = 0; i < list.length; i++) {
      final r = list[i];
      if (r.entity == entity && r.id == id) {
        list[i] = FingerprintRow(entity, id, txid);
      }
    }
  }

  @override
  Future<List<Map<String, Object?>>> monthFingerprints(
      String from, String to) async {
    final out = <Map<String, Object?>>[];
    rows.forEach((m, rs) {
      if (m.compareTo(from) >= 0 && m.compareTo(to) <= 0) {
        final f = computeMonthFingerprint(m, rs).toMap();
        f['month'] = m;
        out.add(f);
      }
    });
    out.sort((a, b) => '${a['month']}'.compareTo('${b['month']}'));
    return out;
  }

  @override
  Future<List<PullRow>> fetchEntityMonth(String entity, String month,
          {int limit = 5000}) async =>
      const [];
}

/// يبذر سجلاً نقدياً بسيطاً (payment='كاش') في جدول records.
void _seedRecord(
  LocalDb db,
  String id,
  String date, {
  num amount = 100,
  String clinic = 'A',
  int txid = 1,
  int dirty = 0,
  int deleted = 0,
}) {
  db.execute(
    'INSERT OR REPLACE INTO records '
    '(id, date, amount, clinic, patient_name, data, server_seq, _dirty, '
    '_deleted) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
    [
      id,
      date,
      amount,
      clinic,
      'مريض $id',
      jsonEncode({'payment': 'كاش', 'service': 'كشف'}),
      txid,
      dirty,
      deleted,
    ],
  );
}

/// تمثيلُ التقريرِ بالقروشِ (للمقارنةِ الذهبيةِ بالقرشِ لا بالعائمة).
Map<String, int> _cents(MonthlyReport r) => {
      'recCount': r.recCount,
      'recCash': _c(r.recCash),
      'recXfer': _c(r.recXfer),
      'recTotal': _c(r.recTotal),
      'recDoctor': _c(r.recDoctor),
      'recClinic': _c(r.recClinic),
      'prosCount': r.prosCount,
      'prosRevenue': _c(r.prosRevenue),
      'prosLabCost': _c(r.prosLabCost),
      'prosProfit': _c(r.prosProfit),
      'prosDoctor': _c(r.prosDoctor),
      'prosClinic': _c(r.prosClinic),
      'doctorTotal': _c(r.doctorTotal),
      'clinicTotal': _c(r.clinicTotal),
      'grandTotal': _c(r.grandTotal),
    };

int _c(num v) => (v * 100).round();

/// جهازٌ اختباري: قاعدةٌ حقيقية + سياقٌ بنقلٍ مزيّفٍ لا يفعل شيئاً.
class _Device {
  _Device._(this.tmp, this.db, this.repos, this.ctx);

  final Directory tmp;
  final LocalDb db;
  final Repositories repos;
  final SyncContext ctx;

  factory _Device.create() {
    final tmp = Directory.systemTemp.createTempSync('m484_roll_');
    final db = LocalDb.open(p.join(tmp.path, 'd.db'));
    final repos = Repositories(db);
    final ctx = SyncContext(db: db, repos: repos, transport: _NoopSync());
    return _Device._(tmp, db, repos, ctx);
  }

  void dispose() {
    db.close();
    tmp.deleteSync(recursive: true);
  }
}

void main() {
  group('م484 — اللقطاتُ الشهريةُ', () {
    test('١ — تسلسلٌ بالقروشِ (MonthlyReport)', () {
      final report = MonthlyReport(
        recCount: 10,
        recCash: 10050,
        recXfer: 20000,
        recTotal: 30050,
        recDoctor: 15025,
        recClinic: 15025,
        prosCount: 2,
        prosRevenue: 50000,
        prosLabCost: 10000,
        prosProfit: 40000,
        prosDoctor: 20000,
        prosClinic: 20000,
        doctorTotal: 35025,
        clinicTotal: 35025,
        grandTotal: 70050,
      );

      final json = report.toJson();
      for (final v in json.values) {
        if (v is num) {
          expect(v % 1, 0, reason: 'القروشُ أعدادٌ صحيحةٌ');
        }
      }

      final restored = MonthlyReport.fromJson(json);
      expect(restored.grandTotal, 70050);
      expect(restored.recCount, 10);
    });

    test('١ب — تسلسلٌ بالقروشِ (ClinicProfitRow) لا double', () {
      const row = ClinicProfitRow('عيادة أ', 100.5, 50.25, 50.25, 3.75);
      final json = row.toJson();
      for (final v in json.values) {
        if (v is num) expect(v % 1, 0, reason: 'لا كسورَ في القروش');
      }
      final back = ClinicProfitRow.fromJson(json);
      expect(_c(back.revenue), 10050);
      expect(_c(back.doctor), 5025);
      expect(_c(back.clinicShare), 5025);
      expect(_c(back.lab), 375);
    });

    test('٢ — النسخةُ القديمةُ تُرفَض', () {
      final rollup = MonthlyRollup(
        scope: 'all',
        month: '2024-03',
        report: MonthlyReport(
          recCount: 0,
          recCash: 0,
          recXfer: 0,
          recTotal: 0,
          recDoctor: 0,
          recClinic: 0,
          prosCount: 0,
          prosRevenue: 0,
          prosLabCost: 0,
          prosProfit: 0,
          prosDoctor: 0,
          prosClinic: 0,
          doctorTotal: 0,
          clinicTotal: 0,
          grandTotal: 0,
        ),
        fingerprint: {'row_count': 0},
        logicVersion: 999,
        computedAt: DateTime.now().toIso8601String(),
        deviceId: 'test',
      );

      expect(rollup.isValid, isFalse, reason: 'النسخةُ غيرُ الحاليةِ ⇒ باطلةٌ');
    });

    test('٣ — التطابقُ الذهبيُّ ومجموعُ السنة', () async {
      final dev = _Device.create();
      addTearDown(dev.dispose);
      final fp = _FakeFp();

      // سنةٌ كاملةٌ باردة (2020) — سجلٌّ لكلِّ شهر.
      final recs = <Map<String, Object?>>[];
      for (var m = 1; m <= 12; m++) {
        final id = 'r-$m';
        final mm = m.toString().padLeft(2, '0');
        final amount = 100 + m;
        _seedRecord(dev.db, id, '2020-$mm-10', amount: amount, txid: m);
        fp.addRow('2020-$mm', 'records', id, m);
        recs.add({
          'id': id,
          'date': '2020-$mm-10',
          'amount': amount,
          'clinic': 'A',
          'payment': 'كاش',
          'service': 'كشف',
        });
      }

      final n = await sealColdMonths(dev.ctx, fingerprints: fp);
      expect(n, 12, reason: 'كلُّ أشهرِ 2020 باردةٌ ومؤهلةٌ');

      var sumRecTotal = 0;
      for (var m = 1; m <= 12; m++) {
        final mm = m.toString().padLeft(2, '0');
        final month = '2020-$mm';
        final rollup = rollupFor(dev.db, month);
        expect(rollup, isNotNull, reason: '$month مختومٌ');

        // التطابقُ الذهبيُّ: نفسُ حصيلة getMonthlyReport بالقرش.
        final live = getMonthlyReport(recs, const [], const [], month, 50);
        expect(_cents(rollup!.report), _cents(live),
            reason: '$month: اللقطةُ == الحسابُ الحيُّ');
        sumRecTotal += _c(rollup.report.recTotal);
      }

      final yt = yearTotals('2020',
          records: recs, prosthetics: const [], debts: const []);
      expect(sumRecTotal, _c(yt.cash) + _c(yt.xfer),
          reason: 'مجموعُ الأشهرِ الاثني عشر == إجماليُّ السنة');
    });

    test('٤ — تعديلٌ رجعيٌّ وحذفٌ يُكتشفان ثم إعادةُ الختم', () async {
      final dev = _Device.create();
      addTearDown(dev.dispose);
      final fp = _FakeFp();

      _seedRecord(dev.db, 'r1', '2020-03-10', amount: 100, txid: 5);
      fp.addRow('2020-03', 'records', 'r1', 5);
      expect(await sealColdMonths(dev.ctx, fingerprints: fp), 1);

      final before = rollupFor(dev.db, '2020-03')!;
      expect(await verifyRollups(dev.db, '2020-03', '2020-03', fingerprints: fp),
          {'2020-03': true});

      // تعديلٌ رجعيٌّ على السجل: المبلغُ ورقمُ الإدراجِ يتغيّران على الخادم.
      dev.db.execute(
          'UPDATE records SET amount = 250, server_seq = 9 WHERE id = ?', ['r1']);
      fp.setTxid('2020-03', 'records', 'r1', 9);

      final v = await verifyRollups(dev.db, '2020-03', '2020-03', fingerprints: fp);
      expect(v['2020-03'], isFalse, reason: 'البصمةُ تغيّرت ⇒ stale');

      // إعادةُ الختمِ تعطي الرقمَ الجديدَ الصحيح.
      expect(await resealMonth(dev.ctx, '2020-03', fingerprints: fp), isTrue);
      final after = rollupFor(dev.db, '2020-03')!;
      expect(_c(after.report.grandTotal), 25000);
      expect(_c(before.report.grandTotal), 10000);
      expect(await verifyRollups(dev.db, '2020-03', '2020-03', fingerprints: fp),
          {'2020-03': true});

      // حذفُ سجلٍّ يُكتشف أيضاً (الحذفُ يغيّر البصمةَ — كالخادم).
      dev.db.execute(
          'UPDATE records SET _deleted = 1, server_seq = 10 WHERE id = ?', ['r1']);
      fp.setTxid('2020-03', 'records', 'r1', 10);
      final vDel = await verifyRollups(dev.db, '2020-03', '2020-03', fingerprints: fp);
      expect(vDel['2020-03'], isFalse, reason: 'الحذفُ يُكتشف بالبصمة');
    });

    test('٥ — نسخةُ المنطقِ القديمةُ ⇒ كلُّ اللقطاتِ stale', () async {
      final dev = _Device.create();
      addTearDown(dev.dispose);
      final fp = _FakeFp();

      _seedRecord(dev.db, 'r1', '2020-03-10', amount: 100, txid: 5);
      fp.addRow('2020-03', 'records', 'r1', 5);
      expect(await sealColdMonths(dev.ctx, fingerprints: fp), 1);

      // نُحاكي لقطةً منسوخةً من إصدارٍ منطقيٍّ أقدم.
      final payload = (jsonDecode(dev.db
              .queryFirst('SELECT payload FROM monthly_rollups')!['payload']
          as String) as Map)
          .cast<String, Object?>();
      payload['logic_version'] = kProfitsLogicVersion - 1;
      dev.db.execute('UPDATE monthly_rollups SET payload = ?', [jsonEncode(payload)]);

      expect(rollupFor(dev.db, '2020-03'), isNull, reason: 'اللقطةُ باطلةٌ');
      final v = await verifyRollups(dev.db, '2020-03', '2020-03', fingerprints: fp);
      expect(v['2020-03'], isFalse, reason: 'نسخةٌ أقدم ⇒ stale');
    });

    test('٦ — جهازان يختمان نفسَ الشهر ⇒ نفسُ الحمولةِ المالية', () async {
      final a = _Device.create();
      final b = _Device.create();
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      final fpa = _FakeFp();
      final fpb = _FakeFp();

      for (final d in [a, b]) {
        _seedRecord(d.db, 'r1', '2020-03-10', amount: 100, clinic: 'A', txid: 7);
        _seedRecord(d.db, 'r2', '2020-03-11', amount: 200, clinic: 'B', txid: 8);
      }
      fpa.addRow('2020-03', 'records', 'r1', 7);
      fpa.addRow('2020-03', 'records', 'r2', 8);
      fpb.addRow('2020-03', 'records', 'r1', 7);
      fpb.addRow('2020-03', 'records', 'r2', 8);

      expect(await sealColdMonths(a.ctx, fingerprints: fpa), 1);
      expect(await sealColdMonths(b.ctx, fingerprints: fpb), 1);

      Map<String, Object?> payloadOf(_Device d) {
        final raw = d.db
            .queryFirst('SELECT payload FROM monthly_rollups')!['payload'] as String;
        final m = (jsonDecode(raw) as Map).cast<String, Object?>();
        m.remove('device_id');
        m.remove('computed_at');
        return m;
      }

      expect(payloadOf(a), payloadOf(b),
          reason: 'الحسابُ حتميٌّ ⇒ الحمولةُ الماليةُ متطابقةٌ بالقرش');
    });

    test('٧ — الشهرُ ذو الصفِّ المتسخ لا يُختم', () async {
      final dev = _Device.create();
      addTearDown(dev.dispose);
      final fp = _FakeFp();

      _seedRecord(dev.db, 'r1', '2020-03-10', amount: 100, txid: 5, dirty: 1);
      fp.addRow('2020-03', 'records', 'r1', 5);

      expect(await sealColdMonths(dev.ctx, fingerprints: fp), 0);
      expect(rollupFor(dev.db, '2020-03'), isNull,
          reason: 'صفٌّ متسخٌ ⇒ لا ختم');
    });
  });
}
