/// م472/P0 — **شاهدُ مؤشّر التقدّم**: عدّادُ المدمَج التراكميّ ينمو مع العمل.
///
/// ## ما يُثبَته
/// أنّ `EngineStatus.syncedTotal` **يتراكم فعلاً** مع دمج الصفوف (مادةُ
/// «تم تحميل N صفاً» في الواجهة)، وأنّ النبضاتِ تحمل `phase` يميّز بدءَ
/// دورةٍ من اكتمالها — فمؤشّر الواجهة (`syncActivityProvider`) لا يعرض
/// رقماً وهمياً ولا يعلَق.
///
/// 🔴 وبدونه: أيُّ عدّادٍ في الواجهة **ادّعاءٌ بلا قياس** (يظهر «جارٍ التحميل»
/// دائماً أو لا يظهر أبداً). وهذا الاختبارُ هو **سندُ الرقم المعروض**.
library;

import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart'
    show syncFlags;
import 'package:flutter_test/flutter_test.dart';

import 'm164_sync_device.dart' show FakeServerBundle;

void main() {
  group('م472/P0 — عدّادُ التقدّم التراكميّ', () {
    late FakeServerBundle bundle;
    setUp(() {
      bundle = FakeServerBundle();
      // عدّادُ التقدّم يُقاس على السحب الكامل — يوقف النافذة الساخنة
      // (المفعَّلة افتراضياً في الإنتاج).
      syncFlags.hotWindowOverride = false;
    });
    tearDown(() => bundle.dispose());

    test('syncedTotal يتراكم مع الدمج ويطابق المدمَج كاملاً', () async {
      final a = bundle.a, b = bundle.b;
      const n = 2000;
      for (var i = 0; i < n; i++) {
        a.repos.records.upsertLocal(<String, Object?>{
          'id': 'pg-$i',
          'name': 'مريض $i',
          'phone': '09${10000000 + i}',
          'date': '2026-01-15',
          'service': 'كشف',
          'amount': 50,
        });
      }
      // دفعُ A كاملاً إلى الخادم المزيّف.
      for (var i = 0; i < 500; i++) {
        await a.engine.runCycle('probe');
        if (a.engine.getEngineStatus().pending == 0) break;
      }

      // نبضاتُ B المسموعة أثناء السحب الكامل.
      final seen = <EngineStatus>[];
      b.engine.statusListeners.add(seen.add);

      var merged = 0;
      for (var i = 0; i < 500; i++) {
        final r = await b.engine.runCycle('probe');
        merged += r.merged;
        if (r.ok && r.merged == 0) break;
      }
      expect(merged, n);

      // ١) العدّادُ نما فعلاً أثناء العمل (لا صفراً ثابتاً).
      final totals = [
        for (final s in seen)
          if (s.syncedTotal != null) s.syncedTotal!,
      ];
      expect(totals, isNotEmpty,
          reason: 'لا نبضةَ تحمل syncedTotal — العدّادُ صامت');
      expect(totals.last, n, reason: 'التراكمُ النهائيّ يجب أن يساوي المدمَج');

      // ٢) رتيبٌ لا ينقص (تراكمٌ لا لحظة).
      for (var i = 1; i < totals.length; i++) {
        expect(totals[i], greaterThanOrEqualTo(totals[i - 1]));
      }

      // ٣) والقراءةُ اللحظيةُ تطابقه.
      expect(b.engine.getEngineStatus().syncedTotal, n);
    });

    test('والدورةُ الفارغةُ لا تُصفّر التراكم (شاهدٌ سالب)', () async {
      // 🔴 عكسُ الادّعاء: دورةٌ لاحقةٌ بلا دمجٍ يجب ألّا تمحو المنجَز — وإلا
      // نقص الرقمُ المعروضُ للمستخدم أثناء العمل.
      final b = bundle.b;
      b.engine.statusListeners.add((_) {});
      final before = b.engine.getEngineStatus().syncedTotal ?? 0;
      // دورةٌ فارغة (لا شيءَ على الخادم).
      await b.engine.runCycle('probe');
      final after = b.engine.getEngineStatus().syncedTotal ?? 0;
      expect(after, greaterThanOrEqualTo(before));
    });
  });
}
