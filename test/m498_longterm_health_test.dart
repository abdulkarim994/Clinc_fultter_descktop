/// م498 — صحةُ طويلِ الأمد: ميزانيّةُ الحجمِ مقيسةً لا مفترَضة، ومؤشرٌ
/// حرجٌ للبحثِ المحليّ، وحراسةُ سلامةِ اللقطاتِ المختومةِ (بصمة 0105).
///
/// ## القياسُ لا الافتراض
/// الخطةُ تقول «< 50MB لـ47 ألف مريض — يُبرهن لا يُفترض». هنا يُبنى شكلُ
/// السنةِ كاملاً (47,000 مريضًا، 1,600 دينٍ، 12 لقطةً شهريةً مختومةً) ويُقاس
/// حجمُ القاعدةِ بالبايت بعد `VACUUM`. الرقمُ يُطبع في السجلِّ للتوثيق.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/finance/rollups_service.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart'
    show FakeSyncServer;
import 'package:dental_clinic_flutter/data/sync/integrity_audit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const int kPatients = 47000;
const int kDebts = 1600;
const int kRollupMonths = 12;

void main() {
  test('ميزانيّةُ الحجم: 47 ألف مريض + 1600 دين + 12 لقطة ≤ 50MB', () {
    final tmp = Directory.systemTemp.createTempSync('m498_size_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final db = LocalDb.open(p.join(tmp.path, 'd.db'));
    addTearDown(db.close);

    final sw = Stopwatch()..start();
    // مرضى بضغطةٍ واحدة (محفّزاتُ FTS/الثلاثيات تعمل كما في الإنتاج).
    db.execute('''
      WITH RECURSIVE seq(n) AS (
        SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < $kPatients
      )
      INSERT INTO patients
        (id, name, phone, file_code, last_visit, _mod, _dirty, _deleted)
      SELECT 'm498-p' || n,
             'مريض تجريبي ' || n,
             '09' || printf('%08d', n),
             'M' || printf('%05d', n),
             '2026-05-01',
             1,
             0,
             0
        FROM seq;
    ''');
    // الفهرسُ الدائمُ من نفس المصدر (نظيرُ بناءِ الهجرة).
    db.execute('DELETE FROM patient_index;');
    db.execute('''
      INSERT INTO patient_index
        (patient_id, name_norm, phone_norm, file_code_norm, last_visit, updated_at)
      SELECT id, name, phone, LOWER(TRIM(COALESCE(file_code, ''))),
             last_visit, datetime('now')
        FROM patients WHERE IFNULL(_deleted, 0) = 0;
    ''');
    final patientsMs = sw.elapsedMilliseconds;
    sw.reset();

    // ديونُ سنةٍ كاملة (مسددةٌ وغيرُ مسددة) — دائمةٌ لا تُخلى.
    db.execute('''
      WITH RECURSIVE seq(n) AS (
        SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < $kDebts
      )
      INSERT INTO debts
        (id, patient_name, total_amount, paid_amount, remaining, status,
         _mod, _dirty, _deleted, data)
      SELECT 'm498-d' || n,
             'مريض تجريبي ' || n,
             300, CASE WHEN n % 3 = 0 THEN 300 ELSE 50 END,
             CASE WHEN n % 3 = 0 THEN 0 ELSE 250 END,
             CASE WHEN n % 3 = 0 THEN 'paid' ELSE 'open' END,
             1, 0, 0,
             json_object('name', 'مريض تجريبي ' || n,
                         'phone', '09' || printf('%08d', n),
                         'clinic', CASE WHEN n % 2 = 0 THEN 'الصفوة' ELSE 'النور' END,
                         'date', '2025-' || printf('%02d', 1 + (n % 12)) || '-15',
                         'total_amount', 300,
                         'paid_amount', CASE WHEN n % 3 = 0 THEN 300 ELSE 50 END,
                         'remaining', CASE WHEN n % 3 = 0 THEN 0 ELSE 250 END,
                         'status', CASE WHEN n % 3 = 0 THEN 'paid' ELSE 'open' END)
        FROM seq;
    ''');
    final debtsMs = sw.elapsedMilliseconds;
    sw.reset();

    // لقطاتُ سنةٍ مختومة (سنةُ محاكاةٍ) بحمولةِ تقريرٍ واقعيّة.
    for (var i = 0; i < kRollupMonths; i++) {
      final m = DateTime(2025, 1 + i).toIso8601String().substring(0, 7);
      final payload = jsonEncode({
        'month': m,
        'scope': 'all',
        'schema': 1,
        'logic_version': 1,
        'fp': {'row_count': 1200, 'max_txid': 9000, 'amount_hash': 'x' * 32},
        'report': {
          'month': m,
          'records_cash': 12500.25,
          'records_transfer': 8200.5,
          'records_debt': 3100,
          'records_total': 23800.75,
          'analyses': 700,
          'prosthetics': 4300.75,
          'prosthetics_lab': 900.5,
          'prosthetics_profit': 3400.25,
          'expenses': 2100.5,
          'expenses_cash': 1500,
          'profit': 20600.25,
        },
        'clinic_rows': [
          for (var j = 0; j < 3; j++)
            {
              'clinic': 'عيادة $j',
              'records_cash': 4000.0 + j,
              'records_transfer': 2700.0 + j,
              'records_debt': 1000.0 + j,
              'analyses': 230.0 + j,
              'prosthetics': 1400.0 + j,
              'prosthetics_lab': 300.0 + j,
              'expenses': 700.0 + j,
              'profit': 6700.0 + j,
            }
        ],
        'computed_at': '$m-28T10:00:00.000',
        'device_id': 'm498',
      });
      db.execute(
        'INSERT OR REPLACE INTO monthly_rollups (scope, month, payload) '
        'VALUES (?, ?, ?)',
        ['all', m, payload],
      );
    }
    final rollupsMs = sw.elapsedMilliseconds;

    db.execute('VACUUM');
    try {
      db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    } catch (_) {/* أفضل جهد */}

    final pages =
        (db.queryFirst('PRAGMA page_count')?.values.first as int?) ?? 0;
    final pageSize =
        (db.queryFirst('PRAGMA page_size')?.values.first as int?) ?? 0;
    final bytes = pages * pageSize;
    final mb = bytes / (1024 * 1024);

    // المؤشرُ الحرج: البحثُ المحليُّ على 47 ألفاً (فهرسُ م491).
    final repos = Repositories(db);
    final swSearch = Stopwatch()..start();
    var hits = 0;
    for (var i = 0; i < 3; i++) {
      hits = repos.patients.searchIndexed('مريض تجريبي 4699').length;
    }
    final searchMs = swSearch.elapsedMilliseconds ~/ 3;

    final pMs = patientsMs.toString();
    final dMs = debtsMs.toString();
    final rMs = rollupsMs.toString();
    final sMs = searchMs.toString();
    // ignore: avoid_print
    print('م498 — الحجم ${mb.toStringAsFixed(1)}MB ($pages p × '
        '$pageSize b) · مرضى $pMs مث · ديون $dMs مث · لقطات $rMs مث · '
        'بحث $sMs مث');

    expect(pages, greaterThan(0));
    expect(db.queryFirst('SELECT COUNT(*) c FROM patients')!.values.first,
        kPatients);
    expect(db.queryFirst('SELECT COUNT(*) c FROM patient_index')!.values.first,
        kPatients);
    expect(
        db.queryFirst('SELECT COUNT(*) c FROM debts')!.values.first, kDebts);
    expect(
        db.queryFirst('SELECT COUNT(*) c FROM monthly_rollups')!.values.first,
        kRollupMonths);
    expect(hits, greaterThan(0), reason: 'فهرسُ المرضى يجب أن يجد');
    expect(searchMs, lessThan(1000),
        reason: 'بحثٌ محليٌّ يفوت الثانية على مقياسٍ ناضج');
    expect(bytes, lessThanOrEqualTo(50 * 1024 * 1024),
        reason: 'سقفُ م498: الفهرسُ والديونُ واللقطاتُ ≤ 50MB');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('خطةُ التعافي تُوثّق المساراتِ الجديدة (حارسٌ نصيّ)', () {
    final doc = File('docs/DISASTER_RECOVERY_AR.md').readAsStringSync();
    for (final needle in const [
      'pullHotWindow',
      'fetch_entity_range',
      'search_patients_by_file_code',
      'auditSealedSnapshots',
      'monthly_rollups',
    ]) {
      expect(doc.contains(needle), isTrue,
          reason: 'الدليلُ لا يذكر $needle — مسارُ جلبٍ/كاشٍ بلا توثيق');
    }
  });

  group('حراسةُ سلامةِ اللقطاتِ المختومة (0105)', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;
    late SyncContext ctx;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m498_audit_');
      db = LocalDb.open(p.join(tmp.path, 'd.db'));
      repos = Repositories(db);
      ctx = SyncContext(db: db, repos: repos, transport: FakeSyncServer());
      _seedMonth(repos, '2025-01');
      _seedMonth(repos, '2025-02');
      db.execute('UPDATE records SET _dirty = 0');
    });

    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    test('مطابقةٌ ⇒ سليمة؛ انحرافُ بصمةِ الخادم ⇒ يُكشف', () async {
      final fps = {
        '2025-01': localFingerprint(db, '2025-01'),
        '2025-02': localFingerprint(db, '2025-02'),
      };
      final sealFp = _FpTransport(fps);
      final sealed = await sealMonthsNow(
        ctx,
        months: fps.keys,
        fingerprints: sealFp,
      );
      expect(sealed, 2);
      expect(rollupFor(db, '2025-01'), isNotNull);

      final ok = await auditSealedSnapshots(ctx, fingerprints: _FpTransport(fps));
      expect(ok.available, isTrue);
      expect(ok.checked, 2);
      expect(ok.issues, isEmpty, reason: 'لقطاتٌ لم تُمسّ ⇒ لا إنذار');

      final tampered = {
        for (final e in fps.entries) e.key: e.value
      };
      tampered['2025-01'] = MonthFingerprint(
        month: '2025-01',
        rowCount: fps['2025-01']!.rowCount,
        maxTxid: fps['2025-01']!.maxTxid,
        amountHash: 'tampered',
      );
      final bad =
          await auditSealedSnapshots(ctx, fingerprints: _FpTransport(tampered));
      expect(bad.available, isTrue);
      expect(
        [for (final i in bad.issues) i.kind],
        contains(IntegrityIssueKind.fingerprint),
        reason: 'انحرافُ البصمةِ يجب أن يُكشف مبكراً',
      );
    });

    test('نسخةُ منطقٍ قديمةٌ ⇒ إنذارٌ (اللقطةُ تحتاج إعادةَ ختم)', () async {
      final fp = localFingerprint(db, '2025-01');
      await sealMonthsNow(ctx,
          months: const ['2025-01'], fingerprints: _FpTransport({'2025-01': fp}));
      // تلفٌ محاكى: نسخةُ المنطقِ 99 في الحمولة.
      final row = db.queryFirst(
          "SELECT payload FROM monthly_rollups WHERE month = '2025-01'");
      final map = jsonDecode('${row!['payload']}') as Map<String, Object?>;
      map['logic_version'] = 99;
      db.execute(
        "UPDATE monthly_rollups SET payload = ? WHERE month = '2025-01'",
        [jsonEncode(map)],
      );
      final rep = await auditSealedSnapshots(ctx,
          fingerprints: _FpTransport({'2025-01': fp}));
      expect(
        [for (final i in rep.issues) i.kind],
        contains(IntegrityIssueKind.logicVersion),
      );
    });

    test('عطلُ النقل ⇒ «غير متاح» لا إنذارٌ كاذب', () async {
      final fp = localFingerprint(db, '2025-02');
      await sealMonthsNow(ctx,
          months: const ['2025-02'], fingerprints: _FpTransport({'2025-02': fp}));
      final rep = await auditSealedSnapshots(ctx, fingerprints: _ThrowingFp());
      expect(rep.available, isFalse);
      expect(rep.issues, isEmpty);
    });
  });
}

void _seedMonth(Repositories repos, String month) {
  repos.records.upsertLocal({
    'id': 'm498-r-$month',
    'name': 'مريض م498',
    'clinic': 'الصفوة',
    'date': '$month-15',
    'service': 'كشف',
    'amount': 100,
  });
}

class _FpTransport implements MonthFingerprintsTransport {
  _FpTransport(this.byMonth);

  final Map<String, MonthFingerprint> byMonth;

  @override
  Future<List<Map<String, Object?>>> monthFingerprints(
    String from,
    String to,
  ) async =>
      [
        for (final e in byMonth.entries)
          if (e.key.compareTo(from) >= 0 && e.key.compareTo(to) <= 0)
            {'month': e.key, ...e.value.toMap()}
      ];
}

class _ThrowingFp implements MonthFingerprintsTransport {
  @override
  Future<List<Map<String, Object?>>> monthFingerprints(
    String from,
    String to,
  ) async =>
      throw StateError('الشبكة مقطوعة');
}
