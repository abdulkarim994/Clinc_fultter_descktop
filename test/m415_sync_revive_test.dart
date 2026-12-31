/// اختبار م415 — D07: شاهدة حذف قديمة لا تهزم إحياءً أحدث.
///
/// الجذر المقيس في `field_merge.dart` الفرع 2 (v31): «الحذف يفوز على تعديل
/// متزامن» — حذفٌ بعيدٌ يُطبَّق على محليٍّ حيٍّ **بلا مقارنة ساعة**. فجهازٌ
/// قديم غير متصل يعيد بعث شاهدة حذفٍ أقدم فوق إحياءٍ أحدث (فكّ دمج) فيسقطه.
library;

import 'package:dental_clinic_flutter/core/utils/ar_normalize.dart'
    show normPhone;
import 'package:dental_clinic_flutter/data/sync/merge/field_merge.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // ساعات HLC تصاعدية: الأقدم ثم الأحدث.
  const hlcOld = '1000:0:olddev';
  const hlcRevive = '2000:0:newdev'; // الإحياء الأحدث
  const hlcTomb = '1500:0:olddev'; // شاهدة الحذف — بين الاثنين

  Map<String, Object?> liveRow(String hlc) => {
    'id': 'سالم',
    'name': 'سالم',
    'phone': '0911',
    '_hlc': hlc,
    '_deleted': 0,
    '_dirty': 0,
  };
  Map<String, Object?> tombRow(String hlc) => {
    'id': 'سالم',
    '_hlc': hlc,
    '_deleted': 1,
    '_dirty': 0,
  };

  test('only explicit restore of the acknowledged delete can override it', () {
    FieldMergePlan restore(String version, {bool pending = false, String next = hlcRevive}) =>
        planFieldMerge(
          entity: 'patients',
          local: {...tombRow(hlcTomb), if (pending) '_dirty': 1},
          remote: {...liveRow(next), 'restoredFromHlc': version},
        );
    expect(restore(hlcTomb).status, 'updated');
    expect(restore(hlcTomb).needsPush, isFalse);
    expect(restore(hlcOld).status, 'kept-local');
    expect(restore(hlcTomb, pending: true).status, 'kept-local');
    expect(restore(hlcTomb, next: hlcOld).status, 'kept-local');
  });

  group('م415 — D07: الإحياء الأحدث لا يُسقَط بشاهدة أقدم', () {
    test('🔴 شاهد سالب: حذف بعيد أقدم من الإحياء المحلي يجب ألا يُطبَّق', () {
      // الجهاز أحيا الملف بساعة أحدث (فكّ دمج). جهاز قديم غير متصل أعاد بعث
      // شاهدة الحذف الأقدم. القاعدة الصحيحة: الأحدث ساعةً يفوز — الإحياء يبقى.
      final plan = planFieldMerge(
        entity: 'patients',
        local: liveRow(hlcRevive), // إحياء أحدث
        remote: tombRow(hlcTomb), // شاهدة حذف أقدم
      );
      // الجذر الحالي (v31): الحذف البعيد يفوز بلا مقارنة ساعة ⇒ status updated
      // يدهس الإحياء. بعد الإصلاح: الإحياء الأحدث يُصان (kept-local/noop).
      expect(
        plan.status,
        isNot('updated'),
        reason:
            '🔴 D07: شاهدة الحذف الأقدم طُبّقت فوق إحياءٍ أحدث — الملف '
            'المُحيى يسقط على جهاز استلم الشاهدة متأخراً',
      );
      expect(
        plan.row?['_deleted'],
        isNot(1),
        reason: 'الصف المُحيى يبقى حياً — لا يُعاد حذفه بشاهدة أقدم',
      );
    });

    test('الاتجاه الصحيح يبقى: حذف بعيد أحدث من المحلل يفوز', () {
      // لم نُضعّف قاعدة «الحذف قرار نهائي»: حذفٌ بعيدٌ **أحدث** من المحلي
      // يُطبَّق فعلاً. هذا توأم الشاهد السالب — يمنع إفراط الحماية.
      final plan = planFieldMerge(
        entity: 'patients',
        local: liveRow(hlcOld), // محلي أقدم
        remote: tombRow(hlcRevive), // حذف بعيد أحدث
      );
      expect(
        plan.status,
        'updated',
        reason: 'حذفٌ بعيدٌ أحدث يُطبَّق — القاعدة لم تُكسر',
      );
      expect(plan.row?['_deleted'], 1);
    });

    test('الإحياء المحلي المتسخ يُدافع عنه ويُدفع', () {
      // إحياء محلي أحدث لم يُدفع بعد (_dirty=1) + شاهدة بعيدة أقدم ⇒ يبقى
      // ويُعلَّم للدفع حتى يستوعب الجميع الإحياء.
      final dirty = liveRow(hlcRevive)..['_dirty'] = 1;
      final plan = planFieldMerge(
        entity: 'patients',
        local: dirty,
        remote: tombRow(hlcTomb),
      );
      expect(plan.status, isNot('updated'));
      expect(plan.row?['_deleted'], isNot(1));
    });
  });

  group(
    'م415/ب — عقد الهوية المحلي (نصف العقد القابل للتنفيذ بلا خادم حي)',
    () {
      test('تطبيع الهاتف في العميل ثابت عبر الصيغ — قائمة أمثلة مشتركة', () {
        // عقد المرحلة 4: تطبيعٌ موحد بين العميل و SQL. نصفُه المحلي محروس هنا
        // — النصف الخادمي (norm_phone على Supabase) يتطلب خادماً حياً مأذوناً،
        // وهو مؤجل بأمر المالك. القائمة نفسها تُقاس على الخادم عند إذنه.
        for (final e in const {
          '+218 91-234 5678': '912345678',
          '0912345678': '912345678',
          '٠٩١٢٣٤٥٦٧٨': '912345678', // عربية
          '۰۹۱۲۳۴۵۶۷۸': '912345678', // فارسية
        }.entries) {
          expect(normPhone(e.key), e.value, reason: 'تطبيع ${e.key}');
        }
      });
    },
  );
}
