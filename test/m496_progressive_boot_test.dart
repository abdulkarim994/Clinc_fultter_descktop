/// م496 — الدخولُ التدريجيّ: حاجزٌ قصيرٌ (أ) ثم بقيةُ البياناتِ في الخلفية (ب).
///
/// ## القبولُ المنصوصُ (وثيقة «الظهور الفوري»)
///  ١. جهازٌ فارغٌ + خادمٌ ببياناتٍ ثقيلة: الواجهةُ مفتوحةٌ ≤ 3s من نجاح
///     المصادقة (الproxy المقيسُ هنا: وصولُ الإعداداتِ — شرطُ فتحِ البوابة).
///  ٢. مؤشّرُ (ب) يكتملُ بالخلفيةِ بلا تجميدِ أيِّ تفاعل.
///  ٣. انقطاعٌ أثناء (ب) ⇒ (أ) كافٍ للعمل، والتنبيهُ هادئٌ قابلٌ للتجاهل.
///
/// ## ملاحظتا تصميم (انحرافان موثَّقان)
///  • الوثيقةُ قالت «آخر 30 يوماً» للحاجز؛ والعقدُ (0104 ونظيرُه المزيّف)
///    يقصُّ الأفقَ إلى **3..24 شهراً** — فالثابتُ 3 والضابطُ الفعليُّ هو
///    الميزانيةُ الزمنيّة (2.5s). التفصيلُ في رأسِ `hot_window_bootstrap`.
///  • بوابةُ الإقلاعِ لم تُمسّ: هي تفتحُ بوصولِ **الإعدادات** (م472/P0) لا
///    بعلامةِ أ — وهو أسرعُ من انتظارِ أيِّ حاجز. علامتا أ/ب تُغذّيان المؤشّرَ.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart'
    show bootBackfillProvider;
import 'package:dental_clinic_flutter/data/db/local_db.dart' hide Row;
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart'
    show getMetaValue;
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart'
    show syncFlags;
import 'package:dental_clinic_flutter/data/sync/hot_window_bootstrap.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart' show cursorKey;
import 'package:dental_clinic_flutter/data/sync/transport.dart' show WireOp;
import 'package:dental_clinic_flutter/features/shell/sync_progress_chip.dart'
    show BootBackfillChip;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// دفعةٌ واحدةٌ (أسرعُ بكثيرٍ للبياناتِ الثقيلة: كتابةُ سجلِّ ops واحدة).
Future<void> _putAll(
  FakeSyncServer server,
  List<(String entity, String id, Map<String, Object?> payload)> rows,
) async {
  await server.applyChanges([
    for (final r in rows)
      WireOp(
        opId: 'op-${r.$1}-${r.$2}',
        entity: r.$1,
        action: 'upsert',
        row: {'id': r.$2, ...r.$3},
        pushedHlc: 'hlc-1',
      ),
  ]);
}

