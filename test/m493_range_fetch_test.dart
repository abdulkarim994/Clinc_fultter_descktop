/// م493 (خطة الظهور الفوري) — الجلب بنطاق تاريخي: سنةٌ قبل النافذة تظهر فوراً.
///
/// ## ما يُثبَت هنا
/// ١) نطاقُ سنةٍ (أوّلُه أقدمُ من النافذة الساخنة) يُجلب بـkeyset على
///    `(date, id)` — داخلَ النطاق فقط — وتُدمج صفوفُه في الجداول العادية،
///    ومسارُ الكشف (م479) يراها في الحال.
/// ٢) الشواهدُ **مشمولةٌ** (كالذيل): حذفٌ وقع على الخادم يُدمج شاهداً —
///    لا يُحيي ميتاً ولا يظهر صفاً حياً.
/// ٣) الصفحاتُ بلا تكرارٍ ولا فجوة، وسقفُ الصفحات يُحترم ثم يُستأنف الجلبُ
///    من البداية (محايدُ التكرار) بلا فساد.
/// ٤) عطلُ النقل والأوفلاين ⇒ صفرٌ **بلا رمي** — الشاشةُ لا تسقط.
/// ٥) التداخلُ مع صفٍّ محليٍّ أحدث لا يناقضه (المسارُ نفسه — م2/م52/م84).
library;

import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart' show PullRow;
import 'package:dental_clinic_flutter/features/finance/scoped_money_reads.dart'
    show statementCount;
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_sync_server.dart';
import 'm164_sync_device.dart' show FakeServerBundle;

var _n = 0;

/// يبذر صفاً خادمياً مباشرةً (نمط م215): الحقولُ الشائعة + extra.
void _seed(
  FakeSyncServer s,
  String entity,
  String id,
  String date, {
  bool deleted = false,
  Map<String, Object?> extra = const {},
}) {
  s.rows.putIfAbsent(entity, () => {})[id] = SrvRow(
    payload: {'id': id, 'date': date, 'clinic_id': 'c1', ...extra},
    hlc: '100:0:${_n++}',
    deleted: deleted,
    clinicId: 'c1',
    serverSeq: _n++,
    txid: _n++,
  );
}

/// خادمٌ نقلُه يرمي دائماً — لبرهان «لا استثناءَ يصعد».
class _ThrowRangeServer extends FakeSyncServer {
  @override
  Future<List<PullRow>> fetchEntityRange(
    String entity, {
    required String from,
    required String to,
    String? afterDate,
    String? afterId,
    int limit = 1000,
  }) async {
    throw StateError('الشبكة مقطوعة');
  }
}

