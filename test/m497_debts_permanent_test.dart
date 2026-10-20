/// م497 (خطةُ الظهورِ الفوري) — **الديونُ دائمة** + فلترُ النطاق/الحالة.
///
/// ## ما يُثبَت هنا
/// ١) 🔴 **جدارُ الدوام**: دورةُ إخلاءٍ كاملةٍ (بارد + مجلوب) لا تمسّ ديناً —
///    مسدَّداً كان أو لا — والقراءةُ فوريةٌ من الجدولِ نفسِه.
/// ٢) فلترُ سنةٍ قديمةٍ (خارجَ النافذةِ الساخنة) ⇒ جلبُ نطاقِ م493 يجعل
///    النتائجَ **فعلاً معروضةً** لا فارغة.
/// ٣) «غير مسددة» افتراضُ العرضِ (v55) والمسددةُ تظهرُ باختيارها.
/// ٤) الشاشتان (هاتف/مكتب) تمرّان على المرشّحِ المشتركِ نفسِه — لا نسختين.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/db/local_tiers.dart'
    show kTieredTables;
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/eviction_lock.dart' show EvictOk;
import 'package:dental_clinic_flutter/data/sync/fake_server.dart'
    show FakeSyncServer, SrvRow;
import 'package:dental_clinic_flutter/data/sync/space_maintenance.dart'
    show evictColdSafe, kSpaceTables;
import 'package:dental_clinic_flutter/data/sync/tier_lifecycle.dart'
    show evictFetched, markTiers;
import 'package:dental_clinic_flutter/features/finance/debts_filters.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'm164_sync_device.dart' show FakeServerBundle;

var _n = 0;

void _seedDebt(
  FakeSyncServer s,
  String id,
  String date, {
  required bool paid,
  bool deleted = false,
}) {
  s.rows.putIfAbsent('debts', () => {})[id] = SrvRow(
    payload: {
      'id': id,
      'name': 'مدين $id',
      'phone': '09100000$id',
      'date': date,
      'clinic': 'الصفوة',
      'status': paid ? 'paid' : 'open',
      'total_amount': 300,
      'paid_amount': paid ? 300 : 50,
      'remaining': paid ? 0 : 250,
    },
    hlc: '100:0:${_n++}',
    deleted: deleted,
    clinicId: 'c1',
    serverSeq: _n++,
    txid: _n++,
  );
}

