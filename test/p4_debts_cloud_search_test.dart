/// ف4/الديون — **بحثُ الديون السحابيّ للعرض فقط** (جلسةٌ + توأمٌ مزيَّف).
///
/// ## ما يُثبت هنا
///
///   ١) الصفوفُ للعرض: البحثُ والمزيدُ **لا يكتبان** في القاعدة المحلية —
///      عددُ المرضى والديون محلياً لا يتغيّر.
///   ٢) 20 ثم 20 ثم الباقي — **بلا تكرار** وبترتيبٍ ثابت (تاريخ↓ ثم معرّف↑)،
///      وشاهدٌ سالب: خادمٌ يعيد الصفحةَ نفسَها لا يضاعف الصفوف.
///   ٣) مرشِّحُ الحالة (unpaid/partial/paid/open) والحالةُ المشتقّة.
///   ٤) «تعذّر الوصول» ≠ «لا نتائج».
///   ٥) الردُّ القديمُ يُسقط (كتابةٌ سريعة).
///   ٦) الأرقامُ الآمنة: أرقامٌ عربيةٌ هندية/فارسية · فاصلُ آلاف · نصٌّ ⇒ صفر.
///   ٧) جلبُ مدى تاريخٍ بلا اسم — شاملُ الطرفين.
///
/// ⚠️ التواريخُ مشتقّةٌ من أصلٍ ثابت (لا ساعةَ حائط) فلا يتأثّر بتبدّل اليوم.
library;

import 'dart:async';
import 'dart:io';

import 'package:dental_clinic_flutter/data/cloud/debts_cloud_fake.dart';
import 'package:dental_clinic_flutter/data/cloud/debts_cloud_transport.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/finance/debts_cloud_search.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

String _day(int i) {
  final d = DateTime.utc(2026, 1, 1).add(Duration(days: i));
  return '${d.year}-${d.month.toString().padLeft(2, '0')}'
      '-${d.day.toString().padLeft(2, '0')}';
}

/// 45 دَيناً لـ«أحمد» (تاريخان لكلِّ يومٍ أحياناً ⇒ تعادلٌ يفكّه المعرّف)
/// + 5 لـ«سارة». الحالاتُ متناوبة، وصفٌّ واحدٌ بلا حالةٍ مكتوبة.
FakeDebtsCloudSearch _seeded() {
  final debts = <FakeServerDebt>[];
  for (var i = 0; i < 45; i++) {
    final st = ['unpaid', 'partial', 'paid'][i % 3];
    debts.add(FakeServerDebt(
      id: 'd-a-${i.toString().padLeft(3, '0')}',
      clinicId: i.isEven ? 'A' : 'B',
      payload: {
        'name': 'أحمد علي ${i ~/ 2}',
        'patient_id': 'pid-a-${i ~/ 2}',
        'date': _day(i ~/ 2), // يومان يتشاركان التاريخ ⇒ تعادل
        'totalAmount': 100,
        'paidAmount': st == 'unpaid' ? 0 : (st == 'partial' ? 40 : 100),
        'remaining': st == 'unpaid' ? 100 : (st == 'partial' ? 60 : 0),
        'status': st,
        'type': 'regular',
      },
    ));
  }
  for (var i = 0; i < 5; i++) {
    debts.add(FakeServerDebt(
      id: 'd-s-$i',
      payload: {
        'name': 'سارة محمد',
        'clinic': 'A',
        'date': _day(40 + i),
        // أرقامٌ بأشكالٍ شاذّة يجب أن تُقرأ بلا رمي.
        'totalAmount': '١٥٠',
        'paidAmount': i == 0 ? 'غير رقم' : '۵۰',
        'status': 'partial',
      },
    ));
  }
  // صفٌّ بلا حالةٍ مكتوبة: المتبقي صفرٌ والإجماليُّ موجب ⇒ «مسدَّد» مشتقّة.
  debts.add(const FakeServerDebt(
    id: 'd-x-derived',
    payload: {
      'name': 'خالد مشتق',
      'date': '2026-02-10',
      'totalAmount': 80,
      'paidAmount': 80,
      'remaining': 0,
    },
  ));
  // محذوفٌ لا يظهر أبداً.
  debts.add(const FakeServerDebt(
    id: 'd-x-deleted',
    deleted: true,
    payload: {'name': 'أحمد محذوف', 'date': '2026-01-05', 'totalAmount': 1},
  ));
  return FakeDebtsCloudSearch(
    debts: debts,
    patients: [
      {'id': 'pid-a-0', 'name': 'أحمد علي 0', 'file_code': '101AB'},
    ],
  );
}