void main() {
  int live(FakeServerBundle b, String table) => (b.a.db
          .query('SELECT COUNT(*) c FROM $table WHERE _deleted = 0')
          .first['c'] as num)
      .toInt();

  test('سنةٌ كاملةٌ قبل النافذة: تُجلب وتُدمج، والشواهدُ تُطبَّق', () async {
    final b = FakeServerBundle();
    addTearDown(b.dispose);
    const extra = {'name': 'م', 'service': 'كشف'};
    _seed(b.server, 'records', 'r1', '2024-03-05', extra: {...extra, 'amount': 100});
    _seed(b.server, 'records', 'r2', '2024-03-06', extra: {...extra, 'amount': 150});
    _seed(b.server, 'records', 'rd', '2024-03-05',
        deleted: true, extra: {...extra, 'amount': 50});
    _seed(b.server, 'records', 'rOld', '2023-12-31', extra: {...extra, 'amount': 999});
    _seed(b.server, 'records', 'rNew', '2025-06-01', extra: {...extra, 'amount': 777});
    _seed(b.server, 'prosthetics', 'p1', '2024-03-07',
        extra: {...extra, 'amount': 300});

    final mergedR = await b.a.engine.fetchRangeNow(
        entity: 'records', from: '2024-01-01', to: '2024-12-31');
    expect(mergedR, 3, reason: 'صفّان حيّان + شاهدُ حذفٍ داخل النطاق');
    final mergedP = await b.a.engine.fetchRangeNow(
        entity: 'prosthetics', from: '2024-01-01', to: '2024-12-31');
    expect(mergedP, 1);

    expect(live(b, 'records'), 2);
    expect(live(b, 'prosthetics'), 1);
    for (final id in ['rOld', 'rNew']) {
      expect(
        b.a.db.query("SELECT id FROM records WHERE id = ? AND _deleted = 0", [id]),
        isEmpty,
        reason: '$id خارج النطاق فلا يُجلب',
      );
    }
    final del = b.a.db.query("SELECT _deleted FROM records WHERE id = 'rd'");
    expect((del.first['_deleted'] as num).toInt(), 1,
        reason: 'الشاهدُ دُمج شاهداً');
    expect(
      statementCount(b.a.repos, from: '2024-01-01', to: '2024-12-31'),
      3,
      reason: 'مسار الكشف (م479) يرى المجلوب فوراً: سجلان + تركيبة',
    );
  });

  test('صفحاتٌ keyset بلا فجوةٍ ولا تكرار، وسقفُ الصفحات يُستأنف', () async {
    final b = FakeServerBundle();
    addTearDown(b.dispose);
    for (var i = 0; i < 7; i++) {
      _seed(b.server, 'records', 'r$i', '2024-02-0${i + 1}',
          extra: {'name': 'م$i', 'service': 'كشف', 'amount': 10 + i});
    }
    // سقفُ صفحةٍ واحدةٍ عمداً: جلبٌ ناقصٌ محكوم، ثم إعادةُ الجلب تُكمل
    // (محايدةُ التكرار) — فالسقفُ لا يُسقط صفاً أبداً.
    final first = await b.a.engine.fetchRangeNow(
        entity: 'records',
        from: '2024-01-01',
        to: '2024-12-31',
        pageLimit: 2,
        maxPages: 1);
    expect(first, 2);
    expect(live(b, 'records'), 2);

    final rest = await b.a.engine.fetchRangeNow(
        entity: 'records',
        from: '2024-01-01',
        to: '2024-12-31',
        pageLimit: 2);
    expect(rest, 7, reason: 'إعادةُ الجلب تُكمل كلَّ الصفحات بلا فجوة');
    expect(live(b, 'records'), 7);

    final again = await b.a.engine.fetchRangeNow(
        entity: 'records',
        from: '2024-01-01',
        to: '2024-12-31',
        pageLimit: 2);
    expect(again, 7, reason: 'الجلبُ محايدُ التكرار — لا فسادَ بإعادةٍ ثالثة');
    expect(live(b, 'records'), 7);
    final ids = b.a.db
        .query('SELECT id FROM records WHERE _deleted = 0')
        .map((r) => '${r['id']}')
        .toSet();
    expect(ids.length, 7, reason: 'لا تكرارَ في المعرّفات');
  });

  test('عطلُ النقل والأوفلاين: صفرٌ بلا رمي ولا كتابة', () async {
    final b = FakeServerBundle();
    addTearDown(b.dispose);
    _seed(b.server, 'records', 'r1', '2024-03-05',
        extra: {'name': 'م', 'service': 'كشف', 'amount': 100});

    final bad = SyncContext(
        db: b.a.db, repos: b.a.repos, transport: _ThrowRangeServer());
    expect(
      await SyncEngine(bad).fetchRangeNow(
          entity: 'records', from: '2024-01-01', to: '2024-12-31'),
      0,
      reason: 'الاستثناء يُبتلع — أفضلُ جهدٍ يعيد صفراً',
    );

    final offline = SyncContext(
      db: b.a.db,
      repos: b.a.repos,
      transport: b.server,
      isOnline: () => false,
    );
    expect(
      await SyncEngine(offline).fetchRangeNow(
          entity: 'records', from: '2024-01-01', to: '2024-12-31'),
      0,
    );
    expect(live(b, 'records'), 0, reason: 'لا صفَّ دخل محلياً في الحالتين');
  });

  test('تداخلُ صفٍّ محليٍّ أحدث: الجلبُ لا يُناقضه (المسار نفسه)', () async {
    final b = FakeServerBundle();
    addTearDown(b.dispose);
    b.a.repos.records.upsertLocal({
      'id': 'r1',
      'name': 'م١',
      'date': '2024-03-05',
      'service': 'كشف',
      'amount': 200,
    });
    _seed(b.server, 'records', 'r1', '2024-03-05',
        extra: {'name': 'م١ قديم', 'service': 'كشف', 'amount': 100});

    final merged = await b.a.engine.fetchRangeNow(
        entity: 'records', from: '2024-01-01', to: '2024-12-31');
    expect(merged, 1);
    final amount = (b.a.db
            .query("SELECT amount FROM records WHERE id = 'r1'")
            .first['amount'] as num)
        .toInt();
    expect(amount, 200,
        reason: 'الأحدثُ محلياً يفوز — الجلبُ لا يعيد قيمةً أقدم');
  });
}
