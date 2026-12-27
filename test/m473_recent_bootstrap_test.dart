/// م473-أحدث — **الأشهرُ الأخيرةُ أوّلاً**: التمهيدُ بالحديث قبل استنزاف القديم.
///
/// ## لماذا شرطٌ لا زينة
/// السحبُ أقدمُ-أولاً إجبارياً (خادمٌ + بروتوكولُ مؤشّر)، وقلبُه يفقد صفوفاً.
/// فالتمهيدُ يجلب الأشهرَ الأخيرةَ عبر `fetch_entity_month` ويدمجها بالمسار
/// نفسِه، والسحبُ العاديُّ يُكمل. وهذا الملفُ يثبت أنّ الحديثَ يصل أوّلاً
/// **بلا مساسٍ بالمؤشّر ولا بالاستئناف ولا تكرار** — وأنّ الفشلَ أو الإطفاءَ
/// يُبقي السلوكَ القديمَ حرفياً.
///
/// ## ما يُحرَس
/// 1. الحديثُ (سجلاتٌ · مواعيدُ قادمةٌ · ديونٌ) مدموجٌ قبل أيِّ سحبٍ، والقديمُ
///    غائبٌ بعدُ — والمؤشّرُ ما زال null (لم يُكذَب عليه).
/// 2. استنزافُ السحب بعدَه يُكمل الكلَّ: صفرُ فقدٍ وصفرُ تكرار.
/// 3. الثانيةُ سكوتٌ (الوسمُ)، والناقلُ بلا قناةٍ سكوتٌ، والمفتاحُ المطفأُ
///    سكوتٌ — والفشلُ لا يرمي أبداً.
/// 4. الخطّةُ: الأحدثُ أوّلاً · التفافُ السنةِ · أشهرٌ قادمةٌ للمواعيد فقط.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart' show getMetaValue;
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart'
    show cursorKey, pullOnce;
import 'package:dental_clinic_flutter/data/sync/recent_bootstrap.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart'
    show ApplyAck, PullPage, SyncTransport, WireOp;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'm164_sync_device.dart' show FakeServerBundle;

