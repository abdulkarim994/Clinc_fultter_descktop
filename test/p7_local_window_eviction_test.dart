/// P7 — **النافذةُ المحلية الآمنة** (6 أشهر): شواهدُ كلِّ قاعدة «لا يُحذف أبداً»،
/// والمفتاحُ من مسار الإعدادات الحقيقي، ولا إخلاءَ قبل مزامنةٍ مكتملة، وفهرسُ
/// الإخلاء (`clinical.evicted.v1`) يُكتب في معاملة الحذف ويتيح الإرجاع الكامل،
/// والمالُ للشهر الساخن ثابتٌ حتى القرش.
///
/// ## منهجُ الشواهد السالبة
/// كلُّ صفٍّ «محميّ» هنا **مؤهَّلٌ لولا حارسُه وحده**: نظيفٌ، يملكه الخادم
/// (`server_seq`)، تاريخُه بارد، ولنفس المريض صفٌّ أحدثُ (فلا يحميه حرسُ البقاء).
/// وفي الجولة نفسِها **يُخلى** صفٌّ عاديٌّ بارد (ضابطٌ موجب) — فبقاءُ المحميّ
/// دليلٌ على الحارس لا على أنّ الإخلاءَ لم يعمل.
///
/// «اليوم» ثابتٌ (`_now`) فلا حساسيةَ لانقلاب اليوم أو الشهر: النافذةُ 6 أشهر ⇒
/// بدايتُها 2026-04-01.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart' show setMetaJson,getMetaValue,setMetaValue;
import 'package:dental_clinic_flutter/data/sync/cold_history_cache.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart'
    show archiveHorizonKey;
import 'package:dental_clinic_flutter/data/sync/push.dart' show quarantineKey;
import 'package:dental_clinic_flutter/data/sync/space_maintenance.dart';
import 'package:dental_clinic_flutter/data/sync/tier_lifecycle.dart'
    show localEvictEnabled;
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'm164_sync_device.dart' show FakeServerBundle;

final DateTime _now = DateTime(2026, 10, 15, 12);

/// سجلٌّ عبر مسار الكتابة الحقيقيّ، ثم يُضبط نظيفاً ومملوكاً للخادم.
void _rec(
  Repositories r, {
  required String id,
  String name = 'مريض',
  String phone = '0910000001',
  String clinic = 'ع',
  String date = '2025-12-10',
  num amount = 100,
  String payment = 'كاش',
  int activity = 1,
  int dirty = 0,
  int? serverSeq = 1,
  Map<String, Object?> extra = const {},
}) {
  r.records.upsertLocal({
    'id': id,
    'name': name,
    'patient_name': name,
    'phone': phone,
    'clinic': clinic,
    'date': date,
    'service': 'كشف',
    'amount': amount,
    'payment': payment,
    'isDebt': 0,
    'isPros': 0,
    'isDebtPayment': 0,
    '_activityAt': activity,
    ...extra,
  });
  r.records.db.db.execute(
    'UPDATE records SET _dirty = ?, server_seq = ? WHERE id = ?',
    [dirty, serverSeq, id],
  );
}

bool _has(LocalDb db, String table, String id) => db
    .query('SELECT 1 FROM $table WHERE id = ? AND _deleted = 0', [id])
    .isNotEmpty;

int _count(LocalDb db, String table) =>
    (db.query('SELECT COUNT(*) c FROM $table WHERE _deleted = 0').first['c']
            as num)
        .toInt();

void _setFlag(Repositories r, Object? v) => r.settings.set(
    'app.config', {...r.settings.assembledConfig(), 'localEvict': v});

/// قناةٌ تُرجع كلَّ شهرٍ فارغاً (لا إثباتَ للرجوع).
class _EmptyMonths implements MonthFetchTransport {
  @override
  Future<List<PullRow>> fetchEntityMonth(String entity, String month,
          {int limit = 5000}) async =>
      const <PullRow>[];
}

