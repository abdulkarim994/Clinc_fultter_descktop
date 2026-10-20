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
import 'package:dental_clinic_flutter/data/sync/db_sync.dart' show getMetaValue;
import 'package:dental_clinic_flutter/data/sync/fake_server.dart'
    show FakeSyncServer;
import 'package:dental_clinic_flutter/data/sync/integrity_audit.dart';
import 'package:dental_clinic_flutter/data/sync/tier_lifecycle.dart'
    show evictFetched;
import 'package:dental_clinic_flutter/features/finance/debts_filters.dart'
    show debtAgeDays, debtAgeLabel;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'helpers/fake_sync_server.dart' show SrvRow;
import 'm164_sync_device.dart' show FakeServerBundle;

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

    test('الحراسةُ الدورية: بوابةُ اليومِ ونتيجةٌ في sync_meta وإنذارُ الانحراف',
        () async {
      final fps = {
        '2025-01': localFingerprint(db, '2025-01'),
        '2025-02': localFingerprint(db, '2025-02'),
      };
      await sealMonthsNow(ctx, months: fps.keys, fingerprints: _FpTransport(fps));

      final t = DateTime(2026, 10, 20, 10);
      final first = await maybeAuditIntegrity(ctx,
          fingerprints: _FpTransport(fps), now: t);
      expect(first, isNotNull);
      expect(first!.ok, isTrue);
      expect(getMetaValue(db, integrityAuditLastKey), '${t.millisecondsSinceEpoch}');
      expect(getMetaValue(db, integrityAuditIssuesKey), '');

      final again = await maybeAuditIntegrity(ctx,
          fingerprints: _FpTransport(fps),
          now: t.add(const Duration(hours: 23)));
      expect(again, isNull, reason: 'بوابةُ اليومِ تمنع فحصاً ثانياً');

      final tampered = {
        for (final e in fps.entries) e.key: e.value,
      };
      final bad = fps['2025-01']!;
      tampered['2025-01'] = MonthFingerprint(
        month: '2025-01',
        rowCount: bad.rowCount,
        maxTxid: bad.maxTxid,
        amountHash: 'tampered',
      );
      final third = await maybeAuditIntegrity(ctx,
          fingerprints: _FpTransport(tampered),
          now: t.add(const Duration(days: 1, minutes: 1)));
      expect(third, isNotNull);
      expect(third!.issues, isNotEmpty);
      expect(getMetaValue(db, integrityAuditIssuesKey), contains('fingerprint'));
    });

    test('الجدولةُ موصولةٌ بدورةِ الإخلاءِ (حارسُ مصدر)', () {
      final src = File('lib/data/sync/auto_evictor.dart').readAsStringSync();
      expect(src.contains('maybeAuditIntegrity'), isTrue,
          reason: 'الحراسةُ بلا جدولةٍ تبقى دالةً نائمة');
    });
  });

  group('هجرات 0106/0107 — عقدٌ يُجرَّب على المزيّف (لا تطبيقَ حيّاً)', () {
    test('0106: الجلبُ بنطاقٍ محصورٌ بالمستخدمِ والكياناتِ وسقفٍ صريح', () {
      final sql =
          File('supabase/migrations/0106_fetch_entity_range.sql').readAsStringSync();
      for (final needle in const [
        'create or replace function public.fetch_entity_range(',
        'security invoker',
        'auth.uid()',
        "p_entity in ('records', 'prosthetics', 'expenses', 'debts', 'appointments')",
        'p_after_date is null',
        'least(coalesce(p_limit, 1000), 2000)',
      ]) {
        expect(sql.contains(needle), isTrue, reason: '0106 تفقد: $needle');
      }
      final fake =
          File('lib/data/sync/fake_server.dart').readAsStringSync();
      for (final e in const [
        "'records'",
        "'prosthetics'",
        "'expenses'",
        "'debts'",
        "'appointments'",
      ]) {
        expect(fake.contains(e), isTrue,
            reason: 'المزيّفُ لا يطابق قائمة 0106: $e');
      }
    });

    test('0107: البحثُ الموحّد يطبّع الاسم/الهاتف ويحترم RLS والسقف', () {
      final sql = File(
              'supabase/migrations/0107_unified_patient_search.sql')
          .readAsStringSync();
      for (final needle in const [
        'create or replace function public.norm_name(',
        'create or replace function public.search_patients_paged(',
        'auth.uid()',
        'public.norm_phone(p_q)',
        'least(coalesce(p_limit, 25), 50)',
      ]) {
        expect(sql.contains(needle), isTrue, reason: '0107 تفقد: $needle');
      }
      final client =
          File('lib/data/sync/server_search.dart').readAsStringSync();
      expect(client.contains('searchPatientsPaged'), isTrue);
    });
  });

  group('م498 (r4-2/r4-6) — كاشُ النطاق و«جلب المزيد»', () {
    test('صفوفُ النطاقِ تُوسم طبقة 2 وتُخلى بعد TTL؛ والديونُ الدائمةُ تبقى',
        () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      for (var i = 0; i < 3; i++) {
        _seedSrv(b.server, 'records', 'k$i', '2024-03-0${i + 1}', {
          'name': 'مريض كاش',
          'service': 'كشف',
          'amount': 100,
        });
      }
      _seedSrv(b.server, 'debts', 'kd1', '2024-03-05', {
        'name': 'مدين كاش',
        'phone': '0910000011',
        'clinic': 'الصفوة',
        'status': 'paid',
        'total_amount': 300,
        'paid_amount': 300,
        'remaining': 0,
      });

      final r = await b.a.engine.fetchRangePage(
          entity: 'records', from: '2024-01-01', to: '2024-12-31');
      expect(r.merged, 3);
      expect(r.hasMore, isFalse);
      final tiers = b.a.db.query(
          "SELECT id, _tier, _tier_at FROM records "
          "WHERE id IN ('k0','k1','k2') ORDER BY id");
      expect(tiers.length, 3);
      for (final row in tiers) {
        expect(row['_tier'], 2, reason: 'جلبُ النطاقِ كاشٌ لا صفٌّ ساخن');
        expect(row['_tier_at'], isNotNull);
      }

      final now = DateTime.now();
      expect(evictFetched(b.a.db, enabled: true, now: now.add(const Duration(days: 1))), 0);
      expect(
          b.a.db.query("SELECT COUNT(*) c FROM records WHERE id LIKE 'k%'").first['c'],
          3,
          reason: 'TTL 7 أيامٍ لم ينقضِ بعد');
      expect(evictFetched(b.a.db, enabled: true, now: now.add(const Duration(days: 8))), 3);
      expect(
          b.a.db.query("SELECT COUNT(*) c FROM records WHERE id LIKE 'k%'").first['c'],
          0);

      final rd = await b.a.engine.fetchRangePage(
          entity: 'debts', from: '2024-01-01', to: '2024-12-31');
      expect(rd.merged, 1);
      expect(b.a.repos.debts.getAll(), isNotEmpty);
      evictFetched(b.a.db, enabled: true, now: now.add(const Duration(days: 60)));
      expect(b.a.repos.debts.getAll(), isNotEmpty,
          reason: 'الديونُ قرارُ مالكٍ: لا تُخلى ولو بعد TTL');
    });

    test('LRU: سقفُ كاشِ النطاقِ يقصّ الأقدمَ بعد قصِّ TTL', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      for (var i = 0; i < 3; i++) {
        _seedSrv(b.server, 'records', 'l$i', '2024-04-0${i + 1}', {
          'name': 'مريض LRU',
          'service': 'كشف',
          'amount': 50,
        });
      }
      final r = await b.a.engine.fetchRangePage(
          entity: 'records', from: '2024-01-01', to: '2024-12-31');
      expect(r.merged, 3);

      final removed = evictFetched(
        b.a.db,
        enabled: true,
        cfg: const {'sync.hot_window.range_cache_max': 2},
      );
      expect(removed, 1, reason: 'سقفٌ 2 ⇒ يُحذف الأقدمُ واحداً');
      final left = b.a.db
          .query("SELECT id FROM records WHERE id LIKE 'l%' ORDER BY id")
          .map((e) => '${e['id']}')
          .toList();
      expect(left, ['l1', 'l2'],
          reason: 'الأقدم (l0) يُحذف أولاً والحدّ لا يُتجاوز');
    });

    test('«جلب المزيد»: يكمل من موضعِ الاستئناف بلا تكرارٍ ولا فجوة', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      for (var i = 0; i < 1200; i++) {
        final id = 'p${i.toString().padLeft(4, '0')}';
        _seedSrv(b.server, 'records', id, '2024-05-01', {
          'name': 'مريض $i',
          'service': 'كشف',
          'amount': 10,
        });
      }
      final first = await b.a.engine.fetchRangePage(
        entity: 'records',
        from: '2024-01-01',
        to: '2024-12-31',
        pageLimit: 500,
        maxPages: 1,
      );
      expect(first.merged, 500);
      expect(first.hasMore, isTrue);
      expect(first.afterId, 'p0499');

      final second = await b.a.engine.fetchRangePage(
        entity: 'records',
        from: '2024-01-01',
        to: '2024-12-31',
        pageLimit: 500,
        maxPages: 1,
        afterDate: first.afterDate,
        afterId: first.afterId,
      );
      expect(second.merged, 500);
      expect(second.hasMore, isTrue);
      expect(second.afterId, 'p0999');

      final third = await b.a.engine.fetchRangePage(
        entity: 'records',
        from: '2024-01-01',
        to: '2024-12-31',
        pageLimit: 500,
        maxPages: 1,
        afterDate: second.afterDate,
        afterId: second.afterId,
      );
      expect(third.merged, 200);
      expect(third.hasMore, isFalse);
      expect(third.afterId, isNull);

      final live = b.a.db
          .query("SELECT COUNT(DISTINCT id) c FROM records WHERE id LIKE 'p%'")
          .first['c'];
      expect(live, 1200, reason: 'الاستئنافُ بلا تكرارٍ ولا فجوة');
    });

    test('الواجهتان تعرضان «المزيد» وعمودَ العمر (حارسُ مفاتيح)', () {
      final debts =
          File('lib/features/finance/debts_filters.dart').readAsStringSync();
      final st =
          File('lib/features/finance/statement_section.dart').readAsStringSync();
      expect(debts.contains('debts-range-fetch-more'), isTrue);
      expect(st.contains('st-cloud-more'), isTrue);
      for (final f in const [
        'lib/features/finance/debts_section.dart',
        'lib/features/desktop/screens/debts_desktop.dart',
      ]) {
        expect(File(f).readAsStringSync().contains("h('العمر'"), isTrue,
            reason: 'عمود العمر غائبٌ من $f');
      }
    });

    test('عمرُ الدين: أيامٌ صحيحةٌ وحدودٌ واضحة', () {
      final now = DateTime(2026, 10, 20);
      expect(debtAgeDays('2026-10-20', now: now), 0);
      expect(debtAgeLabel('2026-10-20', now: now), 'اليوم');
      expect(debtAgeDays('2026-10-19', now: now), 1);
      expect(debtAgeLabel('2026-10-19', now: now), '1 يوم');
      expect(debtAgeDays('2024-10-20', now: now), 730);
      expect(debtAgeDays('2026-10-21', now: now), isNull,
          reason: 'تاريخٌ مستقبليٌّ لا عمرَ سالب');
      expect(debtAgeLabel('غير تاريخ', now: now), '—');
    });
  });
}

var _srvN = 0;

void _seedSrv(
  FakeSyncServer s,
  String entity,
  String id,
  String date,
  Map<String, Object?> extra,
) {
  s.rows.putIfAbsent(entity, () => {})[id] = SrvRow(
    payload: {'id': id, 'date': date, 'clinic_id': 'c1', ...extra},
    hlc: '100:0:${_srvN++}',
    deleted: false,
    clinicId: 'c1',
    serverSeq: _srvN++,
    txid: _srvN++,
  );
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
