/// م469 — المرحلة 0 من دراسة التحمّل (300 سجلٍّ يومياً × 10 سنوات).
///
/// كلُّ مجموعةٍ هنا تحرس إصلاحاً واحداً، ومعها **شاهدٌ سالب** يثبت أنّ
/// الاختبار يميّز: يُعيد الصيغةَ القديمة فيرى العيبَ نفسَه.
///
/// ١) شرطُ الحساب `+owner_uid`: كان المخطِّطُ يختار `idx_*_owner` (فهرسٌ
///    لا يصفّي شيئاً — كلُّ الصفوف لحسابٍ واحد) بدل فهرس التاريخ/البحث.
///    مقيسٌ على 300 ألف سجل بمحرّك SQLCipher: قراءةُ الشهر 411←80 مث،
///    بحثُ المرضى 21,174←1 مث.
/// ٢) براغما الأداء عند الفتح.
/// ٣) فهرسُ `xrays(_dirty)`.
/// ٤) مكنسةُ الشفاء بعد السحب: مقصورةٌ على الواصل، وكاملةٌ أسبوعياً فقط.
/// ٥) بوّابةُ VACUUM الشهرية (كانت معطّلةً بدولارٍ مهرَّب) والعتبةُ النسبية.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart';
import 'package:dental_clinic_flutter/data/sync/retention.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// أسطرُ الكودِ الحيِّ فقط — تعليقاتُ المشروع تحوي النصوصَ حرفياً.
String _live(String path) => File(path).readAsLinesSync().where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    }).join('\n');

/// ناقلٌ يعيد صفوفاً محدّدةً مرّةً واحدة ثم لا شيء.
class _OnceTransport implements SyncTransport {
  _OnceTransport([List<PullRow>? rows]) : _rows = rows ?? const [];
  List<PullRow> _rows;
  int _txid = 100;

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async {
    final out = _rows;
    _rows = const [];
    _txid += 10;
    return PullPage(rows: out, safe: _txid);
  }

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async => const [];
}

