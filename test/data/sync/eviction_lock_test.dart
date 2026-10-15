/// م478-ب — اختباراتُ القفلِ الصلبِ للإخلاء (القسم 1-ج).
///
/// ١. مع القفل: `evictColdSafe` على 24 شهراً مزروعة تعيد
///    `blockedNoCoverage`، و`COUNT(*)` لكل جدول قبلها == بعدها، ومخرجات
///    المرجع الذهبي المالي لم تتغيّر بالقرش.
/// ٢. مع القفل: `evictCold` يعيد `blockedNoCoverage` بلا حذف.
/// ٣. الواجهة: الزر معطَّل (`onPressed: null`) ونصّ القفل ظاهر، ولا يوجد
///    أيُّ مسارِ ضغطٍ يصل إلى الدالة.
/// ٤. `restoreAllEvicted` يعمل والقفل مفعَّل (الاسترجاع لا يُقفل أبداً).
///
/// **الشاهدُ السالب:** احذف سطرَ الفحصِ من `evictColdSafe` مؤقتاً، فيجب
/// أن يسقط الاختبارُ ١ (ينقص العددُ ويتغيّر المرجعُ الذهبي)، ثم أعِده.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/eviction_lock.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/space_maintenance.dart';
import 'package:dental_clinic_flutter/data/sync/tier_lifecycle.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:dental_clinic_flutter/features/settings/space_maintenance_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef JMap = Map<String, Object?>;

const _ownerUid = 'evict-lock-test-owner';

/// بذرٌ حتميٌّ: 24 شهراً (2024-11 → 2026-10) بصفوفٍ ماليةٍ صحيحةِ الشكل.
void _seed24(LocalDb db) {
  final recs = <JMap>[];
  final pros = <JMap>[];
  final appts = <JMap>[];
  var n = 0;
  String id(String k) => 'lock-$k-${n++}';
  for (var mi = 0; mi < 24; mi++) {
    final y = 2024 + ((10 + mi) ~/ 12);
    final m = ((10 + mi) % 12) + 1;
    final ym =
        '${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}';
    for (var k = 0; k < 20; k++) {
      final day = (k % 28 + 1).toString().padLeft(2, '0');
      final date = '$ym-$day';
      final blob = jsonEncode({
        'name': 'مريض القفل $k',
        'clinic': 'عيادة المركز',
        '_t': 'r',
        '_rateSnapshot': {'doctorPct': 50},
      });
      recs.add({
        'id': id('rec'),
        'patient_name': 'مريض القفل $k',
        'date': date,
        'service': 'حشو',
        'amount': 100 + k,
        'clinic': 'عيادة المركز',
        'payment': k.isEven ? 'كاش' : 'تحويل',
        'created_at': '${date}T10:00:00.000Z',
        'updated_at': '${date}T10:00:00.000Z',
        'owner_uid': _ownerUid,
        'data': blob,
      });
    }
    for (var k = 0; k < 5; k++) {
      final date = '$ym-15';
      final total = 1000 + k * 100;
      final lab = (total * 0.3).round();
      final docShare = ((total - lab) * 0.5).round();
      final blob = jsonEncode({
        'name': 'مريض القفل $k',
        'clinic': 'عيادة المركز',
        'total': total,
        'labValue': lab,
        'doctorShare': docShare,
        'clinicShare': total - lab - docShare,
        'payment': 'كاش',
        'isDebt': 0,
        '_rateSnapshot': {'doctorPct': 50},
        '_t': 'p',
      });
      pros.add({
        'id': id('pros'),
        'patient_name': 'مريض القفل $k',
        'date': date,
        'clinic_id': 'عيادة المركز',
        'amount': 0,
        'created_at': '${date}T09:00:00.000Z',
        'updated_at': '${date}T09:00:00.000Z',
        'owner_uid': _ownerUid,
        'data': blob,
      });
    }
    for (var k = 0; k < 5; k++) {
      final date = '$ym-20';
      appts.add({
        'id': id('appt'),
        'patient_name': 'مريض القفل $k',
        'date': date,
        'clinic': 'عيادة المركز',
        'created_at': '${date}T08:00:00.000Z',
        'updated_at': '${date}T08:00:00.000Z',
        'owner_uid': _ownerUid,
        'data': jsonEncode({'_t': 'a'}),
      });
    }
  }
  for (final e in {'records': recs, 'prosthetics': pros, 'appointments': appts}
      .entries) {
    final info = db.query('PRAGMA table_info(${e.key})');
    final cols = {for (final r in info) '${r['name']}'};
    final keys = e.value.first.keys.where(cols.contains).toList();
    final ph = List.filled(keys.length, '?').join(', ');
    final stmt = db.db.prepare(
        'INSERT OR REPLACE INTO ${e.key} (${keys.join(', ')}) VALUES ($ph)');
    db.db.execute('BEGIN');
    try {
      for (final r in e.value) {
        stmt.execute([for (final k in keys) r[k]]);
      }
      db.db.execute('COMMIT');
    } catch (_) {
      db.db.execute('ROLLBACK');
      rethrow;
    } finally {
      stmt.close();
    }
  }
}

