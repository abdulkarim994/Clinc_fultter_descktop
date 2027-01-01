/// م474 — **الحداثةُ بالإدخالِ لا بالتاريخ + القديمُ عند الطلب**.
///
/// ## البلاغُ الذي تُغلقه
/// ① «سجلُّ إدخالِ اليوم» لا يكتمل إلا بسحبِ التاريخِ كلِّه، و② مريضٌ قديمٌ
/// أُدخل حديثاً يجب أن يُعامَل حديثاً، و③ سجلاتٌ قديمةٌ جداً لا تُلزَم إلا
/// عند البحث — فلماذا يسحبُ الجهازُ كلَّ القديم؟
///
/// ## ما يُحرَس
/// أ — الذيلُ (`runTailBootstrap` + `pull_tail`): صفٌّ قديمُ التاريخِ حديثُ
/// الإدخالِ يصل **قبل أيِّ سحبٍ** (والتمهيدُ الشهريُّ وحدَه لا يجلبه —
/// الشاهدُ السالبُ الذي يثبت لزومَ الذيل)، والمؤشّرُ null، والشاهدُ (حذفٌ
/// حديثٌ) يُطبَّق ولا يُحيي ميتاً، والثانيةُ سكوتٌ، وبلا قناةٍ/علمٍ/مفتاحٍ
/// سكوتٌ بلا رميٍ ولا وسم.
/// ب — القراءةُ الباردةُ: بحثٌ اسميٌّ عند الغيابِ المحليِّ يدمج ويُبلَّغ،
/// وملفٌّ كاملٌ عند الفتح، وبواباتُهما (طولٌ · علمٌ · شبكةٌ · قناةٌ ·
/// لا-أرقام) سكوتٌ آمن.
/// ج — بنيويٌّ: الذيلُ في المحرّكِ قبل الشهريةِ وبعد السحبِ وقبل الدفع،
/// وملفا الهجرتين يحملان نمطَ 0097 (INVOKER ضمنيٌّ + `auth.uid()` +
/// سحبُ `anon` بالاسم + منحُ `authenticated` وحدَه).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart' show getMetaValue;
import 'package:dental_clinic_flutter/data/sync/engine.dart'
    show SyncEngine;
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart'
    show isHistoryOnOpenEnabled, isTailBootEnabled, syncFlags;
import 'package:dental_clinic_flutter/data/sync/pull.dart' show cursorKey;
import 'package:dental_clinic_flutter/data/sync/recent_bootstrap.dart'
    show
        runRecentBootstrap,
        runTailBootstrap,
        tailBootEnabled,
        tailBootKey;
import 'package:dental_clinic_flutter/data/sync/transport.dart'
    show ApplyAck, PullPage, SyncTransport, WireOp;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'm164_sync_device.dart' show FakeServerBundle;

/// ناقلُ سحبٍ فقط (بلا ذيلٍ ولا قراءةٍ باردة) — للشواهد السالبة.
class _PullOnly474 implements SyncTransport {
  _PullOnly474(this.inner);
  final FakeSyncServer inner;

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) =>
      inner.applyChanges(ops);

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) =>
      inner.pullChanges(
        lower: lower,
        pageTxid: pageTxid,
        pageSeq: pageSeq,
        upto: upto,
        limit: limit,
      );
}

final _now = DateTime(2026, 10, 11);
const _ancientName = 'مريض قديم أُدخل اليوم';

Future<void> _pushAll(FakeServerBundle b) async {
  for (var i = 0; i < 200; i++) {
    await b.a.engine.runCycle('push');
    if (b.a.engine.getEngineStatus().pending == 0) break;
  }
  expect(b.a.engine.getEngineStatus().pending, 0,
      reason: 'الدفعُ لم يفرغ — البذرُ ناقص');
}

