/// م494 — **الختمُ قبل الإخلاء** + الأرباحُ لأيِّ شهرٍ أو سنة.
///
/// ## قاعدةُ م494 الصارمة
/// لا يُمحى شهرُ سجلاتٍ (بياناتٌ مالية) بلا لقطةِ أرباحٍ مختومةٍ صالحة:
/// بوابةٌ **داخل `evictColdSafe` نفسِها** (والجسرُ في `auto_evictor` يختم قبل
/// الاستدعاء)، و`sealMonthsNow` تُغلق «جاري التحديث» في الجلسةِ نفسِها —
/// بجلبِ الجهازِ الباردِ شهرَه مؤقتاً وحسابِه في الذاكرة، ولقطةٍ صفريةٍ لشهرٍ
/// فارغٍ مؤكَّدٍ من الخادم.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/money.dart' show toCents;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/finance/rollups_service.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart' show SyncContext;
import 'package:dental_clinic_flutter/data/sync/eviction_lock.dart' show EvictOk;
import 'package:dental_clinic_flutter/data/sync/fake_server.dart'
    show FakeSyncServer, SrvRow;
import 'package:dental_clinic_flutter/data/sync/space_maintenance.dart';
import 'package:dental_clinic_flutter/features/finance/profits_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'm164_sync_device.dart' show FakeServerBundle;

int _oldMs() =>
    DateTime.now().subtract(const Duration(days: 400)).millisecondsSinceEpoch;

void _rec(
  Repositories r,
  LocalDb db, {
  required String id,
  required String date,
  int amount = 100,
  int dirty = 0,
}) {
  r.records.upsertLocal({
    'id': id,
    'name': 'مريض م494',
    'phone': '0900',
    'clinic': 'ع',
    'date': date,
    'service': 'كشف',
    'amount': amount,
  });
  db.db.execute(
    'UPDATE records SET _mod = ?, _dirty = ?, _tier = NULL WHERE id = ?',
    [_oldMs(), dirty, id],
  );
}

/// قناةُ بصماتٍ مزيَّفة: خريطةُ شهر → بصمة.
class _FpMap implements MonthFingerprintsTransport {
  _FpMap(this.byMonth);

  final Map<String, MonthFingerprint> byMonth;

  @override
  Future<List<Map<String, Object?>>> monthFingerprints(
    String from,
    String to,
  ) async =>
      [
        for (final e in byMonth.entries)
          if (e.key.compareTo(from) >= 0 && e.key.compareTo(to) <= 0)
            {'month': e.key, ...e.value.toMap()},
      ];
}

