/// م472/P0 — شريحةُ تقدّم المزامنة الحيّة (هاتفٌ ومكتب).
///
/// تقرأ [`syncActivityProvider`] (يُغذَّى من نبضات المحرّك) فتعرض
/// «جارٍ التحميل… N» **أثناء العمل الحقيقيّ فقط**، وتختفي عند الاستقرار.
/// فلا انتظارَ صمّاءَ أثناء المزامنة الأولى.
///
/// 🔴 الرقمُ **تراكميٌّ مُقاس** (صفوفٌ دُمجت فعلاً منذ بدء المحرّك — انظر
/// اختبارَ `m472_sync_progress_test`) لا تقديرَ زمنٍ.
///
/// ## زخرفةٌ بلا أثرٍ على التخطيط (قرارُ المالك)
/// * **بصفرِ بصمةٍ في الصفّ**: الويدجتُ نفسُه `SizedBox.shrink()` دائماً —
///   النصُّ يُرسَم في الـOverlay (تابعٌ لموضعِ الزرِّ) فلا يزاحم اسمَ
///   المركزِ **مطلقاً**، مهما طال الاسمُ أو كبر الرقمُ (مقيَّدٌ بعرضٍ أقصى
///   مع تقليمٍ، لا تمدّد).
/// * **بلا حبّة**: نصٌّ فقط بلا أيِّ خلفيةٍ أو إطار.
/// * **الخطُّ Qomra** (خطُّ التطبيقِ، وCairo احتياطٌ) بوزن w700، بلونٍ
///   كريميٍّ فاتحٍ مقروءٍ على الهيدرِ الغامقِ مع ظلٍّ خفيف — لا ذهبيّ.
/// * النصُّ نفسُه حرفياً («جارٍ التحميل… N») — عقدُ الاختبارِ لا يُمَسّ.
/// * بلا Overlay (سياقٌ غريب): السلوكُ القديمُ حرفياً (نصٌّ في الصفّ).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart'
    show bootBackfillProvider, syncActivityProvider;

class SyncProgressChip extends ConsumerStatefulWidget {
  const SyncProgressChip({super.key, this.fontSize = 11, this.endPadding = 6});

  final double fontSize;

  /// يُحفَظ لتوافقِ النداءاتِ (كان حشوَ النهايةِ في الصفّ)؛ التموضعُ الآن
  /// تحت الزرِّ مباشرةً فلا حشوَ يدويٌّ.
  final double endPadding;

  @override
  ConsumerState<SyncProgressChip> createState() => _SyncProgressChipState();
}

class _SyncProgressChipState extends ConsumerState<SyncProgressChip> {
  final LayerLink _link = LayerLink();
  OverlayEntry? _entry;
  int _rows = 0;

  @override
  void dispose() {
    _entry?.remove();
    _entry = null;
    super.dispose();
  }

  void _syncOverlay(bool active) {
    if (!active) {
      _entry?.remove();
      _entry = null;
      return;
    }
    if (_entry == null) {
      _entry = OverlayEntry(builder: (_) => _follower());
      Overlay.of(context).insert(_entry!);
    } else {
      _entry!.markNeedsBuild();
    }
  }

  /// تابعٌ متمركزٌ تحت موضعِ الزرِّ في الهيدر — يتحرّك معه ولا يشارك في
  /// تخطيطِ الصفِّ أبداً.
  Widget _follower() => CompositedTransformFollower(
        link: _link,
        showWhenUnlinked: false,
        targetAnchor: Alignment.bottomCenter,
        followerAnchor: Alignment.topCenter,
        offset: const Offset(0, 8),
        child: _label(_rows),
      );

  /// النصُّ نفسُه والمفتاحُ نفسُه (عقدُ `m472_sync_progress_chip_test`).
  /// عرضٌ أقصى + تقليمٌ: رقمٌ ضخمٌ لا يتمدّد أبداً.
  Widget _label(int rows) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 170),
        child: Text(
          'جارٍ التحميل… $rows',
          key: const Key('shell-sync-progress'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontFamily: 'Qomra',
            fontFamilyFallback: const ['Cairo'],
            fontSize: widget.fontSize,
            fontWeight: FontWeight.w700,
            color: const Color(0xFFF3EAD3),
            shadows: const [
              Shadow(
                blurRadius: 3,
                color: Color(0x66000000),
              ),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final act = ref.watch(syncActivityProvider);
    if (Overlay.maybeOf(context) == null) {
      // بلا Overlay: السلوكُ القديمُ حرفياً.
      if (!act.active) return const SizedBox.shrink();
      return Padding(
        padding: EdgeInsetsDirectional.only(end: widget.endPadding),
        child: _label(act.rows),
      );
    }
    _rows = act.rows;
    // المزامنةُ مع الـOverlay بعد الإطار (الإدخالُ أثناء البناءِ ممنوعٌ) —
    // كلُّ نداءٍ يعيد التحقّقَ فالعملياتُ مُحايدةُ التكرار.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncOverlay(ref.read(syncActivityProvider).active);
    });
    // 🔴 بصفرِ بصمةٍ دائماً: اسمُ المركزِ لا يتأثّر أبداً.
    return CompositedTransformTarget(
      link: _link,
      child: const SizedBox.shrink(),
    );
  }
}

/// م496 — **«تُحمَّل بقية البيانات…»**: مؤشّرُ المرحلةِ ب الهادئ في الهيدر.
///
/// يظهر حين بدأ الحاجزُ القصيرُ (صفحةُ السحبِ الأولى + بادئةُ النافذةِ
/// بميزانيةٍ زمنيّة) وما زالت بقيةُ النافذةِ تُكسَح في الخلفية. **لا يحجب أيّ
/// تفاعل**: نصٌّ inline عاديّ بلا Overlay ولا طبقة، ويختفي عند اكتمالِ ب.
///
/// 🔴 لا يُملأ بخطِّ `SyncProgressChip` (تراكميّ الأرقام) عمداً: ذاك يقيس
/// صفوفاً مُدمجةً منذ بدء المحرّك، وهذا وعدٌ بزمنِ اكتمالٍ لا رقمَ له بعد.
class BootBackfillChip extends ConsumerWidget {
  const BootBackfillChip({super.key, this.fontSize = 10.5});

  final double fontSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pending = ref.watch(bootBackfillProvider);
    if (!pending) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 6),
      child: Text(
        'تُحمَّل بقية البيانات…',
        key: const Key('shell-boot-backfill'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontFamily: 'Qomra',
          fontFamilyFallback: const ['Cairo'],
          fontSize: fontSize,
          fontWeight: FontWeight.w600,
          // أهدأ من شريحة العدّاد: شفافيّةٌ خفيفةٌ تُقرأ ولا تلفت.
          color: const Color(0xCCF3EAD3),
          shadows: const [
            Shadow(blurRadius: 3, color: Color(0x66000000)),
          ],
        ),
      ),
    );
  }
}
