/// م191/ب-٢ — **الموجة الثانية**: مناطق كانت بلا أي صلاحية.
///
/// المواعيد بأكملها · الدور بأكمله · تعديل هوية المريض · أرشفة المرضى ·
/// إدارة صور الأشعة — ستة مفاتيح جديدة لست مناطق كان أي موظفٍ يعمل فيها
/// بحرية.
///
/// ═══ الخطر الحقيقي في هذه الموجة ليس المنع، بل التوريث ═══
///
/// إضافةُ مفتاحٍ جديد تعني أن خريطة صلاحيات كل حسابٍ قائم **لا تحويه**،
/// و[staffCan] يقرأ الغائب منعاً — فمجرّد الإضافة كانت ستسلب كلَّ موظفٍ
/// في كل عيادةٍ قدرتَه على حجز موعدٍ أو إدارة الدور، فجأةً وبلا إعلام.
/// ولذلك [kGrandfatheredPerms]: **الغياب سماحٌ، والحضور يُحترَم**.
///
/// هذا الملف يحرس الوجهين معاً: أن المنع يعمل حين تُضبط القيمة صراحةً،
/// وأن الحسابات القائمة **لم تفقد شيئاً**.
library;

import 'package:dental_clinic_flutter/features/staff/staff_session.dart'
    show staffCan;
import 'package:dental_clinic_flutter/features/staff/staff_store.dart';
import 'package:flutter_test/flutter_test.dart';

typedef JMap = Map<String, Object?>;

JMap staff(Map<String, bool> perms) => {
      'id': 'u1',
      'username': 'u1',
      'name': 'موظف',
      'role': 'staff',
      'perms': perms,
    };

/// حسابٌ أُنشئ قبل م191: خريطته لا تحوي المفاتيح الجديدة إطلاقاً.
final legacyStaff = staff(const {
  'records.add': true,
  'debts.pay': true,
  'patients.view': true,
});

void main() {
  const newKeys = [
    'appointments.manage',
    'appointments.delete',
    'queue.manage',
    'patients.edit',
    'patients.archive',
    'xrays.manage',
  ];

  group('م191/ب-٢ — المفاتيح الجديدة مُعلَنة ومكتملة', () {
    test('الستة كلها في kStaffPerms بتسمياتٍ عربية', () {
      for (final k in newKeys) {
        final hit = kStaffPerms.where((p) => p.key == k);
        expect(hit, hasLength(1), reason: 'المفتاح $k غير معلَن');
        expect(hit.first.label.trim(), isNotEmpty);
      }
    });

    test('كل مفتاحٍ جديد له قيمةٌ صريحة في قالب موظف الاستعلامات', () {
      for (final k in newKeys) {
        expect(kReceptionistTemplate.containsKey(k), isTrue,
            reason: 'القالب يجب أن يحسم $k صراحةً لا أن يتركه للتوريث');
      }
      // شغلُ موظف الاستعلامات: يحجز ويدير الدور، ولا يحذف ولا يعدّل هوية.
      expect(kReceptionistTemplate['appointments.manage'], isTrue);
      expect(kReceptionistTemplate['queue.manage'], isTrue);
      expect(kReceptionistTemplate['appointments.delete'], isFalse);
      expect(kReceptionistTemplate['patients.edit'], isFalse);
      expect(kReceptionistTemplate['patients.archive'], isFalse);
      expect(kReceptionistTemplate['xrays.manage'], isFalse);
    });

    test('مجموعة التوريث تطابق المفاتيح الجديدة تماماً — لا زيادة', () {
      expect(kGrandfatheredPerms, newKeys.toSet(),
          reason: 'التوريث امتيازٌ خطر: يقتصر على مفاتيح م191/ب-٢ وحدها');
    });
  });

  group('م191/ب-٢ — التوريث: حسابٌ قائم لا يفقد شيئاً', () {
    test('الغياب سماحٌ للمفاتيح الجديدة وحدها', () {
      for (final k in newKeys) {
        expect(staffCan(legacyStaff, k), isTrue,
            reason: '$k غائبٌ عن حسابٍ قديم ⇒ يبقى قادراً كما كان');
      }
    });

    test('الغياب منعٌ لما عداها — القاعدة القديمة لم تُمسّ', () {
      for (final k in const [
        'records.delete',
        'debts.manage',
        'expenses.delete',
        'treasury.view',
        'salaries.view',
        'print',
      ]) {
        expect(staffCan(legacyStaff, k), isFalse,
            reason: '$k غائبٌ ⇒ ممنوع كما كان دائماً');
      }
    });

    test('الحضور يُحترَم: القيمة الصريحة تغلب التوريث', () {
      final restricted = staff(const {
        'appointments.manage': false,
        'queue.manage': false,
        'patients.edit': false,
        'patients.archive': false,
        'xrays.manage': false,
        'appointments.delete': false,
      });
      for (final k in newKeys) {
        expect(staffCan(restricted, k), isFalse,
            reason: '$k مضبوطٌ false صراحةً ⇒ ممنوع رغم التوريث');
      }
    });

    test('المنح الصريح يعمل كذلك', () {
      final granted = staff(const {'appointments.delete': true});
      expect(staffCan(granted, 'appointments.delete'), isTrue);
    });

    test('الإدارة تمرّ في كل الحالات', () {
      final admin = <String, Object?>{
        'id': 'a',
        'role': 'admin',
        'perms': <String, Object?>{'appointments.manage': false},
      };
      for (final k in newKeys) {
        expect(staffCan(admin, k), isTrue);
      }
    });

    test('بلا جلسة: staffCan تعيد false — والبوابة هي من يفتح', () {
      for (final k in newKeys) {
        expect(staffCan(null, k), isFalse);
      }
    });
  });

  group('م191/ب-٢ — effectivePerm مصدرٌ واحد للحارس وللمحرّر', () {
    test('خريطةٌ فارغة: الجديد مسموح والقديم ممنوع', () {
      expect(effectivePerm(const {}, 'queue.manage'), isTrue);
      expect(effectivePerm(const {}, 'records.delete'), isFalse);
    });

    test('القيمة الصريحة تُقرأ كما هي في الحالتين', () {
      expect(effectivePerm(const {'queue.manage': false}, 'queue.manage'),
          isFalse);
      expect(effectivePerm(const {'records.delete': true}, 'records.delete'),
          isTrue);
    });

    test('قيمةٌ غير منطقية تُعامَل منعاً (لا تصديقَ للقمامة)', () {
      expect(effectivePerm(const {'queue.manage': 'نعم'}, 'queue.manage'),
          isFalse,
          reason: 'الحضورُ يُحترَم — و«حاضرٌ بقيمةٍ غير true» ليس سماحاً');
    });

    test('محرّر الموظفين لا يسلب الموروث عند أول حفظ', () {
      // المحرّر يبني خريطته عبر effectivePerm نفسها، فحسابٌ قديم يُحفَظ
      // بقيمٍ صريحة **تساوي ما كان يقدر عليه** لا بأصفارٍ صامتة.
      final rebuilt = <String, bool>{
        for (final p in kStaffPerms)
          p.key: effectivePerm(legacyStaff['perms'] as Map, p.key),
      };
      for (final k in newKeys) {
        expect(rebuilt[k], isTrue,
            reason: 'أول حفظٍ كان سيكتب false فيسلبه $k صامتاً');
      }
      expect(rebuilt['records.add'], isTrue, reason: 'ما كان ممنوحاً باقٍ');
      expect(rebuilt['records.delete'], isFalse, reason: 'وما كان ممنوعاً');
    });
  });
}