/// بصمةُ شهرٍ من صفوفِ الخادمِ المزيَّف (صيغةُ 0105: الكياناتِ الخمسة).
MonthFingerprint _serverFp(FakeSyncServer s, String month) {
  final rows = <FingerprintRow>[];
  for (final e in const [
    'records',
    'prosthetics',
    'expenses',
    'xrays',
    'debts',
  ]) {
    final byId = s.rows[e] ?? const <String, SrvRow>{};
    byId.forEach((id, r) {
      if (!('${r.payload['date'] ?? ''}').startsWith(month)) return;
      rows.add(FingerprintRow(e, id, r.txid));
    });
  }
  return computeMonthFingerprint(month, rows);
}

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m494_seal_');
    db = LocalDb.open(p.join(tmp.path, 'd.db'));
    repos = Repositories(db);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  group('🔴 بوابةُ الختمِ الصارمة — لا إخلاءَ شهرٍ ماليٍّ بلا لقطة', () {
    test('١ — شهرٌ بلا لقطةٍ ⇒ يُرفض ولا يُحذف صفّ', () {
      _rec(repos, db, id: 'r1', date: '2024-01-05');
      _rec(repos, db, id: 'r2', date: '2024-01-15');
      _rec(repos, db, id: 'r3', date: '2024-01-25');

      final rep = evictColdSafe(db, enabled: true) as EvictOk;
      expect(rep.freed, 0, reason: 'ممنوعُ حذفٍ قبل الختم');
      expect(rep.report?.stopped, 'noRollup');
      expect(
        (db.query('SELECT COUNT(*) c FROM records WHERE _deleted=0')
                .first['c'] as num)
            .toInt(),
        3,
        reason: '🔴 مُحيَ صفٌّ ماليٌّ بلا لقطةٍ أبدية',
      );
    });

    test('١ب — إطفاءُ rollupsEnabled ⇒ المفتاحُ يسمح (تراجعٌ آمن)', () {
      _rec(repos, db, id: 'r1', date: '2024-01-05');
      _rec(repos, db, id: 'r2', date: '2024-01-15');

      final rep = evictColdSafe(
        db,
        enabled: true,
        cfg: const {'rollupsEnabled': false},
      ) as EvictOk;
      expect(rep.report?.stopped, '');
      expect(rep.freed, 1, reason: 'حرسُ البقاءِ يُبقي الأحدثَ فقط');
    });

    test('٢ — ختمٌ ثم إخلاء: اللقطةُ تسمح وتبقى صالحةً بلا فرقِ قرش', () async {
      _rec(repos, db, id: 'r1', date: '2024-01-05');
      _rec(repos, db, id: 'r2', date: '2024-01-15');
      _rec(repos, db, id: 'r3', date: '2024-01-25');
      final ctx =
          SyncContext(db: db, repos: repos, transport: FakeSyncServer());

      final fp = localFingerprint(db, '2024-01');
      final sealed = await sealMonthsNow(
        ctx,
        months: const ['2024-01'],
        fingerprints: _FpMap({'2024-01': fp}),
      );
      expect(sealed, 1);
      final before = rollupFor(db, '2024-01');
      expect(before, isNotNull);
      final beforeC = toCents(before!.report.grandTotal);
      expect(beforeC, 30000, reason: '٣ × 100.00');

      final rep = evictColdSafe(db, enabled: true) as EvictOk;
      expect(rep.freed, greaterThan(0), reason: 'اللقطةُ فتحت الإخلاء');
      expect(rollupFor(db, '2024-01'), isNotNull,
          reason: 'اللقطةُ باقيةٌ بعد الحذف');

      final h = monthReportHybrid(
        db,
        '2024-01',
        liveComputer: () => throw StateError('يجب ألّا يُحسب حياً'),
        rollupsEnabled: true,
      );
      expect(h.status, HybridStatus.sealed);
      expect(toCents(h.report!.grandTotal), beforeC,
          reason: 'الرقمُ قبل الإخلاء == بعده');
    });
  });

  group('الأرباحُ لأيِّ شهر — جهازٌ باردٌ و«جاري التحديث» تزول', () {
    test('٣ — ٢٤ شهراً خالياً محلياً: تُختم خلال الجلسة والسنةُ تُجمع بلا فرق',
        () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      final months = [
        for (final y in const [2023, 2024])
          for (var i = 1; i <= 12; i++) '$y-${'$i'.padLeft(2, '0')}',
      ];
      for (final m in months) {
        _rec(b.a.repos, b.a.db, id: 's-$m-a', date: '$m-05', dirty: 1);
        _rec(b.a.repos, b.a.db,
            id: 's-$m-b', date: '$m-15', amount: 50, dirty: 1);
      }
      for (var i = 0; i < 400; i++) {
        await b.a.engine.runCycle('push');
        if (b.a.engine.getEngineStatus().pending == 0) break;
      }
      // جهازٌ بارد: الصفوفُ على الخادمِ فقط.
      b.a.db.execute('DELETE FROM records');

      final fps = {for (final m in months) m: _serverFp(b.server, m)};
      final sealed = await sealMonthsNow(
        b.a.ctx,
        months: months,
        fingerprints: _FpMap(fps),
      );
      expect(sealed, 24, reason: 'كلُّ الأشهرِ خُتمت في الجلسة');
      for (final m in months) {
        expect(rollupFor(b.a.db, m), isNotNull, reason: m);
      }

      final hy = yearReportHybrid(
        b.a.db,
        '2023',
        liveComputer: (_) => throw StateError('يجب ألّا يُحسب حياً'),
        expensesOf: (_) => 0,
        analysesOf: (_) => 0,
        rollupsEnabled: true,
      );
      expect(hy.status, HybridStatus.sealed,
          reason: 'لا «جاري التحديث» بعد اليوم');
      expect(hy.missingMonths, isEmpty);
      var sumC = 0;
      for (final row in hy.report!.months) {
        sumC += toCents(row.revenue);
      }
      expect(toCents(hy.report!.revenue), sumC,
          reason: 'السنةُ == مجموعُ أشهرها');
      expect(sumC, 12 * 15000, reason: 'كلُّ شهرٍ 150.00');
    });

    test('٤ — شهرٌ فارغٌ مؤكَّدٌ من الخادم ⇒ لقطةٌ صفريةٌ ولا تعليقَ سنة', () async {
      final ctx =
          SyncContext(db: db, repos: repos, transport: FakeSyncServer());
      final fp = computeMonthFingerprint('2022-05', const []);
      final sealed = await sealMonthsNow(
        ctx,
        months: const ['2022-05'],
        fingerprints: _FpMap({'2022-05': fp}),
      );
      expect(sealed, 1);
      final r = rollupFor(db, '2022-05');
      expect(r, isNotNull);
      expect(toCents(r!.report.grandTotal), 0);
      final h = monthReportHybrid(
        db,
        '2022-05',
        liveComputer: () => throw StateError('يجب ألّا يُحسب حياً'),
        rollupsEnabled: true,
      );
      expect(h.status, HybridStatus.sealed);
    });
  });
}