String _ds(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// خادم «ثقيل»: سنتان من السجلِّ والمرضى + ازدحامُ الشهرِ الأخير + دينٌ قديمٌ
/// + الإعدادات (شرطُ فتحِ البوابة). [bulk] سجلاتٌ إضافيةٌ داخل الأفق القريب
/// (لاختبار الميزانية: كتلةٌ تتجاوز ما تُنجزه أ في ميزانيتها).
Future<void> _seedHeavy(FakeSyncServer server, {int bulk = 0}) async {
  final now = DateTime.now();
  final rows = <(String, String, Map<String, Object?>)>[];
  rows.add((
    'settings',
    'app.config',
    {
      'value': {'center_name': 'مركز ثقيل', 'clinic_count': 1},
    },
  ));
  // v30 — صفُّ خطوةِ الإعداد (تصاعديّ): بدونه لا تكتمل بوابةُ الإقلاع.
  rows.add(('settings', 'cfg:s:setupStep', {'value': 3}));
  for (var i = 2; i < 24; i++) {
    final d = DateTime(now.year, now.month - i, 15);
    rows.add((
      'records',
      'old-$i',
      {'date': _ds(d), 'patient_id': 'pold-$i'},
    ));
    rows.add(('patients', 'pold-$i', {'name': 'قديم $i'}));
  }
  for (var i = 0; i < 40; i++) {
    final d = now.subtract(Duration(days: i));
    rows.add((
      'records',
      'new-$i',
      {'date': _ds(d), 'patient_id': 'pnew-$i'},
    ));
    rows.add(('patients', 'pnew-$i', {'name': 'حديث $i'}));
  }
  for (var k = 0; k < bulk; k++) {
    final d = now.subtract(Duration(days: k % 60));
    rows.add((
      'records',
      'bulk-$k',
      {'date': _ds(d), 'patient_id': 'pnew-${k % 40}'},
    ));
  }
  rows.add((
    'debts',
    'debt-4y',
    {
      'patient_id': 'pat-debt',
      'status': 'open',
      'amount': 100000,
      'date': '2022-06-01',
    },
  ));
  rows.add(('patients', 'pat-debt', {'name': 'مريض الدين'}));
  await _putAll(server, rows);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late LocalDb db;
  late FakeSyncServer server;

  setUp(() {
    syncFlags.resetForTest();
    tmp = Directory.systemTemp.createTempSync('m496_');
    db = LocalDb.open(p.join(tmp.path, 'boot.db'), encryptionKey: 'b' * 64);
    db.setOwnerUid('owner-496');
    server = FakeSyncServer();
  });

  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  SyncContext ctxOf({bool online = true}) => SyncContext(
        db: db,
        repos: Repositories(db),
        transport: server,
        isOnline: () => online,
      );

  group('١ — الحاجزُ (أ) قصيرٌ وكافٍ للعمل', () {
    test('على خادمٍ ثقيل: أ تُكمل بسرعة وعلامتُها تُكتب', () async {
      server.latency = const Duration(milliseconds: 4);
      await _seedHeavy(server);
      final ctx = ctxOf();

      final sw = Stopwatch()..start();
      final n = await runHotWindowBootstrapPhaseA(ctx);
      sw.stop();

      expect(n, greaterThan(0), reason: 'أ دمجت فعلاً');
      expect(sw.elapsed, lessThan(const Duration(seconds: 3)),
          reason: 'قِيس ${sw.elapsedMilliseconds}ms');
      expect('${getMetaValue(db, hotBootAKey) ?? ''}', isNotEmpty);
      // بياناتٌ صغيرةٌ: أتمّت أ الأفقَ كلَّه ⇒ خُتمت (هي ب) بلا كسحٍ ثانٍ.
      expect('${getMetaValue(db, hotBootKey) ?? ''}', isNotEmpty,
          reason: 'إتمامُ الأفقِ داخل الميزانيةِ ختمٌ نهائيٌّ');
      expect('${getMetaValue(db, hotBootResumeAKey) ?? ''}', isEmpty);

      // ما يلزم العملَ اليوميّ حاضرٌ فوراً: الإعداداتُ والسجلاتُ الحديثةُ
      // والدينُ القديم. (صفحةُ السحبِ الأولى تجلبُ مع المرجعيةِ حتى 500 صفٍّ
      // قديمٍ — سقفُ الحاجزِ المعلنُ في رأسِ الوحدة، لا تاريخٌ كامل.)
      final oldCount = (db
              .query("SELECT count(*) c FROM records WHERE id LIKE 'old-%'")
              .first['c'] as num)
          .toInt();
      expect(oldCount, lessThanOrEqualTo(500),
          reason: 'حدُّ صفحةِ السحبِ الأولى (لا كسحَ تاريخ)');
      expect(
        db
            .query("SELECT count(*) c FROM records WHERE id LIKE 'new-%'")
            .first['c'],
        40,
        reason: 'ازدحامُ الشهرِ كاملٌ',
      );
      expect(
        db.query("SELECT 1 FROM debts WHERE id='debt-4y'"),
        isNotEmpty,
        reason: 'الدينُ المفتوحُ مهما كان عمرُه',
      );
      expect(db.query("SELECT 1 FROM settings WHERE id='app.config'"),
          isNotEmpty, reason: 'شرطُ فتحِ البوابة وصل في الحاجز');
    });

    test('ميزانيّةُ الوقت: أ تتوقف وموضعُ استئنافها يُحفظ، ثم ب تكمل', () async {
      // الكتلةُ (~1007 صفّاً في الأفق) = 3 صفحاتِ 500. بتأخير 1.3s لا تسمح
      // الميزانية (2.5s) إلا بصفحتين كاملتين ⇒ أ تُقطع وتُستأنف، وب تكمل.
      server.latency = const Duration(milliseconds: 1300);
      await _seedHeavy(server, bulk: 920);
      final ctx = ctxOf();

      final nA = await runHotWindowBootstrapPhaseA(ctx);
      expect(nA, greaterThan(0), reason: 'دمجت صفحاتٍ قبل نفاد الميزانية');
      expect('${getMetaValue(db, hotBootAKey) ?? ''}', isEmpty,
          reason: 'لم تكتمل ⇒ لا علامة (تُستأنف الدورةَ القادمة)');
      expect('${getMetaValue(db, hotBootResumeAKey) ?? ''}', isNotEmpty,
          reason: 'موضعُ الاستئنافِ محفوظ');

      // ب مستقلةٌ: تكمل من الصفر (idempotent) وتُغلق التمهيد.
      final nB = await runHotWindowBootstrap(ctx, enabled: true);
      expect(nB, greaterThanOrEqualTo(0));
      expect('${getMetaValue(db, hotBootKey) ?? ''}', isNotEmpty);
      expect(
        db
            .query("SELECT count(*) c FROM records WHERE id LIKE 'new-%'")
            .first['c'],
        40,
        reason: 'ب غطّت أفقَ الستةِ أشهر',
      );
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('٢ — ب في الخلفية والواجهةُ لا تنتظرها', () {
    test('من بدء الدورةِ إلى الإعداداتِ ≤ 3s (البوابةُ تفتح)، وب تكتمل بعدها',
        () async {
      server.latency = const Duration(milliseconds: 4);
      await _seedHeavy(server);
      final ctx = ctxOf();
      final engine = SyncEngine(ctx);
      final phases = <String>[];
      engine.statusListeners.add((s) => phases.add(s.phase ?? ''));

      final sw = Stopwatch()..start();
      final cycle = engine.runCycle('m496-boot');
      var settingsAtMs = -1;
      while (sw.elapsed < const Duration(seconds: 6)) {
        // صفُّ الإعدادات المدمجُ محلياً = ما تقرؤه بوابةُ الإقلاع (م31).
        if (db.queryFirst(
                "SELECT 1 FROM settings WHERE id = 'app.config'") !=
            null) {
          settingsAtMs = sw.elapsedMilliseconds;
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await cycle;
      sw.stop();

      expect(settingsAtMs, greaterThanOrEqualTo(0),
          reason: 'الإعداداتُ وصلت (شرطُ فتحِ البوابة)');
      expect(settingsAtMs, lessThan(3000),
          reason: 'قِيس الوصولُ عند ${settingsAtMs}ms');
      expect(phases, contains('backfill'),
          reason: 'ب تُنفَّذ في طورها الخاصّ بعد الدفع');
      expect('${getMetaValue(db, hotBootKey) ?? ''}', isNotEmpty,
          reason: 'ب اكتملت في الدورة');
      expect('${getMetaValue(db, cursorKey) ?? ''}', isNotEmpty,
          reason: 'المؤشّرُ تقدَّم ⇒ السحبُ العاديُّ التالي نظيف');

      // النافذةُ كاملةٌ والدينُ القديمُ حاضر، والقديمُ محصورٌ بسقف الصفحة.
      final oldCount2 = (db
              .query("SELECT count(*) c FROM records WHERE id LIKE 'old-%'")
              .first['c'] as num)
          .toInt();
      expect(oldCount2, lessThanOrEqualTo(500));
      expect(
        db
            .query("SELECT count(*) c FROM records WHERE id LIKE 'new-%'")
            .first['c'],
        40,
      );
      expect(db.query("SELECT 1 FROM debts WHERE id='debt-4y'"), isNotEmpty);
    });

    test('انقطاعٌ أثناء ب: أ كافيةٌ للعمل، والعلامةُ غائبةٌ ثم تكتمل بعد العودة',
        () async {
      // كتلةٌ تتجاوز ميزانيةَ أ (كتأخير الإنتاج) فلا تُختم أ — وإلا فهي ب.
      server.latency = const Duration(milliseconds: 700);
      await _seedHeavy(server, bulk: 1600);
      var online = true;
      final ctx = SyncContext(
        db: db,
        repos: Repositories(db),
        transport: server,
        isOnline: () => online,
      );

      expect(await runHotWindowBootstrapPhaseA(ctx), greaterThan(0));
      expect(db.query("SELECT count(*) c FROM records WHERE id LIKE 'new-%'")
          .first['c'], 40);

      // انقطاعٌ أثناء ب: لا رمي، ولا علامة، والبياناتُ باقية.
      online = false;
      final nB = await runHotWindowBootstrap(ctx, enabled: true);
      expect(nB, 0);
      expect('${getMetaValue(db, hotBootKey) ?? ''}', isEmpty);
      expect(db.query("SELECT count(*) c FROM records WHERE id LIKE 'new-%'")
          .first['c'], 40, reason: 'ما دمجته أ لم يُمسّ');

      // عودةُ الاتصال: ب تكمل وتُغلق.
      online = true;
      expect(await runHotWindowBootstrap(ctx, enabled: true),
          greaterThanOrEqualTo(0));
      expect('${getMetaValue(db, hotBootKey) ?? ''}', isNotEmpty);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('٣ — مؤشّرُ (ب) الهادئ في الهيدر', () {
    testWidgets('يظهر مع التحميل ويختفي عند الاكتمال — وبلا حجب تفاعل',
        (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      var taps = 0;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Row(
                children: [
                  const BootBackfillChip(),
                  ElevatedButton(
                    onPressed: () => taps++,
                    child: const Text('زر'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // خاملٌ افتراضاً: لا يظهر شيء.
      expect(find.byKey(const Key('shell-boot-backfill')), findsNothing);

      container.read(bootBackfillProvider.notifier).state = true;
      await tester.pump();
      expect(find.byKey(const Key('shell-boot-backfill')), findsOneWidget);
      expect(find.text('تُحمَّل بقية البيانات…'), findsOneWidget);

      // لا يحجب: الزرُّ المجاورُ يعمل أثناء ظهوره.
      await tester.tap(find.text('زر'));
      expect(taps, 1);

      container.read(bootBackfillProvider.notifier).state = false;
      await tester.pump();
      expect(find.byKey(const Key('shell-boot-backfill')), findsNothing);
    });
  });
}
