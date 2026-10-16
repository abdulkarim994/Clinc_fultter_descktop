/// م486 — اختباراتُ المُرحِّلِ التلقائيِّ الهادئ (`runAutoEvict`).
///
/// 1. كلُّ بوابةٍ وحدَها تمنع التنفيذ (البواباتُ ١..٧، مع بوابةٍ فرعيةٍ
///    للاتصال).
/// 2. الشهرُ الباردُ بلا لقطةٍ لا يُخلى (البوابةُ ٦) ويبقى صفُّه.
/// 3. **التطابقُ الذهبيُّ**: أرقامُ الأرباح بعد الإخلاء == قبلَه بالقرش.
/// 4. دينٌ مفتوحٌ عمرُه ٥ سنواتٍ ومريضُه يبقيان.
/// 5. الانقطاعُ في منتصفِ دفعةٍ لا يُفسدُ شيئاً، ويكتملُ العملُ لاحقاً.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/core/money.dart' show toCents;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/auto_evictor.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart'
    show mergeRow, setMetaValue;
import 'package:dental_clinic_flutter/data/sync/pull.dart'
    show archiveHorizonKey, pullResumeKey;
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:dental_clinic_flutter/features/finance/profits_source.dart';
import 'package:dental_clinic_flutter/features/finance/rollups_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// نقلٌ مزيّفٌ يجيبُ `monthFingerprints` من **الصفوفِ المحليةِ** نفسِها
/// (بصمةٌ مطابقةٌ لـ`localFingerprint`) — فيُختم محليّاً بلا خادم، ويتحقّق
/// المسارُ الخادميُّ في `sealColdMonths`.
class _FpTransport implements SyncTransport, MonthFingerprintsTransport {
  _FpTransport(this.db);
  final LocalDb db;

  @override
  Future<List<Map<String, Object?>>> monthFingerprints(
      String from, String to) async {
    final months = <String>{};
    for (final t in const ['records', 'prosthetics']) {
      try {
        for (final r in db.query(
            "SELECT DISTINCT substr(date, 1, 7) ym FROM $t "
            'WHERE date IS NOT NULL')) {
          final ym = '${r['ym'] ?? ''}';
          if (ym.length == 7 && ym.compareTo(from) >= 0 && ym.compareTo(to) <= 0) {
            months.add(ym);
          }
        }
      } catch (_) {}
    }
    final out = <Map<String, Object?>>[];
    for (final m in months) {
      final f = localFingerprint(db, m).toMap();
      f['month'] = m;
      out.add(f);
    }
    return out;
  }

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async => const [];

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async =>
      const PullPage(rows: [], safe: 0);
}

class _Dev {
  _Dev._(this.tmp, this.db, this.repos, this.transport, this.ctx);

  final Directory tmp;
  final LocalDb db;
  final Repositories repos;
  final _FpTransport transport;
  final SyncContext ctx;

  factory _Dev.create() {
    final tmp = Directory.systemTemp.createTempSync('m486_auto_');
    final db = LocalDb.open(p.join(tmp.path, 'd.db'));
    db.setOwnerUid('owner-486');
    final repos = Repositories(db);
    final tr = _FpTransport(db);
    final ctx = SyncContext(
      db: db,
      repos: repos,
      transport: tr,
      isOnline: () => true,
    );
    return _Dev._(tmp, db, repos, tr, ctx);
  }

  void dispose() {
    db.close();
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  }
}

/// يبذر إعداداتِ التطبيقِ (`doctorPct=50` كي تكون النسبةُ الفعالةُ ٥٠).
void _seedConfig(
  Repositories repos,
  LocalDb db, {
  bool auto = true,
  bool hot = true,
  bool rollups = true,
}) {
  repos.settings.set('app.config', {
    'autoEvictEnabled': auto,
    'hotWindowEnabled': hot,
    'rollupsEnabled': rollups,
    'doctorPct': 50,
  });
  db.execute('UPDATE settings SET _dirty = 0');
}

/// يبذر سجلاً في `records` مباشرةً (بياناتُ الهويةِ والعيادةِ والهاتفِ في
/// حمولة `data` كما يتوقّعها حرسُ البقاء).
void _seedRecord(
  LocalDb db,
  String id,
  String date, {
  num amount = 100,
  String name = 'مريض',
  String clinic = 'عيادة المركز',
  String phone = '0910000001',
  int mod = 0,
  int dirty = 0,
}) {
  db.execute(
    'INSERT OR REPLACE INTO records '
    '(id, date, amount, clinic, patient_name, data, owner_uid, _mod, _dirty, '
    '_deleted) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0)',
    [
      id,
      date,
      amount,
      clinic,
      name,
      jsonEncode({
        'payment': 'كاش',
        'service': 'حشو',
        'name': name,
        'phone': phone,
      }),
      'owner-486',
      mod,
      dirty,
    ],
  );
}

int _oldMod() => DateTime(2023, 4, 1).millisecondsSinceEpoch;

