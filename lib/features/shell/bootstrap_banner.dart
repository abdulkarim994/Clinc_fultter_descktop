/// R4 — شريطٌ نحيفٌ أثناء التمهيد الأول: «جارٍ تجهيز بياناتك لأول مرة… (X من Y أشهر)».
/// يختفي عند الاكتمال، ولا يحجب شيئاً (ودجةٌ صغيرةٌ في أعلى القوقعة فقط).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart' show bootstrapProgressProvider;

/// نصُّ الشريط (مُصدَّرٌ للاختبار).
String bootstrapBannerText(int done, int total) =>
    'جارٍ تجهيز بياناتك لأول مرة… ($done من $total أشهر)';

class BootstrapBanner extends ConsumerWidget {
  const BootstrapBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(bootstrapProgressProvider);
    if (p == null || p.done || p.coreReady) return const SizedBox.shrink();
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Container(
        key: const Key('bootstrap-banner'),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        color: const Color(0xFFFFF4D6),
        child: Row(
          children: [
            // أيقونةٌ ثابتة (لا مؤشّرَ دوّار): التقدّمُ في النصّ، والشاشةُ تستقرّ.
            const Icon(Icons.cloud_download_outlined,
                size: 14, color: Color(0xFF5A4300)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                bootstrapBannerText(p.monthsDone, p.monthsTotal),
                style: const TextStyle(fontSize: 12, color: Color(0xFF5A4300)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Accounts with a separate clinic login can edit bookings only.
class ClinicReadOnlyNotice extends StatelessWidget {
  const ClinicReadOnlyNotice({super.key});
  @override
  Widget build(BuildContext context){
    final color=Theme.of(context).colorScheme.primary;
    return ColoredBox(
      color:color.withValues(alpha:.07),
      child:Padding(padding:const EdgeInsets.symmetric(vertical:5,horizontal:10),
        child:Row(mainAxisAlignment:MainAxisAlignment.center,children:[
          Icon(Icons.visibility_outlined,color:color,size:16),
          const SizedBox(width:6),
          Flexible(child:Text('قراءة فقط · حساب العيادة',style:TextStyle(color:color,fontSize:12,fontWeight:FontWeight.w600))),
        ])));
  }
}
