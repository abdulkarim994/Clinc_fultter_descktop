/// م444/ب — كشف النص المقصوص بإشعار داكن صغير عند الضغط.
///
/// ## لماذا ملفٌّ مشترك
///
///  بلاغ المالك (20-09): الاسم الطويل في دفتر اليوم يُقصّ بـ«…»، والضغط
///  كان يوسّع سطراً أبيض كامل العرض (م444 أصلحه في الدفتر). وطلبه: «نفس
///  الموضوع في كامل المالية (الخزينة + الأرباح + كشف الحساب + الديون)
///  وتبويب إضافي — أي نصٍّ غير مكتمل ضغطة بسيطة تُظهره كاملاً بنفس
///  الأسلوب». فالسلوك واحد في ستِّ شاشات — ودرس المشروع (م205/م212)
///  صريح: حين يكون السلوك واحداً فالمفردة ملفٌّ واحد.
///
/// ## الاستعمال
///
///  ```dart
///  Text('...', overflow: TextOverflow.ellipsis).withFullTextOnTap(context, fullText)
///  ```
///
///  الضغط يُظهر [fullText] عبر `showAppToast` (الإشعار الداكن الصغير تحت
///  العنصر) — توأم نمط م444 في دفتر اليوم. بلا حركةٍ ولا توسيعٍ للصف.
library;

import 'package:flutter/material.dart';

import 'app_toast.dart' show showAppToast;

extension FullTextOnTap on Widget {
  /// يجعل الودجة تُظهر [fullText] كاملاً بإشعار داكن عند الضغط.
  ///
  /// يُستعمل على النصوص المقصوصة بـ TextOverflow.ellipsis. الضغط لا يمنع
  /// النقر المحيط (يمرّره عبر GestureDetector بلا سلوك إن كان النص نفسه
  /// لا يُنقر) — والإشعار يُظهر النص الكامل فقط.
  Widget withFullTextOnTap(BuildContext context, String fullText) {
    if (fullText.trim().isEmpty) return this;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () => showAppToast(
        context,
        fullText,
        duration: const Duration(milliseconds: 1800),
      ),
      child: this,
    );
  }
}
