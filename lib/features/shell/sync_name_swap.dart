/// م-تبديل — نصُّ التقدّم **مكانَ اسمِ المركز** (قرارُ المالك).
///
/// بدل شريحةٍ مستقلّةٍ تزاحم الهيدر: الاسمُ نفسُه يتبدّل (fade) إلى
/// «جارٍ التحميل… N» أثناء المزامنةِ الضخمةِ، ويعود الاسمُ فورَ الاستقرار.
///
/// * **الأسلوبُ مطابقٌ تماماً**: الطفلان يتشاركان كائنَ `TextStyle` نفسَه
///   حرفياً — فالحجمُ والوزنُ واللونُ والخطُّ واحدٌ لا تقليد.
/// * **العتبةُ على مدمَجِ الدورةِ** (`merged > kSyncSwapMinRows`) لا على
///   التراكميّ (`rows` لا يُصفَّر أبداً — فعتبةٌ عليه تُظهر المؤشّرَ في
///   كلِّ دورةٍ تافهةٍ بعد أوّلِ مزامنةٍ كبيرة): صفرٌ أو 1–10 ⇒ الاسمُ
///   باقٍ ولا وميضَ أبداً (دوراتُ الاستقرارِ اليوميةُ لا تُرى).
/// * **الصندوقُ ثابتٌ**: يُوضَع داخل `Flexible`/`Expanded` قائمٍ + تقليمٌ —
///   فالأزرارُ المجاورةُ لا تتحرّك (النصُّ الأطولُ يُقلَّم لا يدفع).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart' show syncActivityProvider;

/// عتبةُ الظهور: يُعرَض التقدّمُ حين دمجَت الدورةُ الأخيرةُ أكثرَ من هذا.
/// صفرٌ..10 (دوراتُ الاستقرارِ والفروقاتُ التافهة) ⇒ الاسمُ باقٍ دائماً.
const int kSyncSwapMinRows = 10;

/// يبدّل بين [name] ونصِّ التقدّمِ في الخانةِ نفسِها بتلاشٍ (fade).
/// يُوضَع مكانَ `Text` الاسمِ مباشرةً (داخل `Flexible`/`Expanded` قائمٍ).
class SyncNameSwap extends ConsumerWidget {
  const SyncNameSwap({
    super.key,
    required this.name,
    required this.style,
    this.maxLines = 1,
  });

  final String name;
  final TextStyle style;
  final int maxLines;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final act = ref.watch(syncActivityProvider);
    final show = act.active && act.merged > kSyncSwapMinRows;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 300),
      transitionBuilder: (child, anim) =>
          FadeTransition(opacity: anim, child: child),
      child: show
          ? Text(
              'جارٍ التحميل… ${act.rows}',
              key: const ValueKey('sync'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            )
          : Text(
              name,
              key: const ValueKey('name'),
              maxLines: maxLines,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
    );
  }
}