String _live(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

void main() {
  group('١ — 🔴 جدارُ دوامِ الديون', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m497_perm_');
      db = LocalDb.open(p.join(tmp.path, 'd.db'));
      repos = Repositories(db);
    });

    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    test('بنيوياً: الديونُ خارج طبقاتِ الإخلاءِ وخارج جداولِ المساحة', () {
      expect(kTieredTables, isNot(contains('debts')),
          reason: 'وسمُ الطبقاتِ قد يطالها فيُخلى دينٌ مفتوح');
      expect(kSpaceTables, isNot(contains('debts')),
          reason: 'إخلاءُ المساحةِ يقتطعُ «نسخةً» من الأشهرِ القديمة');
    });

    test('دورةُ إخلاءٍ كاملة ⇒ كلُّ الديونِ حاضرةٌ والقراءةُ فورية', () {
      final old = DateTime.now()
          .subtract(const Duration(days: 700))
          .millisecondsSinceEpoch;
      for (final (id, paid) in const [
        ('d-open', false),
        ('d-paid', true),
        ('d-open-2', false),
      ]) {
        repos.debts.upsertLocal({
          'id': id,
          'patient_id': 'p-$id',
          'name': 'مدين $id',
          'phone': '0910000$id',
          'date': '2024-01-15',
          'clinic': 'الصفوة',
          'status': paid ? 'paid' : 'open',
          'total_amount': 300,
          'paid_amount': paid ? 300 : 50,
          'remaining': paid ? 0 : 250,
        });
      }
      // صفوفٌ قديمةٌ قابلةٌ للإخلاء فعلاً (سجلٌّ + مريض) — كي لا يكون
      // الاختبارُ عابراً لقفلٍ أو لجدولٍ فارغ.
      repos.patients.upsertLocal({
        'id': 'p-old',
        'name': 'مريضٌ قديمٌ',
        'phone': '0911111111',
      });
      for (var i = 0; i < 3; i++) {
        repos.records.upsertLocal({
          'id': 'r$i',
          'patient_id': 'p-old',
          'name': 'مريضٌ قديمٌ',
          'clinic': 'الصفوة',
          'date': '2024-01-0${i + 1}',
          'service': 'كشف',
          'amount': 50,
        });
      }
      db.db.execute(
        'UPDATE patients SET _mod = ?, _dirty = 0, _tier = 1, _tier_at = ?',
        [old, old],
      );
      db.db.execute(
        'UPDATE records SET _mod = ?, _dirty = 0, _tier = 1, _tier_at = ?',
        [old, old],
      );
      markTiers(db);
      // rollups مطفأٌ كي تمرَّ البوابةُ ويحدثُ حذفٌ حقيقيٌّ (نمط م494-١ب).
      final ev = evictColdSafe(
        db,
        enabled: true,
        cfg: const {'rollupsEnabled': false},
      );
      expect(ev, isA<EvictOk>());
      expect((ev as EvictOk).freed, greaterThan(0),
          reason: 'لا حذفَ ⇒ «انتفاءُ الأذى» بلا اختبار');
      final fetched = evictFetched(db, enabled: true);
      expect(fetched, isA<int>());

      final all = db.query(
        "SELECT id, status FROM debts WHERE IFNULL(_deleted,0) = 0 "
        'ORDER BY id',
      );
      expect(
        [for (final r in all) '${r['id']}:${r['status']}'],
        ['d-open:open', 'd-open-2:open', 'd-paid:paid'],
        reason: '🔴 دينٌ اختفى بعد الإخلاء ⇒ «الديونُ دائمة» نُقض',
      );
      final unpaid = repos.debts.getUnpaidDebts();
      expect(unpaid.length, 2, reason: 'قراءةٌ فوريةٌ بلا إبطالِ ذاكرة');
      expect(
        {for (final d in unpaid) '${d['id']}'},
        {'d-open', 'd-open-2'},
      );
    });
  });

  group('٢ — فلتر النطاق: سنةٌ قديمةٌ خارج النافذة', () {
    test('جلبُ نطاقِ الديونِ يجعل سنة 2024 معروضةً لا فارغة', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      _seedDebt(b.server, 'old-open', '2024-03-05', paid: false);
      _seedDebt(b.server, 'old-paid', '2024-07-11', paid: true);
      _seedDebt(b.server, 'new-unpaid', '2025-06-01', paid: false);

      // جهازٌ فارغٌ لم يسحب النافذة بعد: النطاقُ القديمُ فارغٌ محلياً.
      expect(b.b.repos.debts.getAll(), isEmpty);
      expect(
        debtsLocalRangeEmpty(b.b.repos.debts.getAll(), '2024-01-01',
            '2024-12-31'),
        isTrue,
      );

      final merged = await b.b.engine.fetchRangeNow(
        entity: 'debts',
        from: '2024-01-01',
        to: '2024-12-31',
      );
      expect(merged, 2, reason: 'دينان فقط داخل النطاق');
      expect(debtsLocalRangeEmpty(b.b.repos.debts.getAll(), '2024-01-01',
          '2024-12-31'), isFalse);

      final old = applyDebtsFilters(
        b.b.repos.debts.getAll().cast<Map<String, Object?>>(),
        status: 'all',
        from: '2024-01-01',
        to: '2024-12-31',
      );
      expect(
        {for (final d in old) '${d['id']}'},
        {'old-open', 'old-paid'},
        reason: 'الفلترُ يعرضُ ما جُلب فعلاً',
      );
      // الافتراضُ «غير مسددة» يبقى: المسددةُ لا تظهرُ بلا اختيار.
      final unpaid = applyDebtsFilters(
        b.b.repos.debts.getAll().cast<Map<String, Object?>>(),
        from: '2024-01-01',
        to: '2024-12-31',
      );
      expect({for (final d in unpaid) '${d['id']}'}, {'old-open'});
      // دين 2025 خارج النطاق لا يظهر.
      expect(
        [
          for (final d in applyDebtsFilters(
            b.b.repos.debts.getAll().cast<Map<String, Object?>>(),
            status: 'all',
            from: '2024-01-01',
            to: '2024-12-31',
          ))
            '${d['id']}'
        ],
        isNot(contains('new-unpaid')),
      );
    });
  });

  group('٣ — الحالةُ الافتراضيةُ والمرشّحُ المشترك', () {
    test('غير مسددة افتراضاً؛ paid/all عند الطلب؛ النطاقُ حدّان ضمناً', () {
      final rows = <Map<String, Object?>>[
        {'id': 'a', 'date': '2024-01-01', 'status': 'open', 'name': 'أ'},
        {'id': 'b', 'date': '2024-12-31', 'status': 'paid', 'name': 'ب'},
        {'id': 'c', 'date': '2025-01-01', 'status': 'open', 'name': 'ج'},
        {'id': 'x', 'date': '', 'status': 'open', 'name': 'بلا تاريخ'},
      ];
      expect(
        [for (final d in applyDebtsFilters(rows)) d['id']],
        ['a', 'c', 'x'],
      );
      expect(
        [for (final d in applyDebtsFilters(rows, status: 'paid')) d['id']],
        ['b'],
      );
      expect(
        [
          for (final d in applyDebtsFilters(rows,
              status: 'all', from: '2024-01-01', to: '2024-12-31'))
            d['id']
        ],
        ['a', 'b'],
        reason: 'الطرفان ضمناً، والصفُّ بلا تاريخٍ يسقط',
      );
    });

    test('الشاشتان تستعملان المرشّحَ المشترك (لا نسختين تتباعدان)', () {
      for (final f in const [
        'lib/features/finance/debts_section.dart',
        'lib/features/desktop/screens/debts_desktop.dart',
      ]) {
        final live = _live(f);
        expect(live.contains('applyDebtsFilters'), isTrue,
            reason: '$f لا يمرّ على المرشّحِ المشترك');
        expect(live.contains("if (d['status'] != 'paid') d"), isFalse,
            reason: '🔴 $f أعاد حبسَ المسددةِ بدل فلترِ الحالة');
      }
    });
  });
}
