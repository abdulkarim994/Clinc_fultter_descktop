/// م472-بطء — **السحبُ المقنَّن**: لا يُغرق الجهاز ولا يفقد صفّاً.
///
/// ## العلّةُ المقيسة (بلاغ المالك 2026-10-11)
/// عند حسابٍ بـ115 ألف صفٍّ، `pullOnce` كان يستنزف النافذة **كلها** في نداءٍ
/// واحد، فيتجاوز مهلةَ الدورة (20ث). 🔴 والمهلة (`Future.timeout`) **لا تُلغي
/// الحلقة** ⇒ تُعلَّق المهلةُ والسحبُ يكمل، فتبدأ دورةٌ أخرى سحباً **موازياً**
/// ⇒ سحوبٌ متداخلة تُشبع الخيط الرئيسي فتُجمّد كل القوائم.
///
/// ## الإصلاح
/// `pullOnce(budgetMs/maxPages)` يعود **جزئياً** (`hasMore=true`) عند السقف،
/// والعلامةُ محفوظة فيُكمل النداءُ التالي من الموضع نفسه. فالدورةُ تُسلّم
/// الخيطَ بسرعة. وهذا الملفُّ يثبت: **صفرُ فقدٍ وصفرُ تكرار** عبر دوراتٍ متعدّدة.
library;

import 'package:dental_clinic_flutter/data/sync/pull.dart';
import 'package:flutter_test/flutter_test.dart';

import 'm164_sync_device.dart' show FakeServerBundle;

void main() {
  test('🔴 السحبُ بسقف صفحاتٍ يُكمل على دوراتٍ — بلا فقدٍ ولا تكرار', () async {
    final b = FakeServerBundle();
    addTearDown(b.dispose);
    const total = 1200; // > 2 صفحات (2×500)
    // Keep fixture disk commits outside the behavior being measured.
    b.a.db.transaction(() {
      for (var i = 0; i < total; i++) {
        b.a.repos.records.upsertLocal(<String, Object?>{
          'id': 'r$i',
          'name': 'مريض $i',
          'phone': '0910000$i',
          'date': '2026-03-01',
          'service': 'كشف',
          'amount': 100,
        });
      }
    });
    // دفعُ كل شيءٍ إلى الخادم المزيّف.
    for (var i = 0; i < 500; i++) {
      await b.a.engine.runCycle('push');
      if (b.a.engine.getEngineStatus().pending == 0) break;
    }
    expect((b.a.db.query('SELECT COUNT(*) c FROM records').first['c'] as num)
        .toInt(), total);

    // الجهازُ B (فارغ) يسحب **بدورةٍ محدودةٍ** حتى النفاد.
    var rounds = 0;
    var sawPartial = false;
    for (;;) {
      final r = await pullOnce(b.b.ctx, maxPages: 2);
      rounds++;
      if (r.hasMore) sawPartial = true;
      if (!r.hasMore) break;
      expect(rounds, lessThan(50), reason: 'دوراتٌ لا نهائية — العلامةُ لا تتقدّم');
    }
    expect(sawPartial, isTrue, reason: 'الدورةُ الأولى يجب أن تعود جزئية');
    // 🔴 صفرُ فقدٍ (وصل الكل) وصفرُ تكرار (لا تظليل بالـid).
    final n = (b.b.db.query('SELECT COUNT(*) c FROM records').first['c'] as num)
        .toInt();
    expect(n, total, reason: '🔴 فُقدت صفوفٌ عبر الدورات المقنَّنة');
    final distinct =
        (b.b.db.query('SELECT COUNT(DISTINCT id) c FROM records').first['c']
                as num)
            .toInt();
    expect(distinct, total, reason: '🔴 تكرارٌ بسبب إعادة سحب نفس الصفحة');
  });

  test('سقفُ الزمن (budgetMs) يعود جزئياً أيضاً', () async {
    final b = FakeServerBundle();
    addTearDown(b.dispose);
    b.a.db.transaction(() {
      for (var i = 0; i < 600; i++) {
        b.a.repos.records.upsertLocal(<String, Object?>{
          'id': 'r$i',
          'name': 'م $i',
          'phone': '0910000$i',
          'date': '2026-03-01',
          'service': 'كشف',
          'amount': 100,
        });
      }
    });
    for (var i = 0; i < 500; i++) {
      await b.a.engine.runCycle('push');
      if (b.a.engine.getEngineStatus().pending == 0) break;
    }
    // ميزانيةُ زمنٍ صفريةٌ فعلياً ⇒ يعود بعد أوّل صفحة كحدٍّ أدنى.
    final r = await pullOnce(b.b.ctx, budgetMs: 1);
    expect(r.merged, greaterThan(0));
    expect(r.hasMore, isTrue, reason: 'بقيت النافذة ⇒ hasMore');
    // ثم نُكمل بلا سقفٍ حتى النفاد.
    for (var i = 0; i < 20; i++) {
      final x = await pullOnce(b.b.ctx);
      if (!x.hasMore) break;
    }
    final n = (b.b.db.query('SELECT COUNT(*) c FROM records').first['c'] as num)
        .toInt();
    expect(n, 600);
  });
}