/// التقريرُ الحيُّ لشهرٍ — نفسُ استعلاماتِ `_reportInputs` (مع دمجِ الحمولة).
MonthlyReport _live(LocalDb db, String ym) {
  List<Map<String, Object?>> rows(String t, String where) {
    try {
      return [
        for (final r in db.query('SELECT * FROM $t WHERE $where'))
          mergeRow(r)!,
      ];
    } catch (_) {
      return const [];
    }
  }

  return getMonthlyReport(
    rows('records', "substr(date, 1, 7) = '$ym' AND IFNULL(_deleted,0)=0"),
    rows('prosthetics', "substr(date, 1, 7) = '$ym' AND IFNULL(_deleted,0)=0"),
    rows('debts', 'IFNULL(_deleted,0)=0'),
    ym,
    50,
  );
}

const _months = ['2023-01', '2023-02', '2023-03'];

void _seedHistory(LocalDb db) {
  const patients = {
    'a': ['مريض أ', '0910000001'],
    'b': ['مريض ب', '0910000002'],
    'c': ['مريض ج', '0910000003'],
  };
  final amounts = {
    'a': [100, 200, 300],
    'b': [110, 210, 310],
    'c': [120, 220, 320],
  };
  patients.forEach((k, meta) {
    for (var i = 0; i < _months.length; i++) {
      _seedRecord(
        db,
        'rec-$k-$i',
        '${_months[i]}-05',
        amount: amounts[k]![i],
        name: meta[0],
        phone: meta[1],
        mod: _oldMod(),
      );
    }
  });
}