/// قديمُ التاريخِ في المخزن، ثم **يُدخَل** صفٌّ قديمُ التاريخِ لاحقاً
/// (txid أحدث) — وهو جوهرُ البلاغ.
Future<void> _seed(FakeServerBundle b) async {
  b.a.repos.records.upsertLocal(<String, Object?>{
    'id': 'r-old', 'name': 'قديم', 'patient_name': 'قديم', 'clinic': 'A',
    'date': '2020-01-15', 'service': 'كشف', 'amount': 100,
  });
  b.a.repos.records.upsertLocal(<String, Object?>{
    'id': 'r-oct', 'name': 'حديث', 'patient_name': 'حديث', 'clinic': 'A',
    'date': '2026-10-02', 'service': 'كشف', 'amount': 100,
  });
  await _pushAll(b);
  // الإدخالُ المتأخّرُ لتاريخٍ قديم — txid الأحدث في الحساب.
  b.a.repos.records.upsertLocal(<String, Object?>{
    'id': 'r-ancient-new', 'name': _ancientName, 'patient_name': _ancientName,
    'clinic': 'A', 'date': '2020-05-05', 'service': 'كشف', 'amount': 100,
  });
  await _pushAll(b);
}

int _count(LocalDb db, String table, String id) =>
    (db.query('SELECT COUNT(*) c FROM $table WHERE id = ?', [id]).first['c']
            as num)
        .toInt();

int _liveCount(LocalDb db, String table, String id) => (db
        .query('SELECT COUNT(*) c FROM $table WHERE id = ? AND _deleted = 0',
            [id])
        .first['c'] as num)
    .toInt();

