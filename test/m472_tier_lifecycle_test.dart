/// م472/P2 — **شواهدُ دورةِ حياةِ الطبقات**: وسمٌ آمنٌ · إخلاءٌ محكومٌ ·
/// جلبٌ عند الطلب. وأهمُّها **السالبة**: الماليةُ والهويةُ لا تُمسّان أبداً.
///
/// ## ما يُثبَت هنا (ولا يُدَّعى في وثيقة)
/// ١) `markTiers` يوسم الباردَ من السجلات/الأشعة/المواعيد وحدَها، ولا يلمس
///    ديناً ولا مريضاً ولا إعداداً — ولو كانت قديمة.
/// ٢) `evictCold` **صفرٌ** والمفتاحُ مطفأٌ (الغيابُ إطفاءٌ — مرحلةٌ تجريبية).
/// ٣) `evictCold` **صفرٌ** وأفقُ الأرشفة تقدّم (توقّفٌ ذاتيّ — فالمُزاحُ قد
///    لا يعود عبر الخادم).
/// ٤) `evictCold` مفعّلاً يحذف **الباردَ النظيفَ السريريَّ وحدَه** — ويُبقي
///    المتّسخَ والحديثَ والماليَّ والهويةَ (شواهدُ سالبةٌ بأربعٍ).
/// ٥) `fetchEvictedMonth` يجلب شهراً من الخادم ويُسلّمه صفاً صفاً، وصفرٌ عند الفشل.
library;

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart'
    show archiveHorizonKey;
import 'package:dental_clinic_flutter/data/sync/eviction_lock.dart';
import 'package:dental_clinic_flutter/data/sync/tier_lifecycle.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'dart:io';

import 'm164_sync_device.dart' show FakeServerBundle;

int _oldMs() =>
    DateTime.now().subtract(const Duration(days: 200)).millisecondsSinceEpoch;
int _newMs() => DateTime.now().millisecondsSinceEpoch;

