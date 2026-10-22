/// م178 — «المالية» في سطح المكتب صارت شاشة الأرباح المكتبية المخصصة
/// بأقسامها الثلاثة (الشهرية/السنوية/كشف الحساب): زال مبدّل الشرائح
/// الوسيط واستعارة واجهة الهاتف المكبرة (MobileHost) معاً — التخطيط
/// العريض والصلاحيات كلها داخل DesktopProfitsScreen نفسها.
///
/// م-مرحلة5 — فوقها لافتةُ تغطية البيانات (نظيرُ الهاتف في
/// `FinanceSectionScreen`): الأشهرُ/المدى المعروضُ إن لم يكتمل محلياً يُجلب
/// من السحابة، وبلا اتصال تُوسَم الأرقامُ «غير مكتملة — يحتاج اتصال».
library;

import 'package:flutter/material.dart';

import '../../finance/money_coverage_banner.dart' show MoneyCoverageBanner;
import 'profits_desktop.dart';

class DesktopFinanceScreen extends StatelessWidget {
  const DesktopFinanceScreen({super.key});

  @override
  Widget build(BuildContext context) => const Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MoneyCoverageBanner(),
          Expanded(child: DesktopProfitsScreen()),
        ],
      );
}