/// ناقلُ سحبٍ فقط (بلا قناةِ الأشهر) — للشاهد السالب.
class _PullOnly implements SyncTransport {
  _PullOnly(this.inner);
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

Future<void> _pushAll(FakeServerBundle b) async {
  for (var i = 0; i < 200; i++) {
    await b.a.engine.runCycle('push');
    if (b.a.engine.getEngineStatus().pending == 0) break;
  }
  expect(b.a.engine.getEngineStatus().pending, 0,
      reason: 'الدفعُ لم يفرغ — البذرُ ناقص');
}

void _seed(FakeServerBundle b) {
  const old = '2020-01-15';
  // سجلاتٌ: قديمٌ وحديثٌ (شهران أخيران + الحالي).
  b.a.repos.records.upsertLocal(<String, Object?>{
    'id': 'r-old', 'name': 'قديم', 'patient_name': 'قديم', 'clinic': 'A',
    'date': old, 'service': 'كشف', 'amount': 100,
  });
  for (final e in [('r-sep', '2026-09-05'), ('r-oct', '2026-10-02')]) {
    b.a.repos.records.upsertLocal(<String, Object?>{
      'id': e.$1, 'name': 'حديث ${e.$1}', 'patient_name': 'حديث ${e.$1}',
      'clinic': 'A', 'date': e.$2, 'service': 'كشف', 'amount': 100,
    });
  }
  // مواعيدُ: ماضٍ قديمٌ + قادمٌ (شهرٌ لاحق — لا يُجلب بماضٍ وحده).
  b.a.repos.appointments.upsertLocal(<String, Object?>{
    'id': 'a-old', 'name': 'قديم', 'clinic': 'A', 'date': old,
    'service': 'كشف',
  });
  b.a.repos.appointments.upsertLocal(<String, Object?>{
    'id': 'a-dec', 'name': 'قادم', 'clinic': 'A', 'date': '2026-12-20',
    'service': 'تقويم',
  });
  // ديونٌ: قديمٌ وحديثٌ (الخزينةُ الحديثةُ من هنا).
  b.a.repos.debts.upsertLocal(<String, Object?>{
    'id': 'd-old', 'name': 'قديم', 'clinic': 'A', 'date': old,
    'total_amount': 500, 'paid_amount': 0, 'remaining': 500,
  });
  b.a.repos.debts.upsertLocal(<String, Object?>{
    'id': 'd-oct', 'name': 'حديث', 'clinic': 'A', 'date': '2026-10-03',
    'total_amount': 700, 'paid_amount': 100, 'remaining': 600,
  });
}

int _count(LocalDb db, String table, String id) =>
    (db.query('SELECT COUNT(*) c FROM $table WHERE id = ?', [id]).first['c']
            as num)
        .toInt();

void main() {
  group('م473-أحدث/أ — الحديثُ أوّلاً والمؤشّرُ سليم', () {
    test('التمهيدُ يدمج الحديثَ قبل أيِّ سحبٍ، والقديمُ ينتظر دورَه', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      _seed(b);
      await _pushAll(b);

      final n = await runRecentBootstrap(b.b.ctx, now: _now);
      expect(n, greaterThan(0), reason: 'التمهيدُ لم يدمج شيئاً');
      // الحديثُ حاضرٌ والقديمُ غائبٌ بعدُ.
      expect(_count(b.b.db, 'records', 'r-oct'), 1);
      expect(_count(b.b.db, 'records', 'r-sep'), 1);
      expect(_count(b.b.db, 'records', 'r-old'), 0,
          reason: 'القديمُ يجب أن ينتظر السحبَ العاديّ');
      expect(_count(b.b.db, 'appointments', 'a-dec'), 1,
          reason: 'الموعدُ القادمُ (شهرٌ لاحق) يجب أن يسبق');
      expect(_count(b.b.db, 'appointments', 'a-old'), 0);
      expect(_count(b.b.db, 'debts', 'd-oct'), 1);
      expect(_count(b.b.db, 'debts', 'd-old'), 0);
      // 🔴 المؤشّرُ لم يُمسّ (null) — لم نكذب «كلُّ ما دونَه مطبَّق».
      expect(getMetaValue(b.b.db, cursorKey), isNull);
      // والوسمُ مُثبَتٌ بإثباتِ الوصول.
      expect(getMetaValue(b.b.db, recentBootKey), '1');
    });

    test('🔴 السحبُ بعدَه يُكمل الكلَّ: صفرُ فقدٍ وصفرُ تكرار', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      _seed(b);
      await _pushAll(b);
      await runRecentBootstrap(b.b.ctx, now: _now);

      for (var i = 0; i < 20; i++) {
        final r = await pullOnce(b.b.ctx);
        if (!r.hasMore) break;
      }
      for (final t in [
        (table: 'records', ids: ['r-old', 'r-sep', 'r-oct']),
        (table: 'appointments', ids: ['a-old', 'a-dec']),
        (table: 'debts', ids: ['d-old', 'd-oct']),
      ]) {
        for (final id in t.ids) {
          expect(_count(b.b.db, t.table, id), 1,
              reason: 'فُقد $id في ${t.table} أو تكرّر');
        }
      }
      // الثانيةُ سكوتٌ (الوسمُ).
      expect(await runRecentBootstrap(b.b.ctx, now: _now), 0);
    });
  });

  group('م473-أحدث/ب — السكوتُ الآمن', () {
    test('ناقلٌ بلا قناةِ الأشهر ⇒ سكوتٌ بلا وسمٍ ولا رمي', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      _seed(b);
      await _pushAll(b);
      final tmp = Directory.systemTemp.createTempSync('m473_nomonth_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final db = LocalDb.open(p.join(tmp.path, 'd.db'));
      addTearDown(db.close);
      final repos = Repositories(db);
      final ctx = SyncContext(
          db: db, repos: repos, transport: _PullOnly(b.server));
      expect(await runRecentBootstrap(ctx, now: _now), 0);
      expect(getMetaValue(db, recentBootKey), isNull);
      expect(getMetaValue(db, cursorKey), isNull);
    });

    test('مفتاحُ الطوارئ recentFirst=false ⇒ سكوتٌ تامّ', () async {
      expect(recentFirstEnabled(null), isTrue,
          reason: 'جهازٌ جديدٌ بلا إعدادٍ يجب أن يعمل');
      expect(recentFirstEnabled({}), isTrue);
      expect(recentFirstEnabled({'recentFirst': true}), isTrue);
      expect(recentFirstEnabled({'recentFirst': false}), isFalse);
      expect(recentFirstEnabled({'recentFirst': 'نعم'}), isFalse,
          reason: 'نوعٌ غريبٌ إطفاءٌ (عند الشكِّ القديم)');
    });

    test('الخطّةُ: الأحدثُ أوّلاً · التفافُ السنةِ · القادمُ للمواعيد فقط',
        () {
      final plan = recentBootstrapPlan(now: _now);
      expect(plan, isNotEmpty);
      // الأحدثُ أوّلاً: أوّلُ شهرٍ في الخطّة هو الحالي.
      expect(plan.first.$2, '2026-10');
      final months = plan.map((e) => e.$2).toSet();
      expect(months, containsAll(['2026-10', '2026-09']));
      // القادمُ للمواعيد فقط.
      final apptMonths =
          plan.where((e) => e.$1 == 'appointments').map((e) => e.$2).toSet();
      expect(apptMonths,
          containsAll(['2026-09', '2026-10', '2026-11', '2026-12', '2027-01']));
      final recMonths =
          plan.where((e) => e.$1 == 'records').map((e) => e.$2).toSet();
      expect(recMonths, {'2026-10', '2026-09'});
      expect(recMonths.contains('2026-11'), isFalse,
          reason: 'السجلاتُ بلا أشهرٍ قادمة');
      // التفافُ السنة: يناير يطلب ديسمبر الماضي.
      final jan = recentBootstrapPlan(now: DateTime(2026, 1, 5));
      final janMonths = jan.map((e) => e.$2).toSet();
      expect(janMonths, containsAll(['2026-01', '2025-12']));
      expect(janMonths, isNot(contains('2025-11')));
    });

    test('المحرّكُ ينادي التمهيدَ بعد السحب (بنيويّ)', () {
      final live =
          File('lib/data/sync/engine.dart').readAsStringSync();
      expect(live.contains('runRecentBootstrap(ctx)'), isTrue);
      final iBoot = live.indexOf('runRecentBootstrap(ctx)');
      final iPull = live.indexOf('pullOnce(ctx,');
      final iPush = live.indexOf('pushOnce(ctx,', iPull);
      expect(iPull, lessThan(iBoot),
          reason: 'التمهيدُ قبل السحب يؤخّر الإعداداتِ وفتحَ البوابة');
      expect(iBoot, lessThan(iPush),
          reason: 'التمهيدُ بعد الدفع يؤخّر دورةً كاملةً بلا سبب');
    });
  });
}