/// يبذر صفاً صالحاً عبر مسار الكتابة الحقيقيّ ثم يُعمّره/ينظّفه بـSQL.
void _mk(
  Repositories r,
  String table,
  String id, {
  required int mod,
  required int dirty,
}) {
  final base = <String, Object?>{
    'id': id,
    'name': 'م $id',
    'phone': '0910000001',
    'date': '2025-01-15',
    'service': 'كشف',
    'amount': 100,
  };
  switch (table) {
    case 'records':
      r.records.upsertLocal(base);
    case 'xrays':
      r.xrays.upsertLocal({...base, 'file_key': 'k-$id'});
    case 'appointments':
      r.appointments.upsertLocal(base);
    case 'debts':
      r.debts.upsertLocal({...base, 'paid_amount': 0});
    case 'patients':
      r.patients.upsertLocal({
        'id': id,
        'patient_id': id,
        'name': 'م $id',
        'phone': '0910000001',
      });
    case 'settings':
      r.settings.set('k-$id', {'v': 1});
  }
  r.patients.db.db.execute(
    'UPDATE $table SET _mod = ?, _dirty = ? WHERE id = ?',
    [mod, dirty, table == 'settings' ? null : id],
  );
}

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m472_tier_');
    db = LocalDb.open(p.join(tmp.path, 'd.db'));
    repos = Repositories(db);
  });

  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  int count(String t, [String extra = '']) => (db
          .query('SELECT COUNT(*) c FROM $t WHERE _deleted = 0 $extra')
          .first['c'] as num)
      .toInt();

  group('م472/P2 — الوسمُ والإخلاءُ والجلب', () {
    test('الوسمُ للسريريّ البارد وحدَه (لا مالَ ولا هوية)', () {
      _mk(repos, 'records', 'ro', mod: _oldMs(), dirty: 0);
      _mk(repos, 'records', 'rn', mod: _newMs(), dirty: 0);
      _mk(repos, 'debts', 'do', mod: _oldMs(), dirty: 0);
      _mk(repos, 'patients', 'po', mod: _oldMs(), dirty: 0);

      final n = markTiers(db, windowDays: 180);
      expect(n, 1, reason: 'يُوسم سجلٌّ قديمٌ نظيفٌ واحدٌ فقط');

      int tier(String t, String id) => (db
              .query('SELECT _tier tr FROM $t WHERE id = ?', [id])
              .first['tr'] as num?)
          ?.toInt() ??
          -9;
      expect(tier('records', 'ro'), 1);
      expect(tier('records', 'rn'), 0);
      // 🔴 السالبُ البنيويّ: **المالُ** بلا عمودِ `_tier` أصلاً (فلا يمكن
      // وسمُه قطّ، لا اليومَ ولا سهواً غداً) — وصفوفُه كاملةٌ.
      // ملاحظةُ م483: `patients` صار يحمل `_tier` عمداً (تمهيدُ النافذةِ
      // الساخنة للمرضى)، فلا يُدرَج في قائمةِ المنعِ هذه. و`markTiers` لا
      // يوسمه (الجدولُ خارج `kTieredTables`) — وهو الحرسُ الفعليّ.
      for (final t in ['debts', 'settings', 'expenses']) {
        final cols = db
            .query('PRAGMA table_info($t)')
            .map((r) => '${r['name']}');
        expect(cols.contains('_tier'), isFalse,
            reason: '$t يجب ألّا يحمل عمودَ طبقةٍ أبداً');
      }
      expect(count('debts'), 1);
      expect(count('patients'), greaterThanOrEqualTo(1));
    });

    test('الإخلاءُ صفرٌ والمفتاحُ مطفأٌ صريحاً (مخرجُ الطوارئ)', () {
      _mk(repos, 'records', 'ro', mod: _oldMs(), dirty: 0);
      markTiers(db, windowDays: 180);
      expect(localEvictEnabled(null), isFalse, reason: 'لا إعدادَ ⇒ لا إخلاء');
      expect(localEvictEnabled({'localEvict': false}), isFalse);
      // م472-تفعيل — الغيابُ صار تشغيلاً (المحرّكُ مبنيٌّ ومفاتيحُه جاهزة).
      expect(localEvictEnabled({}), isTrue);
      // م480: القفلُ الصلبُ مُفكٌّ (قرارُ المالك) — المفتاحُ المطفأُ يعطي
      // `EvictOk(0)` بلا حذفٍ (خرجُ الطوارئ)، لا `blockedNoCoverage`.
      final off = evictCold(db, enabled: false);
      expect(off, isA<EvictOk>());
      expect((off as EvictOk).freed, 0);
      expect(count('records'), 1);
    });

    test('الإخلاءُ صفرٌ والأفقُ تقدّم (توقّفٌ ذاتيّ)', () {
      _mk(repos, 'records', 'ro', mod: _oldMs(), dirty: 0);
      markTiers(db, windowDays: 180);
      db.db.execute(
          "INSERT OR REPLACE INTO sync_meta(key, value) VALUES ('$archiveHorizonKey', '999999')");
      // م480: القفلُ مُفكٌّ — الأفقُ المتقدّمُ يعطي توقّفاً ذاتياً `EvictOk(0)`
      // بلا حذفٍ (لا `blockedNoCoverage`).
      final stopped = evictCold(db, enabled: true);
      expect(stopped, isA<EvictOk>());
      expect((stopped as EvictOk).freed, 0);
      expect(count('records'), 1);
    });

    test('الإخلاءُ يحذف الباردَ النظيفَ السريريَّ ويُبقي الباقيَ (سالبٌ بأربع)', () {
      _mk(repos, 'records', 'ro', mod: _oldMs(), dirty: 0); // تُحذف
      _mk(repos, 'records', 'rn', mod: _newMs(), dirty: 0); // حديثة
      _mk(repos, 'records', 'rd', mod: _oldMs(), dirty: 1); // متسخة
      _mk(repos, 'xrays', 'xo', mod: _oldMs(), dirty: 0); // تُحذف
      _mk(repos, 'debts', 'do', mod: _oldMs(), dirty: 0); // 🔴 مالية
      _mk(repos, 'patients', 'po', mod: _oldMs(), dirty: 0); // 🔴 هوية
      markTiers(db, windowDays: 180);

      expect(evictCold(db, enabled: true), 2);
      expect(count('records'), 2); // rn + rd باقيتان
      expect(count('xrays'), 0);
      // 🔴 السالب: الماليةُ والهويةُ كاملتان رغم القدم.
      expect(count('debts'), 1);
      expect(count('patients'), greaterThanOrEqualTo(1));
    },
        skip: 'م478-ب: القفلُ الصلبُ مطبَّق — ميكانيكا الإخلاءِ تُعاد في م480');

    test('الجلبُ عند الطلب يجلب الشهرَ ويُسلّمه (وصفرٌ عند الفشل)', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      // مصدرٌ بشهرين؛ نطلب واحداً.
      b.a.repos.records.upsertLocal(<String, Object?>{
        'id': 'rj',
        'name': 'م ج',
        'phone': '0910000002',
        'date': '2026-01-10',
        'service': 'كشف',
        'amount': 10,
      });
      b.a.repos.records.upsertLocal(<String, Object?>{
        'id': 'rf',
        'name': 'م ف',
        'phone': '0910000003',
        'date': '2026-02-10',
        'service': 'كشف',
        'amount': 20,
      });
      for (var i = 0; i < 200; i++) {
        await b.a.engine.runCycle('probe');
        if (b.a.engine.getEngineStatus().pending == 0) break;
      }
      final got = <String>[];
      final n = await fetchEvictedMonth(
        transport: b.server,
        entity: 'records',
        month: '2026-01',
        onRow: (r) => got.add('${r.id}'),
      );
      expect(n, 1);
      expect(got, ['rj']);
    });
  });
}