void main() {
  group('م474/أ — الذيلُ: الحداثةُ بالإدخال', () {
    test('قديمُ التاريخِ حديثُ الإدخالِ يصل قبل أيِّ سحبٍ، والمؤشّرُ سليم',
        () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      syncFlags.tailBoot = true;
      await _seed(b);

      // الشهريةُ وحدَها لا تجلبه — الشاهدُ السالبُ الذي يثبت لزومَ الذيل:
      // تاريخُه 2020-05 خارج نافذةِ الأشهرِ الأخيرة.
      final rb = await runRecentBootstrap(b.b.ctx, now: _now);
      expect(_count(b.b.db, 'records', 'r-oct'), 1,
          reason: 'الشهريةُ يجب أن تجلب حديثَ التاريخ');
      expect(_count(b.b.db, 'records', 'r-ancient-new'), 0,
          reason: 'الشهريةُ (تاريخُ السجلّ) لا ترى حديثَ الإدخال');
      expect(rb, greaterThan(0));

      // الذيلُ يجلبه — ولو تاريخُه 2020.
      final tb = await runTailBootstrap(b.b.ctx);
      expect(tb, greaterThan(0), reason: 'الذيلُ لم يدمج شيئاً');
      expect(_count(b.b.db, 'records', 'r-ancient-new'), 1,
          reason: 'حديثُ الإدخالِ يجب أن يسبق — ولو تاريخُه قديماً');
      // 🔴 المؤشّرُ لم يُمسّ (null) — لم نكذب «كلُّ ما دونَه مطبَّق».
      expect(getMetaValue(b.b.db, cursorKey), isNull);
      expect(getMetaValue(b.b.db, tailBootKey), '1');
      // والثانيةُ سكوتٌ (الوسمُ).
      expect(await runTailBootstrap(b.b.ctx), 0);
    });

    test('🔴 حذفٌ حديثٌ لصفٍّ قديمٍ يُطبَّق بالذيل ولا يُحيي ميتاً', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      syncFlags.tailBoot = true;
      await _seed(b);
      // أوّلاً يصل الصفُّ بالذيل.
      expect(await runTailBootstrap(b.b.ctx), greaterThan(0));
      expect(_liveCount(b.b.db, 'records', 'r-ancient-new'), 1);
      // ثم يُحذَف على الجهاز الأوّل (txid أحدث) ويُدفَع.
      b.a.repos.records.delete('r-ancient-new');
      await _pushAll(b);
      // جهازٌ ثالثٌ نظيفٌ ينال الذيلَ: الصفُّ والشاهدُ معاً.
      final tmp = Directory.systemTemp.createTempSync('m474_tomb_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final db = LocalDb.open(p.join(tmp.path, 'd.db'));
      addTearDown(db.close);
      final repos = Repositories(db);
      final ctx =
          SyncContext(db: db, repos: repos, transport: b.server);
      expect(await runTailBootstrap(ctx), greaterThan(0));
      expect(_liveCount(db, 'records', 'r-ancient-new'), 0,
          reason: 'الشاهدُ الحديثُ يجب أن يطبَّق — لا إحياءَ لميت');
    });

    test('بلا قناةِ الذيلِ ⇒ سكوتٌ بلا وسمٍ ولا رمي', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      syncFlags.tailBoot = true;
      await _seed(b);
      final tmp = Directory.systemTemp.createTempSync('m474_notail_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final db = LocalDb.open(p.join(tmp.path, 'd.db'));
      addTearDown(db.close);
      final repos = Repositories(db);
      final ctx =
          SyncContext(db: db, repos: repos, transport: _PullOnly474(b.server));
      expect(await runTailBootstrap(ctx), 0);
      expect(getMetaValue(db, tailBootKey), isNull);
      expect(getMetaValue(db, cursorKey), isNull);
    });

    test('العلمُ مطفأٌ (الافتراضيُّ في الاختبارات) ⇒ سكوتٌ تامّ', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      // resetForTest أطفأه — لا نشعله: هذا هو مخرجُ الطوارئ.
      expect(isTailBootEnabled(), isFalse);
      await _seed(b);
      expect(await runTailBootstrap(b.b.ctx), 0);
      expect(getMetaValue(b.b.db, tailBootKey), isNull);
    });

    test('مفتاحُ الطوارئ tailBoot=false ⇒ سكوتٌ تامّ', () {
      expect(tailBootEnabled(null), isTrue,
          reason: 'جهازٌ جديدٌ بلا إعدادٍ يجب أن يعمل');
      expect(tailBootEnabled({}), isTrue);
      expect(tailBootEnabled({'tailBoot': true}), isTrue);
      expect(tailBootEnabled({'tailBoot': false}), isFalse);
      expect(tailBootEnabled({'tailBoot': 'نعم'}), isFalse,
          reason: 'نوعٌ غريبٌ إطفاءٌ (عند الشكِّ القديم)');
    });

    test('المحرّكُ: الذيلُ بعد السحبِ وقبل الشهريةِ والدفع (بنيويّ)', () {
      final live = File('lib/data/sync/engine.dart').readAsStringSync();
      expect(live.contains('runTailBootstrap(ctx)'), isTrue);
      final iTail = live.indexOf('runTailBootstrap(ctx)');
      final iPull = live.indexOf('pullOnce(ctx,');
      final iMonth = live.indexOf('runRecentBootstrap(ctx)');
      // The serialized sender also serves the independent urgent booking lane.
      final iPush = live.indexOf('await _send(requestTimeout:', iPull);
      expect(live, contains('_sending = pushOnce(ctx, requestTimeout:'));
      for (final index in [iPull, iTail, iMonth, iPush]) {
        expect(index, isNonNegative);
      }
      expect(iPull, lessThan(iTail),
          reason: 'الذيلُ قبل السحب يؤخّر الإعداداتِ وفتحَ البوابة');
      expect(iTail, lessThan(iMonth),
          reason: 'الذيلُ (إدخالُ اليوم) أهمُّ من الأشهرِ فيجب أن يسبقها');
      expect(iMonth, lessThan(iPush));
    });
  });

  group('م474/ب — القديمُ عند الطلب', () {
    Future<void> seedAncient(FakeServerBundle b) async {
      b.a.repos.patients.upsertLocal(<String, Object?>{
        'id': 'أنس القديم',
        'name': 'أنس القديم',
        'patient_id': 'أنس القديم',
        'phone': '0910000000',
      });
      b.a.repos.records.upsertLocal(<String, Object?>{
        'id': 'rh-1', 'name': 'أنس القديم', 'patient_name': 'أنس القديم',
        'patient_id': 'أنس القديم', 'clinic': 'A', 'date': '2019-03-03',
        'service': 'حشو', 'amount': 200,
      });
      b.a.repos.debts.upsertLocal(<String, Object?>{
        'id': 'dh-1', 'name': 'أنس القديم', 'patient_name': 'أنس القديم',
        'patient_id': 'أنس القديم', 'clinic': 'A', 'date': '2019-03-03',
        'total_amount': 200, 'paid_amount': 0, 'remaining': 200,
      });
      await _pushAll(b);
    }

    test('بحثٌ اسميٌّ باردٌ يجد القديمَ ويدمجُه ويُبلَّغ الإسقاط', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      syncFlags.coldNameSearch = true;
      await seedAncient(b);
      expect(_count(b.b.db, 'patients', 'أنس القديم'), 0,
          reason: 'الشرطُ المسبق: غيابٌ محليٌّ تامّ');

      var notified = 0;
      b.b.engine.projectionListeners.add((_) => notified++);
      final found = await b.b.engine.searchColdPatientsNow('أنس');
      expect(found.map((r) => r['id']), contains('أنس القديم'));
      expect(_count(b.b.db, 'patients', 'أنس القديم'), 1,
          reason: 'الباردُ يجب أن يُدمَج في القاعدة (فيُفتَح ملفُّه)');
      expect(notified, greaterThan(0),
          reason: 'بلا إبلاغٍ لا تُعاد القراءةُ ولا يظهر في القائمة');
    });

    test('بواباتُ البحثِ البارد: قصيرٌ · علمٌ مطفأٌ · بلا قناةٍ ⇒ فراغ',
        () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      syncFlags.coldNameSearch = true;
      await seedAncient(b);
      // استعلامٌ من حرفٍ واحدٍ (يُهدَر عليه نداءٌ يطابق الآلاف).
      expect(await b.b.engine.searchColdPatientsNow('أ'), isEmpty);
      // العلمُ مطفأٌ.
      syncFlags.coldNameSearch = false;
      expect(await b.b.engine.searchColdPatientsNow('أنس'), isEmpty);
      expect(_count(b.b.db, 'patients', 'أنس القديم'), 0);
      // بلا قناةٍ (محرّكٌ مؤقّتٌ على ناقلِ سحبٍ فقط) ⇒ فراغٌ بلا دمجٍ.
      syncFlags.coldNameSearch = true;
      final tmp = Directory.systemTemp.createTempSync('m474_nocold_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final db = LocalDb.open(p.join(tmp.path, 'd.db'));
      addTearDown(db.close);
      final repos = Repositories(db);
      final ctxNoCold = SyncContext(
          db: db, repos: repos, transport: _PullOnly474(b.server));
      final engineNoCold = b.b.engine;
      // الدالّةُ تقرأ `ctx.transport` للمحرّكِ نفسِه — ولاختبارِ البوابةِ
      // نبني محرّكاً مؤقّتاً على السياقِ بلا قناة (مباشرٌ بلا دورة).
      final probe = SyncEngine(ctxNoCold);
      expect(await probe.searchColdPatientsNow('أنس'), isEmpty);
      expect(_count(db, 'patients', 'أنس القديم'), 0);
      expect(engineNoCold, isNotNull);
    });

    test('ملفٌّ كاملٌ عند الفتح: سجلاتُه وديونُه القديمةُ تُدمَج', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      syncFlags.historyOnOpen = true;
      expect(isHistoryOnOpenEnabled(), isTrue);
      await seedAncient(b);
      final n = await b.b.engine.fetchPatientHistoryNow(
          key: 'أنس القديم', name: 'أنس القديم');
      expect(n, greaterThan(0));
      expect(_count(b.b.db, 'patients', 'أنس القديم'), 1);
      expect(_count(b.b.db, 'records', 'rh-1'), 1,
          reason: 'سجلُّ 2019 يجب أن يظهر في الملفِّ بلا سحبِ التاريخ');
      expect(_count(b.b.db, 'debts', 'dh-1'), 1);
      // مريضٌ آخرُ لا يُجتَلَب معه.
      expect(_count(b.b.db, 'records', 'r-old'), 0);
      // فارغٌ ⇒ صفرٌ بلا نداء.
      expect(await b.b.engine.fetchPatientHistoryNow(), 0);
      // العلمُ مطفأٌ ⇒ صفر.
      syncFlags.historyOnOpen = false;
      expect(
          await b.b.engine.fetchPatientHistoryNow(
              key: 'أنس القديم', name: 'أنس القديم'),
          0);
    });

    test('المستودعُ: الباردُ عند الغيابِ التامِّ فقط، والمحليُّ يفوز',
        () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      syncFlags.coldNameSearch = true;
      final repos = b.b.repos;
      var calls = 0;
      repos.patients.coldNameSearch = (q) async {
        calls++;
        return [
          <String, Object?>{'id': 'x', 'name': 'س'},
          <String, Object?>{'id': 'محلي', 'name': 'باردٌ مغلوب'},
        ];
      };
      repos.patients.isOnline = () => true;
      // غيابٌ تامٌّ ⇒ يُسأَل الخادمُ (الخطّاف).
      final withCold = await repos.patients.searchColdByName('سما', const []);
      expect(calls, 1);
      expect(withCold.map((r) => r['id']), contains('x'));
      // محليٌّ حاضرٌ ⇒ لا سؤالَ (ولو ناقصاً — التضييقُ اللاحقُ محليٌّ).
      calls = 0;
      final localOnly = await repos.patients.searchColdByName('سما', [
        <String, Object?>{'id': 'محلي', 'name': 'محليٌّ يفوز'},
      ]);
      expect(calls, 0, reason: 'ما دام المحليُّ يجد فلا سؤالَ للخادم');
      expect(localOnly.single['name'], 'محليٌّ يفوز');
      // أوفلاين ⇒ سكوت.
      repos.patients.isOnline = () => false;
      expect(await repos.patients.searchColdByName('س', const []), isEmpty);
      expect(calls, 0);
      // قصيرٌ ⇒ سكوت. أرقامٌ ⇒ سكوت (لها مسلكُها).
      repos.patients.isOnline = () => true;
      expect(await repos.patients.searchColdByName('سما', const []), isNotEmpty);
      expect(await repos.patients.searchColdByName('أ', const []), isEmpty); // حرفٌ واحد
      expect(
          await repos.patients.searchColdByName('0910000', const []), isEmpty,
          reason: 'سلسلةُ أرقامٍ تُترَك لمسلكِ الهاتفِ لا للبحثِ الاسميّ');
    });
  });

  group('م474/ج — الهجرتان بنمط 0097', () {
    test('0099/0100: عزلٌ ومنحٌ كـ0097 حرفياً', () {
      final tail =
          File('supabase/migrations/0099_pull_tail.sql').readAsStringSync();
      final cold =
          File('supabase/migrations/0100_cold_patient_read.sql').readAsStringSync();
      for (final live in [tail, cold]) {
        expect(live.contains('user_id = auth.uid()'), isTrue,
            reason: 'فلترُ العزلِ الصريحُ (حزامٌ وحمّالةٌ فوق RLS)');
        expect(live.contains('from anon'), isTrue,
            reason: 'سحبُ anon بالاسم (درسُ 0097 المقيس)');
        expect(
            live.contains('grant execute') &&
                live.contains('to authenticated'),
            isTrue);
        expect(live.contains('function public.pull_changes'), isFalse,
            reason: 'لا مساسَ بآلةِ المؤشّر');
        expect(live.contains('function public.apply_changes'), isFalse,
            reason: 'لا مساسَ بأيِّ مسارِ كتابة');
      }
      expect(tail.contains('order by txid desc'), isTrue,
          reason: 'الذيلُ تنازليٌّ — هذا جوهرُه');
      expect(cold.contains('search_patients_by_name'), isTrue);
      expect(cold.contains('fetch_patient_history'), isTrue);
      expect(cold.contains("escape '\\'"), isTrue,
          reason: 'تنظيفُ محارفِ LIKE داخلَ الدالّة');
    });
  });
}