/// قناةٌ معطوبة (شبكةٌ ساقطة).
class _DeadMonths implements MonthFetchTransport {
  @override
  Future<List<PullRow>> fetchEntityMonth(String entity, String month,
      {int limit = 5000}) async =>
      throw Exception('network down');
}

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;
  late SyncContext ctx;
  var online = true;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('p7_evict_');
    db = LocalDb.open(p.join(tmp.path, 'd.db'));
    repos = Repositories(db);
    online = true;
    ctx = SyncContext(
      db: db,
      repos: repos,
      transport: FakeSyncServer(),
      isOnline: () => online,
    );
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  Future<EvictReport> run({bool synced = true, bool idle = true}) =>
      evictLocalWindow(ctx,
          syncedThisSession: synced, engineIdle: () => idle, now: _now);

  group('الإعداد — النافذة والمفتاح', () {
    test('localWindowMonths: افتراضي 6 · أدنى 3 · غيرُ الصالح ⇒ 6', () {
      expect(localWindowMonths(null), 6);
      expect(localWindowMonths({}), 6);
      expect(localWindowMonths({'localWindowMonths': 'x'}), 6);
      expect(localWindowMonths({'localWindowMonths': 1}), 3);
      expect(localWindowMonths({'localWindowMonths': 12}), 12);
      expect(localWindowCutoff(DateTime(2026, 10, 15), 6), '2026-04-01');
      expect(localWindowCutoff(DateTime(2026, 2, 1), 6), '2025-08-01');
    });

    test('المفتاحُ مطفأٌ افتراضياً (الغيابُ إطفاء) — لا حذف', () async {
      _rec(repos, id: 'anchor', date: '2026-03-20', activity: 99);
      _rec(repos, id: 'c1');
      expect(localEvictEnabled(repos.settings.assembledConfig()), isFalse);
      final rep = await run();
      expect(rep.stopped, 'disabled');
      expect(_has(db, 'records', 'c1'), isTrue);
    });

    test('🔴 المفتاحُ من مسار الإعدادات الحقيقي: true يُخلي · false يُطفئ (سالب)',
        () async {
      _rec(repos, id: 'anchor', date: '2026-03-20', activity: 99);
      _rec(repos, id: 'c1');
      _rec(repos, id: 'c2', date: '2025-11-10');

      setMetaValue(db,'cold_hist.synthetic','proof');
      setMetaValue(db,'sync.unrelated','keep');
      // false صريحةٌ مكتوبةٌ عبر `settings.set` ⇒ مقروءةٌ من `assembledConfig`.
      _setFlag(repos, false);
      expect(repos.settings.assembledConfig()['localEvict'], isFalse);
      final off = await run();
      expect(off.stopped, 'disabled');
      expect(off.freed, 0);
      expect(getMetaValue(db,'cold_hist.synthetic'),'proof');
      expect(coldHistoryEvictionGeneration(db),0);
      expect(_has(db, 'records', 'c1'), isTrue,
          reason: '🔴 المفتاحُ false في جدول الإعدادات ولم يمنع الحذف');

      // الضابطُ الموجب: المسارُ نفسُه بـtrue يُخلي فعلاً.
      _setFlag(repos, true);
      expect(repos.settings.assembledConfig()['localEvict'], isTrue);
      final on = await run();
      expect(on.stopped, '');
      expect(on.freed, 2);
      expect(getMetaValue(db,'cold_hist.synthetic'),isNull);
      expect(coldHistoryEvictionGeneration(db),greaterThan(0));
      expect(getMetaValue(db,'sync.unrelated'),'keep');
      expect(_has(db, 'records', 'c1'), isFalse);
      expect(_has(db, 'records', 'anchor'), isTrue, reason: 'حرسُ البقاء');
    });

    test('نوعٌ غريبٌ في الإعداد (نصّ "true") ⇒ إطفاء', () async {
      _rec(repos, id: 'anchor', date: '2026-03-20', activity: 99);
      _rec(repos, id: 'c1');
      _setFlag(repos, 'true');
      final rep = await run();
      expect(rep.stopped, 'disabled');
      expect(_has(db, 'records', 'c1'), isTrue);
    });
  });

  group('البوابات — متى لا يجري الإخلاء', () {
    setUp(() {
      _setFlag(repos, true);
      _rec(repos, id: 'anchor', date: '2026-03-20', activity: 99);
      _rec(repos, id: 'c1');
    });

    test('🔴 بلا مزامنةٍ مكتملةٍ في الجلسة ⇒ not_synced ولا حذف', () async {
      final rep = await run(synced: false);
      expect(rep.stopped, 'not_synced');
      expect(_has(db, 'records', 'c1'), isTrue);
    });

    test('أوفلاين ⇒ offline ولا حذف', () async {
      online = false;
      final rep = await run();
      expect(rep.stopped, 'offline');
      expect(_has(db, 'records', 'c1'), isTrue);
    });

    test('المحرّكُ يعمل ⇒ busy ولا حذف', () async {
      final rep = await run(idle: false);
      expect(rep.stopped, 'busy');
      expect(_has(db, 'records', 'c1'), isTrue);
    });

    test('أفقُ أرشيف الخادم تقدّم ⇒ horizon ولا حذف', () async {
      db.db.execute("INSERT OR REPLACE INTO sync_meta(key,value) "
          "VALUES ('$archiveHorizonKey','5')");
      final rep = await run();
      expect(rep.stopped, 'horizon');
      expect(_has(db, 'records', 'c1'), isTrue);
    });

    test('الضابطُ الموجب: كلُّ البوابات مفتوحة ⇒ يُخلى', () async {
      final rep = await run();
      expect(rep.stopped, '');
      expect(_has(db, 'records', 'c1'), isFalse);
    });
  });

  group('🔴 «لا يُحذف أبداً» — كلُّ قاعدةٍ بشاهدٍ سالب', () {
    test('كلُّ محميٍّ يبقى، والعاديُّ الباردُ يُخلى في الجولة نفسِها', () async {
      _setFlag(repos, true);
      // المرساة: أحدثُ صفٍّ باردٍ للمريض ⇒ ناجي حرسِ البقاء.
      _rec(repos, id: 'anchor', date: '2026-03-20', activity: 999);
      // ضابطان موجبان: باردان عاديّان ⇒ يُخليان.
      _rec(repos, id: 'c1', date: '2025-12-10', activity: 1);
      _rec(repos, id: 'c_newmod', date: '2025-12-11', activity: 2);
      db.db.execute('UPDATE records SET _mod = ? WHERE id = ?',
          [DateTime.now().millisecondsSinceEpoch, 'c_newmod']);

      // ── المحميّون (كلُّهم باردو التاريخ لنفس المريض) ──
      _rec(repos, id: 'g_dirty', dirty: 1, activity: 3);
      _rec(repos, id: 'g_quar', activity: 4);
      setMetaJson(db, quarantineKey, ['records:g_quar']);
      _rec(repos, id: 'g_noseq', serverSeq: null, activity: 5);
      _rec(repos, id: 'g_nulldate', activity: 6);
      db.db.execute("UPDATE records SET date = NULL WHERE id = 'g_nulldate'");
      _rec(repos, id: 'g_baddate', activity: 7);
      db.db.execute(
          "UPDATE records SET date = 'غير معروف' WHERE id = 'g_baddate'");
      _rec(repos, id: 'g_isdebt', activity: 8, extra: {'isDebt': 1});
      _rec(repos, id: 'g_debtpay', activity: 9,
          extra: {'isDebtPayment': 1, 'debtId': 'd_open'});
      _rec(repos, id: 'g_debtid', activity: 10, extra: {'debtId': 'd_paid'});
      _rec(repos, id: 'g_origin', activity: 11); // يشير إليه d_open.recordId
      _rec(repos, id: 'g_inst', activity: 12); // يشير إليه قسطُ d_paid
      _rec(repos, id: 'g_income', activity: 13,
          extra: {'incomeDate': '2026-09-02'}); // دخلُ يومٍ ساخن
      // تاريخٌ ساخنٌ و`_mod` قديمٌ جداً ⇒ البرودةُ بالتاريخ لا بـ`_mod`.
      _rec(repos, id: 'g_hot_oldmod', date: '2026-09-10', activity: 14);
      db.db.execute(
          "UPDATE records SET _mod = 1, _tier = 1 WHERE id = 'g_hot_oldmod'");

      // الديون: مفتوحٌ ومسدَّد (لا يُمسّان، وما يرتبط بهما يبقى).
      repos.debts.upsertLocal({
        'id': 'd_open',
        'name': 'مريض',
        'phone': '0910000001',
        'date': '2025-10-01',
        'status': 'unpaid',
        'total_amount': 500,
        'paid_amount': 100,
        'remaining': 400,
        'recordId': 'g_origin',
      });
      repos.debts.upsertLocal({
        'id': 'd_paid',
        'name': 'مريض',
        'phone': '0910000001',
        'date': '2025-09-01',
        'status': 'paid',
        'total_amount': 200,
        'paid_amount': 200,
        'remaining': 0,
        'installments': [
          {'id': 'i1', 'amount': 200, 'recordId': 'g_inst'},
        ],
      });
      // جداولُ أخرى قديمةٌ كلُّها — لا تُمسّ بنيوياً.
      repos.patients.upsertLocal({
        'id': 'pt1',
        'patient_id': 'pt1',
        'name': 'مريض',
        'phone': '0910000001',
      });
      repos.appointments.upsertLocal({
        'id': 'ap_future',
        'patient_name': 'مريض',
        'date': '2026-11-01',
      });
      repos.appointments.upsertLocal({
        'id': 'ap_recent',
        'patient_name': 'مريض',
        'date': '2026-10-01', // داخل نافذة الأسابيع الثلاثة
      });
      repos.xrays.upsertLocal({
        'id': 'x_old',
        'patient_name': 'مريض',
        'file_key': 'k-x',
      });
      db.db.execute(
          "INSERT INTO prosthetics(id, patient_name, date, amount, _dirty, server_seq) "
          "VALUES ('pr_old', 'مريض', '2024-01-01', 300, 0, 1)");
      db.db.execute(
          "INSERT INTO expenses(id, date, amount, _dirty, server_seq) "
          "VALUES ('ex_old', '2024-01-01', 50, 0, 1)");
      for (final t in [
        'debts', 'patients', 'appointments', 'xrays', 'settings',
      ]) {
        db.db.execute('UPDATE $t SET _mod = 1, _dirty = 0, server_seq = 1');
      }
      final other = {
        for (final t in [
          'debts', 'patients', 'appointments', 'xrays', 'settings',
          'prosthetics', 'expenses',
        ])
          t: _count(db, t),
      };

      final rep = await run();
      expect(rep.stopped, '');

      // الضابطان الموجبان أُخليا (البرودةُ بالتاريخ — حتى بـ`_mod` حديث).
      expect(_has(db, 'records', 'c1'), isFalse);
      expect(_has(db, 'records', 'c_newmod'), isFalse,
          reason: 'البرودةُ بتاريخ السجل لا بـ_mod');
      expect(rep.freed, 2);

      final kept = {
        'anchor': 'حرسُ البقاء (آخرُ صفٍّ للمريض)',
        'g_dirty': '_dirty=1',
        'g_quar': 'محجور',
        'g_noseq': 'لا server_seq ⇒ لا دليلَ أنّ الخادمَ يملكه',
        'g_nulldate': 'تاريخٌ فارغ ⇒ يُتخطّى لا يُحذف',
        'g_baddate': 'تاريخٌ غيرُ صالح ⇒ يُتخطّى',
        'g_isdebt': 'أصلُ دين',
        'g_debtpay': 'دفعةُ دينٍ مفتوح',
        'g_debtid': 'مرتبطٌ بدين (debtId)',
        'g_origin': 'يشير إليه دينٌ مفتوح (recordId)',
        'g_inst': 'يشير إليه قسطُ دين',
        'g_income': 'incomeDate داخل النافذة',
        'g_hot_oldmod': 'تاريخٌ ساخن رغم _mod قديم',
      };
      for (final e in kept.entries) {
        expect(_has(db, 'records', e.key), isTrue,
            reason: '🔴 حُذف ${e.key} — ${e.value}');
      }
      for (final e in other.entries) {
        expect(_count(db, e.key), e.value,
            reason: '🔴 مُسّ جدولُ ${e.key} — خارجَ النطاق بنيوياً');
      }
      expect(_has(db, 'appointments', 'ap_future'), isTrue);
      expect(_has(db, 'appointments', 'ap_recent'), isTrue);
      expect(
          repos.patients.clinicOrderRows('ع').map((r) => r.name).toSet(),
          contains('مريض'),
          reason: 'المريضُ باقٍ في قائمة العيادة');
    });

    test('المعاينةُ تعدّ بالشرط نفسِه (لا تعدّ المحميّ) ولا تحذف', () {
      _rec(repos, id: 'anchor', date: '2026-03-20', activity: 99);
      _rec(repos, id: 'c1');
      _rec(repos, id: 'g_dirty', dirty: 1);
      _rec(repos, id: 'g_debtid', extra: {'debtId': 'x'});
      expect(previewLocalWindow(db, now: _now)['records'], 1);
      expect(_count(db, 'records'), 4);
    });
  });

  group('الدفعاتُ والفهرس (clinical.evicted.v1)', () {
    test('دفعاتٌ صغيرة: كلُّ شهرٍ أُخلي منه صفٌّ مسجَّلٌ في الفهرس بصيغة P5', () async {
      _setFlag(repos, true);
      _rec(repos, id: 'anchor', date: '2026-03-20', activity: 99);
      _rec(repos, id: 'a', date: '2025-11-03');
      _rec(repos, id: 'b', date: '2025-12-04');
      _rec(repos, id: 'c', date: '2026-01-05');
      final rep = await evictLocalWindow(ctx,
          syncedThisSession: true, now: _now, batchSize: 1);
      expect(rep.stopped, '');
      expect(rep.freed, 3);
      for (final id in ['a', 'b', 'c']) {
        expect(_has(db, 'records', id), isFalse);
      }
      // العقدُ مع تغطية المال (P5) والاسترجاع: قائمةُ JSON بـ`entity|YYYY-MM`.
      final raw = db.queryFirst('SELECT value FROM sync_meta WHERE key = ?',
          [evictedIndexKey])?['value'];
      expect((jsonDecode('$raw') as List).toSet(),
          {'records|2025-11', 'records|2025-12', 'records|2026-01'});
      expect(
          evictedIndex(db).map((e) => '${e.entity}|${e.month}').toSet(),
          {'records|2025-11', 'records|2025-12', 'records|2026-01'});
      expect(rep.months.map((e) => e.month).toList(),
          ['2025-11', '2025-12', '2026-01']);
    });

    test('🔴 تعذّرُ تسجيل الفهرس ⇒ الدفعةُ تُرجع كاملةً: لا حذفَ بلا سجلّ (سالب)',
        () async {
      _setFlag(repos, true);
      _rec(repos, id: 'anchor', date: '2026-03-20', activity: 99);
      _rec(repos, id: 'c1');
      // فهرسٌ فاسد ⇒ الكتابةُ الصارمةُ ترمي داخل المعاملة.
      db.db.execute('INSERT OR REPLACE INTO sync_meta(key, value) VALUES (?, ?)',
          [evictedIndexKey, '{not json']);
      final rep = await run();
      expect(rep.stopped, 'error');
      expect(rep.freed, 0);
      expect(_has(db, 'records', 'c1'), isTrue,
          reason: '🔴 حُذف صفٌّ ولم يُسجَّل شهرُه — لا استرجاعَ له');
      expect(
          db.queryFirst('SELECT value FROM sync_meta WHERE key = ?',
              [evictedIndexKey])?['value'],
          '{not json',
          reason: 'لا يُكتب فوق فهرسٍ لم يُقرأ');
    });

    test('فهرسٌ قائمٌ (من P5 أو إخلاءٍ سابق) يُحفظ ويُضاف إليه', () async {
      _setFlag(repos, true);
      setMetaJson(db, evictedIndexKey, ['records|2024-01']);
      _rec(repos, id: 'anchor', date: '2026-03-20', activity: 99);
      _rec(repos, id: 'c1');
      await run();
      expect(
          evictedIndex(db).map((e) => '${e.entity}|${e.month}').toSet(),
          {'records|2024-01', 'records|2025-12'});
    });
  });

  group('💰 المالُ للشهر الساخن ثابتٌ حتى القرش', () {
    test('تقاريرُ 2026-09 قبل الإخلاء = بعده تماماً', () async {
      _setFlag(repos, true);
      // شهرٌ ساخن بقروش.
      _rec(repos, id: 'h1', date: '2026-09-03', amount: 125.35);
      _rec(repos, id: 'h2', date: '2026-09-07', amount: 80.10,
          payment: 'تحويل');
      _rec(repos, id: 'h3', date: '2026-09-20', amount: 0.05, payment: 'نقد');
      // دينٌ قديمٌ أصلُه بارد، ودفعتُه في الشهر الساخن.
      _rec(repos, id: 'old_origin', date: '2025-08-01', amount: 300,
          payment: 'دين', extra: {'isDebt': 1});
      repos.debts.upsertLocal({
        'id': 'dd',
        'name': 'مريض',
        'phone': '0910000001',
        'date': '2025-08-01',
        'type': 'regular',
        'status': 'partial',
        'total_amount': 300,
        'paid_amount': 33.33,
        'remaining': 266.67,
        'recordId': 'old_origin',
      });
      _rec(repos, id: 'h_pay', date: '2026-09-12', amount: 33.33,
          extra: {'isDebtPayment': 1, 'debtId': 'dd'});
      db.db.execute(
          "INSERT INTO prosthetics(id, patient_name, date, amount, data, _dirty, server_seq) "
          "VALUES ('pr_hot', 'مريض', '2026-09-15', 450.75, "
          "'{\"total\":450.75,\"labValue\":100.25,\"clinicShare\":175.25,"
          "\"doctorShare\":175.25,\"payment\":\"كاش\",\"isDebt\":0}', 0, 1)");
      // باردٌ كثير (يُخلى).
      _rec(repos, id: 'anchor', date: '2026-03-20', activity: 999);
      for (var i = 0; i < 12; i++) {
        _rec(repos, id: 'cold$i',
            date: '2025-12-${(i + 1).toString().padLeft(2, '0')}',
            amount: 10.01 + i);
      }

      String snap() {
        final r = repos.records.getMonthlyTotals('2026-09')!;
        final pr = repos.prosthetics.getMonthlyTotals('2026-09')!;
        final d = repos.debts.getMonthlyTotals('2026-09')!;
        return [
          r.count, r.cash, r.xfer, r.total, r.doctorShare, r.clinicShare,
          pr.count, pr.revenue, pr.labCost, pr.profit, pr.doctorShare,
          pr.clinicShare, pr.pCash, pr.pXfer,
          d.count, d.remaining, repos.debts.openRemainingTotal(),
        ].join('|');
      }

      final coldBefore = repos.records.getMonthlyTotals('2025-12')!.count;
      final before = snap();
      final rep = await run();
      expect(rep.freed, greaterThan(0));
      expect(snap(), before, reason: '🔴 تغيّر رقمٌ ماليٌّ لشهرٍ ساخن');
      expect(repos.records.getMonthlyTotals('2025-12')!.count,
          lessThan(coldBefore),
          reason: 'الضابط: الشهرُ البارد أُخلي فعلاً');
      expect(_has(db, 'records', 'old_origin'), isTrue,
          reason: 'أصلُ الدين يبقى');
    });
  });

  group('🔁 الإرجاع عبر الخادم (FakeSyncServer) ومزامنةُ الجلسة', () {
    Future<void> seedAndPush(FakeServerBundle b) async {
      for (final (id, d, a) in [
        ('k1', '2025-02-05', 1),
        ('k2', '2025-02-20', 2),
        ('k3', '2025-03-07', 3),
        ('k4', '2025-03-25', 4),
        ('hot', '2026-09-01', 5),
      ]) {
        b.a.repos.records.upsertLocal({
          'id': id,
          'name': 'م',
          'phone': '0900',
          'clinic': 'ع',
          'date': d,
          'service': 'كشف',
          'amount': 10,
          '_activityAt': a,
        });
      }
      _setFlag(b.a.repos, true);
    }

    test('🔴 لا إخلاءَ قبل مزامنةٍ مكتملة (فشلُ السحب) — ثم يُخلى بعدها',
        () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      await seedAndPush(b);
      final before = _count(b.a.db, 'records');
      b.server.failPulls = 3;
      final rep = await syncThenEvictLocalWindow(b.a.engine, now: _now);
      expect(rep.stopped, 'not_synced');
      expect(_count(b.a.db, 'records'), before,
          reason: '🔴 أُخلي قبل اكتمال المزامنة');

      b.server.failPulls = 0;
      final rep2 = await syncThenEvictLocalWindow(b.a.engine, now: _now);
      expect(rep2.stopped, '');
      expect(rep2.freed, 3, reason: 'k1..k3 (k4 ناجي البقاء، hot ساخن)');
    });

    test('الفهرسُ يتيح «استرجاع الكل» — والفاشلُ/المقطوعُ يبقى (لا شطبَ بلا إثبات)',
        () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      await seedAndPush(b);
      for (var i = 0; i < 50; i++) {
        await b.a.engine.runCycle('push');
        if (b.a.engine.getEngineStatus().pending == 0) break;
      }
      final before = _count(b.a.db, 'records');
      final rep =
          await evictLocalWindow(b.a.ctx, syncedThisSession: true, now: _now);
      expect(rep.freed, 3);
      Set<String> idx() =>
          evictedIndex(b.a.db).map((e) => '${e.entity}|${e.month}').toSet();
      expect(idx(), {'records|2025-02', 'records|2025-03'});

      // ١) شبكةٌ ساقطة ⇒ لا شيءَ يُشطب.
      await restoreAllEvicted(ctx: b.a.ctx, transport: _DeadMonths());
      expect(idx(), {'records|2025-02', 'records|2025-03'});

      // ٢) جلبٌ يبلغ السقف (limit=1) ⇒ ربما مقطوع ⇒ يبقى في الفهرس رغم الدمج.
      await restoreAllEvicted(ctx: b.a.ctx, transport: b.server, limit: 1);
      expect(idx(), {'records|2025-02', 'records|2025-03'},
          reason: '🔴 شُطب شهرٌ ربما مقطوع — فقدٌ صامت');

      // ٣) شهرٌ يعود فارغاً من الخادم ⇒ لا إثبات ⇒ يبقى.
      await restoreAllEvicted(ctx: b.a.ctx, transport: _EmptyMonths());
      expect(idx(), hasLength(2));

      // ٤) استرجاعٌ كامل ⇒ كلُّ شيءٍ عاد والفهرسُ فارغ.
      final n = await restoreAllEvicted(ctx: b.a.ctx, transport: b.server);
      expect(n, greaterThan(0));
      expect(_count(b.a.db, 'records'), before, reason: 'صفرُ ضياع');
      expect(evictedIndex(b.a.db), isEmpty);
    });
  });

  group('🔴 لا إخلاءَ في الإقلاع/الفتح — مستدعٍ واحدٌ فقط', () {
    test('مسحُ المصدر: الإخلاءُ لا يُنادى إلا من بطاقة الصيانة', () {
      final allowed = {
        p.join('lib', 'data', 'sync', 'space_maintenance.dart'),
        p.join('lib', 'features', 'settings', 'space_maintenance_card.dart'),
      };
      final offenders = <String>[];
      for (final f in Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))) {
        final src = f.readAsStringSync();
        final calls = src.contains('evictLocalWindow(') ||
            src.contains('EvictLocalWindow(') ||
            src.contains('evictColdSafe(');
        if (calls && !allowed.contains(p.normalize(f.path))) {
          offenders.add(f.path);
        }
      }
      expect(offenders, isEmpty,
          reason: 'مستدعٍ جديدٌ للإخلاء خارج زرِّ الصيانة (إقلاع/فتح؟)');
      final card = File(allowed.last).readAsStringSync();
      expect(card.contains('evictColdSafe'), isFalse,
          reason: 'المسارُ القديمُ بـ_mod لا يُستدعى');
    });
  });
}
