/// م212 — تنبيهُ العيادة المحميّة: **ودجةٌ واحدة** لكل المداخل.
///
///  وُلد الحوارُ في م210 داخل شاشة الإعدادات (مدخلا التسمية والحذف)، ثم
///  احتاجته في م212 مداخلُ الحجز (الدور والتقليدي، هاتفاً وكمبيوتر) —
///  فخرج إلى ملفٍّ مشترك بدل نسخةٍ في كل شاشة (درسُ م205: حين يكون
///  السلوكُ واحداً فالمفردةُ ملفٌّ واحد). النصُّ نفسُه من
///  `clinic_write_guard.dart` — مصدرُ حقيقةٍ واحدٌ للنص والحكم معاً.
library;

import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import 'clinic_write_guard.dart' show kReadOnlyClinicBody, kReadOnlyClinicTitle;

/// إخبارٌ لا خيار: عنوانُ المالك ونصُّه وزرٌّ وحيد «إغلاق».
void showReadOnlyClinicNotice(BuildContext context) {
  showDialog<void>(
    context: context,
    builder: (dCtx) => AlertDialog(
      key: const Key('clinic-readonly-notice'),
      title: const Text(kReadOnlyClinicTitle,
          style: TextStyle(fontSize: 14, color: BrandColors.red)),
      content: const Text(kReadOnlyClinicBody,
          style: TextStyle(fontSize: 12.5, height: 1.7)),
      actions: [
        TextButton(
          key: const Key('clinic-readonly-close'),
          onPressed: () => Navigator.pop(dCtx),
          child: const Text('إغلاق'),
        ),
      ],
    ),
  );
}