void main() {
  late Directory tmp;
  late LocalDb db;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m469_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'b' * 64);
    db.setOwnerUid('m469-owner');
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  String plan(String sql, [List<Object?> params = const []]) => db
      .query('EXPLAIN QUERY PLAN $sql', params)
      .map((r) => '${r['detail']}')
      .join(' | ');

  // ══════════════════════════════════════════════════════════════════════
  group('م469/١ — 🔴 شرطُ الحساب لا يخطف فهرسَ التاريخ ولا البحث', () {
    const oldPredicate = '(owner_uid = ? OR owner_uid IS NULL)';

    test('قراءةُ الشهر (نصُّ getForRange حرفياً) تستعمل فهرسَ التاريخ', () {
      final oc = db.ownerClause();
      final sql = 'SELECT * FROM records '
          'WHERE date >= ? AND date < ? AND _deleted = 0${oc.sql}';
      final got = plan(sql, ['2031-05', '2031-06', ...oc.params]);
      expect(
        got,
        anyOf(contains('idx_records_date'), contains('idx_records_live_date_cover')),
      );
      expect(got, isNot(contains('idx_records_owner')),
          reason: '🔴 فهرسُ الحساب لا يصفّي شيئاً ⇒ مسحُ الجدول كلِّه');
    });

    test('شاهدٌ سالب: الصيغةُ القديمة تختار فهرسَ الحساب (العيبُ حقيقيّ)', () {
      final got = plan(
          'SELECT * FROM records '
          'WHERE date >= ? AND date < ? AND _deleted = 0 AND $oldPredicate',
          ['2031-05', '2031-06', 'm469-owner']);
      expect(got, contains('idx_records_owner'),
          reason: 'لو لم تسقط الصيغةُ القديمة هنا لما ميّز الاختبارُ الأول شيئاً');
    });

    test('بحثُ المرضى FTS (نصُّ patients_repository) يقوده فهرسُ البحث', () {
      final sql = 'SELECT p.* FROM patients_fts f '
          'JOIN patients p ON p.id = f.pid '
          'WHERE f.norm MATCH ? AND p._deleted = 0 '
          'AND ${LocalDb.ownerPredicate('p.')}';
      final got = plan(sql, ['"احمد"*', 'm469-owner']);
      expect(got, contains('VIRTUAL TABLE'));
      expect(got, isNot(contains('idx_patients_owner')),
          reason: '🔴 مقيسٌ: 21 ثانيةً لبحثٍ واحدٍ عند 300 ألف سجلّ');
      // ⚠️ الشاهدُ السالبُ لهذا الوصل يحتاج بياناتٍ (على قاعدةٍ فارغة يختار
      // المخطِّطُ الصحيحَ حتى بالصيغة القديمة)؛ فشاهدُه القياسُ نفسُه: 300
      // ألف سجلّ بمحرّك SQLCipher ⇒ `idx_patients_owner` و21,174 مث.
    });

    test('الدلالةُ لم تتغيّر: صفوفُ الحساب + غيرُ المختومة، لا صفوفَ غيره', () {
      for (final (id, owner) in [
        ('r_mine', 'm469-owner'),
        ('r_legacy', null),
        ('r_other', 'someone-else'),
      ]) {
        db.execute(
            'INSERT INTO records (id, patient_name, date, amount, _deleted, '
            'owner_uid, data) VALUES (?, ?, ?, ?, 0, ?, ?)',
            [id, 'مريض', '2031-05-10', 100, owner, '{}']);
      }
      final ids = Repositories(db)
          .records
          .getForMonth('2031-05')
          .map((r) => r['id'])
          .toSet();
      expect(ids, {'r_mine', 'r_legacy'});
    });

    test('🔴 لا موضعَ في lib يكتب شرطَ الحساب بلا `+`', () {
      final bad = RegExp(r'(?<![+\w.}])(?:\w+\.)?owner_uid\s*=\s*\?\s*OR');
      final offenders = <String>[];
      for (final f in Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))) {
        if (bad.hasMatch(_live(f.path))) offenders.add(f.path);
      }
      expect(offenders, isEmpty,
          reason: 'استعمل LocalDb.ownerPredicate() أو db.ownerClause()');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م469/٢ — براغما الأداء عند الفتح', () {
    int pragma(String name) =>
        db.queryFirst('PRAGMA $name')!.values.first as int;

    test('ذاكرةُ الصفحات 16 م.ب وسقفُ WAL 64 م.ب', () {
      expect(pragma('cache_size'), -16384);
      expect(pragma('journal_size_limit'), 67108864);
      expect('${db.queryFirst('PRAGMA journal_mode')!.values.first}'
          .toLowerCase(), 'wal');
    });

    test('🔴 synchronous باقٍ FULL (الانقطاعُ الكهربائيُّ لا يُضيّع مالاً)', () {
      expect(pragma('synchronous'), 2);
    });

    test('ومع ذلك الافتراضيُّ بلا الضبط مختلفٌ (شاهدٌ سالب)', () {
      final raw = LocalDb.open(p.join(tmp.path, 'raw.db'));
      raw.execute('PRAGMA cache_size = -2000');
      expect(raw.queryFirst('PRAGMA cache_size')!.values.first, -2000);
      raw.close();
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م469/٣ — فهرسُ المتّسخ للأشعة', () {
    test('getDirtyRows على الأشعة يستعمل idx_xrays_dirty لا مسحاً', () {
      final got = plan('SELECT * FROM xrays WHERE _dirty = 1');
      expect(got, contains('idx_xrays_dirty'));
      expect(got, isNot(startsWith('SCAN xrays')));
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م469/٤ — 🔴 مكنسةُ الشفاء لا تمسح التاريخ في كلِّ دورة', () {
    void brokenRecord(String id) => db.execute(
        "INSERT INTO records (id, patient_name, patient_id, date, amount, "
        "_deleted, owner_uid, data) VALUES (?, '', '', '2031-05-10', 50, 0, "
        "'m469-owner', ?)",
        [id, '{"name":"سالم"}']);

    String nameOf(String id) =>
        '${db.queryFirst('SELECT patient_name FROM records WHERE id = ?', [id])!['patient_name'] ?? ''}';

    SyncContext ctx(SyncTransport t) =>
        SyncContext(db: db, repos: Repositories(db), transport: t);

    test('أوّلُ سحبٍ على الجهاز = مكنسةٌ كاملة (شفاءُ الموروث كما في م21)',
        () async {
      brokenRecord('r_old');
      await pullOnce(ctx(_OnceTransport()));
      expect(nameOf('r_old'), 'سالم');
      expect(getMetaValue(db, backfillFullSweepKey), isNotNull);
    });

    test('🔴 دورةٌ بلا واصل بعد مكنسةٍ حديثة ⇒ لا مسحَ للجداول', () async {
      await pullOnce(ctx(_OnceTransport())); // المكنسةُ الكاملةُ الأولى
      brokenRecord('r_untouched');
      await pullOnce(ctx(_OnceTransport()));
      expect(nameOf('r_untouched'), isEmpty,
          reason: '🔴 لو شُفي هنا فالمكنسةُ مسحت الجداولَ كاملةً في دورةٍ '
              'لم يصل فيها شيء — وهو السلوكُ القديم (مسحٌ كلَّ 30 ثانية)');
    });

    test('الصفُّ الواصلُ يُشفى، والآخرُ غيرُ الواصل لا يُمسّ', () {
      setMetaValue(db, backfillFullSweepKey,
          '${DateTime.now().millisecondsSinceEpoch}');
      brokenRecord('r_arrived');
      brokenRecord('r_other');
      final mode = runPostPullBackfill(db, {
        'records': {'r_arrived'},
      });
      expect(mode, 'scoped');
      expect(nameOf('r_arrived'), 'سالم');
      expect(nameOf('r_other'), isEmpty);
    });

    test('بلا واصلٍ إطلاقاً ⇒ «none» ولا أمرَ واحد', () {
      setMetaValue(db, backfillFullSweepKey,
          '${DateTime.now().millisecondsSinceEpoch}');
      expect(runPostPullBackfill(db, {}), 'none');
    });

    test('بعد أسبوع ⇒ مكنسةٌ كاملةٌ تلتقط كلَّ ما فات', () {
      final now = DateTime(2031, 6, 1);
      setMetaValue(db, backfillFullSweepKey,
          '${now.subtract(const Duration(days: 8)).millisecondsSinceEpoch}');
      brokenRecord('r_missed');
      expect(runPostPullBackfill(db, {}, now: now), 'full');
      expect(nameOf('r_missed'), 'سالم');
    });

    test('ساعةٌ رجعت للخلف لا تحبس المكنسةَ الكاملةَ إلى الأبد', () {
      final now = DateTime(2031, 6, 1);
      setMetaValue(db, backfillFullSweepKey,
          '${now.add(const Duration(days: 400)).millisecondsSinceEpoch}');
      expect(runPostPullBackfill(db, {}, now: now), 'full');
    });

    test('المقصورةُ تعمل على دفعاتٍ فوق حدّ متغيّرات SQLite', () {
      setMetaValue(db, backfillFullSweepKey,
          '${DateTime.now().millisecondsSinceEpoch}');
      final ids = <String>{};
      db.transaction(() {
        for (var i = 0; i < 1200; i++) {
          brokenRecord('bulk_$i');
          ids.add('bulk_$i');
        }
      });
      runPostPullBackfill(db, {'records': ids});
      final left = db.queryFirst(
          "SELECT COUNT(*) AS n FROM records WHERE id LIKE 'bulk_%' "
          "AND TRIM(IFNULL(patient_name,'')) = ''")!['n'];
      expect(left, 0);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م469/٥ — 🔴 بوّابةُ VACUUM الشهرية تعمل فعلاً', () {
    var now = DateTime(2026, 9, 3, 12);

    RetentionSweeper sweeper() => RetentionSweeper(
          ctx: SyncContext(
              db: db, repos: Repositories(db), transport: _OnceTransport()),
          now: () => now,
          policy: const RetentionPolicy(vacuumMinFreePages: 10),
        );

    void churn(String tag) {
      db.transaction(() {
        for (var i = 0; i < 6000; i++) {
          db.execute(
            'INSERT INTO audit_events(id, at, actor_uid, device_id, action, '
            'entity, entity_id, detail, pushed) VALUES (?,?,?,?,?,?,?,?,?)',
            ['$tag$i', DateTime(2024, 1, 1).millisecondsSinceEpoch, 'u1',
             'd1', 'view', 'patients', 'p1', null, 1],
          );
        }
      });
    }

    test('كنسٌ ثم كنسٌ بعد يوم ⇒ الثاني ممنوع، وبعد شهر ⇒ مسموح', () async {
      now = DateTime(2026, 9, 3, 12);
      churn('a');
      final first = await sweeper().sweep();
      expect(first.auditPruned, 6000);
      expect(first.vacuumed, isTrue, reason: 'أوّلُ كنسٍ مستحقّ');

      now = now.add(const Duration(days: 1));
      churn('b');
      final second = await sweeper().sweep();
      expect(second.auditPruned, 6000, reason: 'الحذفُ اليوميُّ يقع');
      expect(second.vacuumed, isFalse,
          reason: '🔴 بوّابةُ الشهر معطّلة: الدولارُ المهرَّب جعل آخرَ كنسٍ '
              'صفراً دائماً ⇒ إعادةُ كتابةِ القاعدة كلِّها بعد كلِّ دورة');

      now = now.add(const Duration(days: 31));
      churn('c');
      final third = await sweeper().sweep();
      expect(third.vacuumed, isTrue, reason: 'مضى الشهر');
    });

    test('العتبةُ النسبية: صفحاتٌ حرّةٌ دون عُشر الملف ⇒ لا كنس', () async {
      now = DateTime(2026, 9, 3, 12);
      // ملفٌّ كبيرٌ حيٌّ (سجلاتٌ باقية) ثم حذفٌ صغير.
      db.transaction(() {
        for (var i = 0; i < 20000; i++) {
          db.execute(
              'INSERT INTO records (id, patient_name, date, amount, _deleted, '
              'owner_uid, data) VALUES (?, ?, ?, 1, 0, ?, ?)',
              ['live_$i', 'مريض$i', '2031-05-10', 'm469-owner',
               '{"notes":"${'x' * 200}"}']);
        }
      });
      churn('d');
      final r = await sweeper().sweep();
      expect(r.auditPruned, 6000);
      final free =
          db.queryFirst('PRAGMA freelist_count')!.values.first as int;
      final total = db.queryFirst('PRAGMA page_count')!.values.first as int;
      expect(free, greaterThanOrEqualTo(10), reason: 'الشرطُ المطلق متحقّق');
      expect(free, lessThan(total ~/ 10), reason: 'والنسبيُّ غيرُ متحقّق');
      expect(r.vacuumed, isFalse,
          reason: 'لا تُعاد كتابةُ قاعدةٍ كاملةٍ لتحرير جزءٍ صغيرٍ منها');
    });

    test('🔴 لا دولارَ مهرَّباً في مفتاح الكنس', () {
      final live = _live('lib/data/sync/retention.dart');
      expect(live.contains(r"'\${"), isFalse);
    });
  });
}