void main() {
  group('ف4 — بحثُ الديون السحابيّ (عرضٌ فقط)', () {
    test('١ — صفوفُ عرضٍ فقط: لا يتغيّر عددُ المرضى ولا الديون محلياً',
        () async {
      final tmp = Directory.systemTemp.createTempSync('p4_cloud_');
      final db = LocalDb.open(p.join(tmp.path, 'd.db'));
      addTearDown(() {
        db.close();
        tmp.deleteSync(recursive: true);
      });
      final repos = Repositories(db);
      repos.patients.upsertLocal(<String, Object?>{'id': 'محلي', 'name': 'محلي'});
      repos.debts.upsertLocal(<String, Object?>{
        'id': 'local-d', 'name': 'محلي', 'patient_name': 'محلي',
        'clinic': 'A', 'total_amount': 10, 'paid_amount': 0, 'remaining': 10,
      });
      final patientsBefore = repos.patients.getAll().length;
      final debtsBefore = repos.debts.getAll().length;

      final fake = _seeded();
      final s = DebtsCloudSearchSession(fake);
      await s.search(const DebtsCloudCriteria(q: 'أحمد'));
      await s.more();

      expect(s.rows, hasLength(40));
      expect(s.rows.every((r) => r.patientName.contains('أحمد')), isTrue);
      expect(s.rows.any((r) => r.id == 'd-x-deleted'), isFalse);
      expect(repos.patients.getAll().length, patientsBefore,
          reason: '🔴 البحثُ السحابيُّ أنشأ مريضاً محلياً (استيرادٌ صامت)');
      expect(repos.debts.getAll().length, debtsBefore,
          reason: '🔴 البحثُ السحابيُّ دمج ديوناً في القاعدة');
      // رقمُ الملف من صفِّ المريض بالمعرّف (صفّا «أحمد علي 0» أقدمُ الصفوف).
      await s.search(const DebtsCloudCriteria(q: 'أحمد علي 0'));
      expect(s.rows, hasLength(2));
      expect(s.rows.every((r) => r.fileCode == '101AB'), isTrue);
      expect(repos.patients.getAll().length, patientsBefore);
    });

    test('٢ — 20 ثم 20 ثم 5: بلا تكرارٍ وبترتيبٍ ثابت', () async {
      final s = DebtsCloudSearchSession(_seeded());
      await s.search(const DebtsCloudCriteria(q: 'احمد')); // تطبيعُ الهمزة
      expect(s.rows, hasLength(20));
      expect(s.hasMore, isTrue);
      await s.more();
      expect(s.rows, hasLength(40));
      await s.more();
      expect(s.rows, hasLength(45));
      expect(s.hasMore, isFalse);
      expect({for (final r in s.rows) r.id}, hasLength(45),
          reason: '🔴 صفٌّ تكرّر بين الصفحات');
      for (var i = 1; i < s.rows.length; i++) {
        final a = s.rows[i - 1], b = s.rows[i];
        final c = b.date.compareTo(a.date);
        expect(c < 0 || (c == 0 && b.id.compareTo(a.id) > 0), isTrue,
            reason: 'الترتيبُ ليس (تاريخ↓، معرّف↑) عند ${b.id}');
      }
      // «المزيد» بعد النهاية لا يسأل الخادمَ ولا يضيف شيئاً.
      await s.more();
      expect(s.rows, hasLength(45));
    });

    test('٢ب — 🔴 شاهدٌ سالب: خادمٌ يتجاهل الـkeyset لا يضاعف الصفوف',
        () async {
      final s = DebtsCloudSearchSession(_SamePageTransport(_seeded()));
      await s.search(const DebtsCloudCriteria(q: 'أحمد'));
      await s.more();
      expect(s.rows, hasLength(20),
          reason: '🔴 الصفحةُ نفسُها أُضيفت مرّتين');
    });

    test('٣ — مرشِّحُ الحالة والحالةُ المشتقّة', () async {
      // The session reserves one transport row for lookahead (49 + 1 <= 50).
      final s = DebtsCloudSearchSession(_seeded(), pageSize: 49);
      await s.search(const DebtsCloudCriteria(q: 'أحمد', status: 'partial'));
      expect(s.rows, hasLength(15));
      expect(s.rows.every((r) => r.status == 'partial'), isTrue);

      await s.search(const DebtsCloudCriteria(q: 'أحمد', status: 'open'));
      expect(s.rows, hasLength(30));
      expect(s.rows.any((r) => r.status == 'paid'), isFalse);

      await s.search(const DebtsCloudCriteria(q: 'خالد', status: 'paid'));
      expect(s.rows.single.id, 'd-x-derived',
          reason: 'صفٌّ بلا حالةٍ ومتبقّيه صفر يجب أن يُشتقّ «مسدَّداً»');

      // العيادة: clinic_id وإلا payload.clinic.
      await s.search(const DebtsCloudCriteria(q: 'أحمد', clinic: 'A'));
      expect(s.rows.every((r) => r.clinic == 'A'), isTrue);
      expect(s.rows, hasLength(23));
    });

    test('٤ — «تعذّر الوصول» ≠ «لا نتائج»', () async {
      final fake = _seeded()..failWith = const SocketException('offline');
      final s = DebtsCloudSearchSession(fake);
      await s.search(const DebtsCloudCriteria(q: 'أحمد'));
      expect(s.error, isTrue);
      expect(s.noResults, isFalse,
          reason: '🔴 الفشلُ ظهر كأنه «لا نتائج»');

      fake.failWith = null;
      await s.search(const DebtsCloudCriteria(q: 'لا أحد بهذا الاسم'));
      expect(s.error, isFalse);
      expect(s.noResults, isTrue);

      final none = DebtsCloudSearchSession(null);
      await none.search(const DebtsCloudCriteria(q: 'أحمد'));
      expect(none.error, isTrue, reason: 'بلا قناةٍ سحابية ⇒ تعذّر لا فراغ');

      // معاييرُ غيرُ كافية ⇒ لا سؤالَ ولا «لا نتائج».
      final callsBefore = fake.calls;
      final idle = DebtsCloudSearchSession(fake);
      await idle.search(const DebtsCloudCriteria(q: 'أ'));
      expect(fake.calls, callsBefore);
      expect(idle.searched, isFalse);
      expect(idle.noResults, isFalse);
    });

    test('٥ — الردُّ القديمُ يُسقط', () async {
      final fake = _seeded();
      final s = DebtsCloudSearchSession(fake);
      final gate = Completer<void>();
      fake.gate = gate;
      final slow = s.search(const DebtsCloudCriteria(q: 'أحمد'));
      fake.gate = null;
      await s.search(const DebtsCloudCriteria(q: 'سارة'));
      gate.complete();
      await slow;
      expect(s.rows, isNotEmpty);
      expect(s.rows.every((r) => r.patientName.contains('سارة')), isTrue,
          reason: '🔴 ردُّ بحثٍ سابقٍ كتب فوق نتائج البحث الأحدث');
      expect(s.loading, isFalse);
    });

    test('٦ — الأرقامُ الآمنة (عربية/فارسية/فواصل/نصّ)', () async {
      expect(safeDebtNum('١٥٠'), 150);
      expect(safeDebtNum('۲٫۵'), 2.5);
      expect(safeDebtNum('1,250'), 1250);
      expect(safeDebtNum('١٬٢٥٠'), 1250);
      expect(safeDebtNum('غير رقم'), 0);
      expect(safeDebtNum(null), 0);
      expect(safeDebtNum(12.75), 12.75);

      final s = DebtsCloudSearchSession(_seeded());
      await s.search(const DebtsCloudCriteria(q: 'سارة'));
      expect(s.rows, hasLength(5));
      for (final r in s.rows) {
        expect((r.total * 100).round(), 15000);
      }
      final bad = s.rows.firstWhere((r) => r.id == 'd-s-0');
      expect(bad.paid, 0, reason: 'نصٌّ غيرُ رقميٍّ يُقرأ صفراً لا يرمي');
      expect((bad.remaining * 100).round(), 15000);
    });

    test('٧ — جلبُ مدى تاريخٍ بلا اسم: شاملُ الطرفين', () async {
      // All six expected dates fit without exceeding the 49 + 1 page contract.
      final s = DebtsCloudSearchSession(_seeded(), pageSize: 49);
      await s.search(DebtsCloudCriteria(from: _day(3), to: _day(5)));
      expect(s.rows, isNotEmpty);
      expect(
          s.rows.every((r) =>
              r.date.compareTo(_day(3)) >= 0 && r.date.compareTo(_day(5)) <= 0),
          isTrue);
      expect(s.rows.any((r) => r.date == _day(3)), isTrue);
      expect(s.rows.any((r) => r.date == _day(5)), isTrue);
      // 3 أيامٍ × دَينان لكلِّ يوم.
      expect(s.rows, hasLength(6));
    });

    test('٨ — معاملاتُ النداء: زوجُ الـkeyset والحدُّ يُقصّ إلى 50', () async {
      const q = DebtsCloudQuery(q: ' أحمد ', afterId: 'x', limit: 500);
      final m = q.toRpcParams();
      expect(m['p_q'], 'أحمد');
      expect(m['p_after_id'], 'x');
      expect(m['p_after_date'], '', reason: 'صفٌّ بلا تاريخٍ يُمثَّل بـ""');
      expect(const DebtsCloudQuery().toRpcParams()['p_after_date'], isNull);
      final fake = _seeded();
      final big = await fake.searchDebts(
          const DebtsCloudQuery(q: 'أحمد', limit: 500));
      expect(big, hasLength(45));
      final tiny = await fake.searchDebts(
          const DebtsCloudQuery(q: 'أحمد', limit: 0));
      expect(tiny, hasLength(1), reason: 'الحدُّ يُقصّ إلى 1..50');
    });
  });
}

/// خادمٌ معيبٌ يُعيد الصفحةَ الأولى دائماً (يتجاهل الـkeyset).
class _SamePageTransport implements DebtsCloudSearchTransport {
  _SamePageTransport(this._inner);
  final DebtsCloudSearchTransport _inner;

  @override
  Future<List<DebtCloudRow>> searchDebts(DebtsCloudQuery query) =>
      _inner.searchDebts(DebtsCloudQuery(
        q: query.q,
        from: query.from,
        to: query.to,
        status: query.status,
        clinic: query.clinic,
        limit: query.limit,
      ));
}