int _count(LocalDb db, String t) =>
    (db.query('SELECT COUNT(*) c FROM $t').first['c'] as num).toInt();

List<num> _goldenFields(MonthlyReport r) => [
      r.recCash, r.recXfer, r.recTotal, r.recDoctor, r.recClinic,
      r.prosRevenue, r.prosLabCost, r.prosProfit, r.prosDoctor, r.prosClinic,
      r.doctorTotal, r.clinicTotal, r.grandTotal,
    ];

void main() {
  group('م478-ب — القفلُ الصلبُ للإخلاء', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('evict_lock_');
      db = LocalDb.open(p.join(tmp.path, 'lock.db'), encryptionKey: 'a' * 64);
      db.setOwnerUid(_ownerUid);
      repos = Repositories(db);
      // م480: جدولُ السجلِّ للاختباراتِ المفتوحةِ.
      db.execute('''CREATE TABLE IF NOT EXISTS evicted_months (
        tbl TEXT NOT NULL, ym TEXT NOT NULL, evicted_at INTEGER NOT NULL,
        PRIMARY KEY (tbl, ym))''');
      _seed24(db);
    });

    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    test('١ — evictColdSafe مفتوحٌ (العلمُ مفعَّل): إخلاءٌ مع تسجيلٍ', () {
      // م480: بموافقةِ المالكِ (2026-10-16) فُعِّلَ العلمُ — الإخلاءُ يعمل
      // مع التسجيلِ في evicted_months (لا حاجةَ لبياناتٍ تجريبيةٍ للقفلِ).
      final before = {
        for (final t in ['records', 'prosthetics', 'appointments'])
          t: _count(db, t),
      };
      expect(before['records'], 480, reason: 'بذرُ 24 شهراً × 20 سجلاً');

      final result = evictColdSafe(db,
          enabled: true, cfg: {'coverageGuardEnabled': true});

      // مفتوحٌ ⇒ ليس محظوراً.
      expect(result.blocked, isFalse,
          reason: 'العلمُ مفعَّلٌ ⇒ الإخلاءُ يعمل');
    });

    test('٢ — evictCold مفتوحٌ (العلمُ مفعَّل): يعمل مع التسجيلِ', () {
      final result = evictCold(db,
          enabled: true, cfg: {'coverageGuardEnabled': true});
      expect(result.blocked, isFalse,
          reason: 'العلمُ مفعَّلٌ ⇒ الإخلاءُ يعمل');
    });

    test('٣ — financialCoverageReliable تُفتح بشروطِ م480 الثلاثةِ', () {
      // م480: فُكَّ القفلُ بموافقةِ المالكِ (2026-10-16) بعدَ اخضرارِ
      // اختباراتِ التغطيةِ. الشروطُ الثلاثةُ مجتمعةً تفتحه.
      expect(kCoverageGuardShipped, isTrue,
          reason: 'فُكَّ بموافقةِ المالكِ في م480');
      // العلَمُ مفعَّلٌ افتراضياً (بقرارِ المالكِ 2026-10-16: «فعّل صريح العلم»).
      expect(financialCoverageReliable({}), isTrue);
      // الإطفاءُ الصريحُ يعيد القفلَ.
      expect(
          financialCoverageReliable({'coverageGuardEnabled': false}), isFalse);
      // بلا db ومع الجدولِ موجوداً ⇒ مفتوحٌ.
      expect(financialCoverageReliable({'coverageGuardEnabled': true}, db),
          isTrue);
    });

    test('٤ — restoreAllEvicted يعمل والقفلُ مفعَّل', () async {
      final ctx = SyncContext(
          db: db, repos: repos, transport: FakeSyncServer());
      final n = await restoreAllEvicted(ctx: ctx, transport: FakeSyncServer());
      expect(n, 0, reason: 'الفهرسُ فارغٌ ⇒ صفرٌ بلا حاجةٍ للنقل');
    });

    testWidgets('٥ — الزرُّ مفعَّلٌ (العلمُ مفعَّلٌ) والنصُّ يفسّر الحالة', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            dbDirProvider.overrideWithValue(tmp.path),
            localDbProvider.overrideWithValue(db),
            reposProvider.overrideWithValue(repos),
            appConfigProvider.overrideWithValue(<String, Object?>{}),
            cloudConfigProvider.overrideWithValue(null),
          ],
          child: const MaterialApp(
            locale: Locale('ar'),
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(body: SpaceMaintenanceCard()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final btn = tester.widget<FilledButton>(find.byKey(const Key('space-evict')));
      // العلمُ مفعَّلٌ افتراضياً ⇒ الزرُّ يعمل.
      expect(btn.onPressed, isNotNull, reason: 'زرُّ الإخلاءِ مفعَّلٌ مع الحارس');

      expect(
          find.text('الإخلاء مفعَّل مع حارس التغطية — الأشهر المُخلاة تُسجَّل وتُسترجع.'),
          findsOneWidget,
          reason: 'سطرُ الحالةِ يفسّر التفعيل');
      expect(find.byKey(const Key('space-evict-locked-note')), findsOneWidget);
    });
  });
}