void main() {
  group('م486 — المُرحِّلُ التلقائي', () {
    late _Dev dev;

    setUp(() {
      resetAutoEvictForTest();
      autoEvictUserIdle = true; // الاختباراتُ تحاكي الخمول.
      dev = _Dev.create();
      _seedConfig(dev.repos, dev.db);
    });

    tearDown(() {
      dev.dispose();
      resetAutoEvictForTest();
    });

    test('١ — الأعلامُ الثلاثةُ: كلٌّ وحدَه يمنع (flags)', () async {
      for (final off in [
        ('autoEvictEnabled', false, true, true),
        ('hotWindowEnabled', true, false, true),
        ('rollupsEnabled', true, true, false),
      ]) {
        _seedConfig(dev.repos, dev.db,
            auto: off.$2, hot: off.$3, rollups: off.$4);
        final r = await runAutoEvict(dev.ctx);
        expect(r.stopped, 'flags', reason: off.$1);
        expect(r.freed, 0, reason: off.$1);
      }
    });

    test('٢ — بوابةُ ٧ أيامٍ: خلالَ المدةِ ⇒ interval، وبعدها يمرّ', () async {
      setMetaValue(
          dev.db, autoEvictLastKey, '${DateTime.now().millisecondsSinceEpoch}');
      final r = await runAutoEvict(dev.ctx);
      expect(r.stopped, 'interval');
      expect(r.freed, 0);

      final eightDaysAgo = DateTime.now()
          .subtract(const Duration(days: 8))
          .millisecondsSinceEpoch;
      setMetaValue(dev.db, autoEvictLastKey, '$eightDaysAgo');
      final r2 = await runAutoEvict(dev.ctx);
      expect(r2.stopped, isNot('interval'));
    });

    test('٣ — صفٌّ متسخٌ في جدولٍ آخرَ ⇒ dirty', () async {
      // جدولٌ بعيدٌ عن `records` — يثبتُ أنّ الفحصَ **كلُّ** الجداول.
      dev.repos.appointments.upsertLocal({
        'id': 'ap-dirty',
        'patient_name': 'مريض آخر',
        'date': '2026-10-10',
        'time': '10:00',
      });
      final r = await runAutoEvict(dev.ctx);
      expect(r.stopped, 'dirty');
      expect(r.freed, 0);
    });

    test('٣ب — غيرُ متصلٍ ⇒ offline', () async {
      final offline = SyncContext(
        db: dev.db,
        repos: dev.repos,
        transport: dev.transport,
        isOnline: () => false,
      );
      final r = await runAutoEvict(offline);
      expect(r.stopped, 'offline');
      expect(r.freed, 0);
    });

    test('٤ — علامةُ استئنافِ السحبِ معلّقةٌ ⇒ pull', () async {
      setMetaValue(dev.db, pullResumeKey, 'tx:5:seq:9');
      final r = await runAutoEvict(dev.ctx);
      expect(r.stopped, 'pull');
      expect(r.freed, 0);
    });

    test('٥ — أفقُ الأرشيف > 0 ⇒ horizon', () async {
      setMetaValue(dev.db, archiveHorizonKey, '5');
      final r = await runAutoEvict(dev.ctx);
      expect(r.stopped, 'horizon');
      expect(r.freed, 0);
    });

    test('٧ — المستخدمُ نشطٌ ⇒ active', () async {
      autoEvictUserIdle = false;
      final r = await runAutoEvict(dev.ctx);
      expect(r.stopped, 'active');
      expect(r.freed, 0);
    });

    test('٦ — شهرٌ باردٌ بلا لقطةٍ (حديثٌ تاريخاً) لا يُخلى ⇒ noRollup',
        () async {
      final now = DateTime.now();
      final ym = '${now.year}-${now.month.toString().padLeft(2, '0')}';
      // تاريخٌ داخلَ النافذةِ (فلا يُختم) لكن `_mod` قديم (فيُوسم بارداً).
      _seedRecord(
        dev.db,
        'rec-recent',
        '$ym-05',
        name: 'مريض حديث',
        mod: now.subtract(const Duration(days: 400)).millisecondsSinceEpoch,
      );

      final r = await runAutoEvict(dev.ctx);
      expect(r.stopped, 'noRollup');
      expect(r.freed, 0);
      expect(rollupFor(dev.db, ym), isNull, reason: 'لا لقطةَ للشهرِ الحديث');
      final kept = dev.db
          .query("SELECT COUNT(*) c FROM records WHERE id='rec-recent'")
          .first['c'];
      expect((kept as num).toInt(), 1, reason: 'الصفُّ بلا لقطةٍ لا يُخلى');
    });

    test('٣-ذهبي: الأرباحُ لكلِّ السنواتِ لا تتغيّر بعد الإخلاء', () async {
      _seedHistory(dev.db);

      final before = <String, MonthlyReport>{
        for (final m in _months) m: _live(dev.db, m),
      };

      final r = await runAutoEvict(dev.ctx);
      expect(r.stopped, '');
      expect(r.freed, greaterThan(0), reason: 'بقيت صفوفٌ باردةٌ نظيفة');

      for (final m in _months) {
        final h = monthReportHybrid(
          dev.db,
          m,
          liveComputer: () => before[m]!,
          rollupsEnabled: true,
        );
        expect(h.status, HybridStatus.sealed, reason: '$m: لقطةٌ مختومة');
        expect(toCents(h.report!.grandTotal), toCents(before[m]!.grandTotal),
            reason: '$m: الإجمالي');
        expect(toCents(h.report!.doctorTotal), toCents(before[m]!.doctorTotal),
            reason: '$m: حصةُ الطبيب');
        expect(toCents(h.report!.clinicTotal), toCents(before[m]!.clinicTotal),
            reason: '$m: حصةُ العيادة');
      }
    });

    test('٤ — دينٌ مفتوحٌ عمرُه ٥ سنواتٍ ومريضُه يبقيان', () async {
      dev.repos.patients.upsertLocal({
        'id': 'pat-old',
        'name': 'مريض دين',
        'phone': '0912222222',
      });
      dev.repos.debts.upsertLocal({
        'id': 'debt-old',
        'patient_name': 'مريض دين',
        'total_amount': 5000,
        'paid_amount': 0,
        'remaining': 5000,
        'status': 'open',
        'date': '2021-05-01',
      });
      dev.db.execute("UPDATE patients SET _dirty=0 WHERE id='pat-old'");
      dev.db.execute("UPDATE debts SET _dirty=0 WHERE id='debt-old'");

      final r = await runAutoEvict(dev.ctx);
      expect(r.stopped, '');

      final debt = dev.db
          .query("SELECT status FROM debts WHERE id='debt-old'");
      expect(debt.length, 1, reason: 'الدينُ المفتوحُ يبقى');
      expect('${debt.first['status']}', 'open');
      final pat = dev.db
          .query("SELECT COUNT(*) c FROM patients WHERE id='pat-old'")
          .first['c'];
      expect((pat as num).toInt(), 1, reason: 'مريضُ الدينِ يبقى');
    });

    test('٥ — الانقطاعُ منتصفَ الدفعةِ آمنٌ ويكتملُ لاحقاً', () async {
      _seedHistory(dev.db);
      final before = <String, MonthlyReport>{
        for (final m in _months) m: _live(dev.db, m),
      };

      autoEvictBatchHook = (batch) {
        if (batch == 1) throw StateError('انقطاعٌ متعمَّد');
      };
      await expectLater(
        runAutoEvict(dev.ctx),
        throwsA(isA<StateError>()),
      );
      autoEvictBatchHook = null;

      // القاعدةُ سليمةٌ، واللقطاتُ مختومةٌ (لا نقصَ صامتاً).
      final integ = dev.db.query('PRAGMA integrity_check').first.values.first;
      expect('$integ', 'ok');

      for (final m in _months) {
        final h = monthReportHybrid(
          dev.db,
          m,
          liveComputer: () => before[m]!,
          rollupsEnabled: true,
        );
        expect(h.status, HybridStatus.sealed, reason: '$m بعد الانقطاع');
        expect(toCents(h.report!.grandTotal), toCents(before[m]!.grandTotal));
      }

      // إعادةُ التشغيلِ تكتملُ (لم تُسجَّل بوابةُ آخرِ تشغيلٍ).
      final r2 = await runAutoEvict(dev.ctx);
      expect(r2.stopped, '');
      expect(r2.freed, 0, reason: 'لا شيءَ باردٌ متبقٍّ يُخلى');
    });
  });
}
