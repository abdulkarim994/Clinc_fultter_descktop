/// م-عزل (قرار المالك أ/ب) — «مريضٌ تابعٌ لعيادةٍ أخرى» = للعرض فقط.
///
///  بيانات كل عيادة وحساباتُها مستقلّة: عضوُ عيادة (role=clinic) قد يرى مريضاً
///  مشتركاً مخزَّنةٌ عيادتُه عند عيادةٍ أخرى (لأن له فيه سجلّاتٍ) لكنه **لا
///  يعدّل صفَّ المريض ولا يحذفه** (الخادم يرفضه: can_write_row — المخزَّنة يجب أن
///  تكون ضمن عياداته). يبقى له إضافةُ زياراته/ديونه/مواعيده بعيادته.
///  المالك/المدير/الحساب غير المعروف/المحلي: لا قيد (نفس سلوك اليوم).
library;

import 'package:flutter/material.dart';

import '../../core/theme/phone_glass_theme.dart';
import '../../data/cloud/membership_transport.dart' show Membership;

const String kSharedPatientBannerAr =
    'هذا المريض تابع لعيادة أخرى — بياناته للعرض فقط';

/// عيادة صفّ المريض المخزَّنة (`clinic_id` ثم `clinic`، مُشذَّبة؛ '' إن غابت).
String patientStoredClinic(Map<Object?, Object?>? row) {
  if (row == null) return '';
  return '${row['clinic_id'] ?? row['clinic'] ?? ''}'.trim();
}

/// هل صفُّ المريض [row] للعرض فقط على جهاز العضو [membership]؟
///
///  • لا عضوية/مالك/admin (غير [Membership.isClinicScoped]) ⇒ false.
///  • الصفّ غير معروف (null) ⇒ false (لا نفترض؛ الخادم هو الحَكَم).
///  • عيادة الصفّ المخزَّنة ليست ضمن عيادات العضو (وفارغةُ العيادة كذلك — الخادم
///    يرفض تعديل صفٍّ مخزَّنٍ بلا عيادة لعضو clinic) ⇒ true.
bool isPatientReadOnlyForMember(
  Map<Object?, Object?>? row,
  Membership? membership,
) {
  if (membership == null || !membership.isClinicScoped) return false;
  if (row == null) return false;
  final c = patientStoredClinic(row);
  final mine = {for (final x in membership.clinics) x.trim()};
  return c.isEmpty || !mine.contains(c);
}

/// الشريط التحذيري أعلى ملف المريض (هاتف + سطح مكتب: الشاشةُ نفسُها).
class SharedPatientBanner extends StatelessWidget {
  const SharedPatientBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final c = GlassColors.of(context);
    return Container(
      key: const Key('pp-shared-readonly-banner'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: c.red.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.red.withValues(alpha: .35)),
      ),
      child: Row(
        children: [
          Icon(Icons.lock_outline_rounded, size: 16, color: c.red),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              kSharedPatientBannerAr,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: c.red,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
