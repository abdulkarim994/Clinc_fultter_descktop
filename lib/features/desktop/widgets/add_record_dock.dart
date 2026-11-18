/// ============================================================================
///  لوح «زيارة جديدة» الجانبي — Desktop Side Panel (م146 — عقد التصميم «د»)
/// ============================================================================
///
///  (قرار المالك — 2026‑08‑08): بديل اللوح السفلي المرسى (عقد «ج») بلوحٍ
///  **جانبيٍّ عائمٍ ينزلق من اليمين** فوق مساحة العمل بظلٍّ بلا حاجزٍ معتم —
///  الجدول يبقى مرئياً، والشريط الجانبي (يمين RTL) يبقى متاحاً. يوافق نمط
///  Material 3 القياسي للألواح الجانبية المرفوعة فوق المحتوى (8dp+).
///
///  لماذا استُبدل عقد «ج»: اللوح السفلي كان يقفز بين ارتفاعين (34%/62%)
///  عند فتح التركيبات/الدين، وأعمدته الأربعة متفاوتة الامتلاء، والحاسبة
///  زرٌّ ضخمٌ بعيدٌ عن حقل القيمة. اللوح الجانبي ثابت الإطار: التوسعات
///  تتحرك داخله بنعومة (AnimatedSize في النموذج) بلا تغيير في أبعاده.
///
///  البنية:
///  - [addRecordDockProvider] — حالة الفتح: null مغلق، وإلا
///    [AddRecordDockRequest] (الاسمان باقيان من عقد «ج» عمداً — كل مواضع
///    الاستدعاء والاختصارات تبقى كما هي حرفياً).
///  - [AddRecordSidePanel] — السطح العائم: عرضٌ ثابت (~660، ينكمش على
///    الشاشات الضيقة كي يبقى الجدول مرئياً)، ارتفاعٌ كامل لمساحة العمل،
///    ترويسةٌ زمردية رفيعة (عنوان + تلميح Esc + إغلاق)، والنموذج الكامل
///    [AddRecordScreen] بتخطيطه المقسّم الجديد داخل تمريرةِ طوارئ لا تعمل
///    إلا على الشاشات الأقصر من ميزانية اللاتمرير.
///  - انزلاقُ دخولٍ من حافة البداية (يمين RTL) عبر AnimatedSlide.
///
///  الحقول والمنطق والحفظ كلها في [AddRecordScreen] بلا تغيير — هذا الملف
///  غلافٌ بصري بحت (استضافة + انتقال + ترويسة).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../../core/theme/app_theme.dart';
import '../../records/add_record_screen.dart' show AddRecordScreen;

/// طلب فتح اللوح: التعديل يحمل السجل الأصلي ونوعه ودينه؛ الجديد كلها null.
/// كائنٌ ثابت بسيط — تبديل المرجع كافٍ لإعادة بناء الشِل.
class AddRecordDockRequest {
  const AddRecordDockRequest({
    this.editEntry,
    this.editKind = 'r',
    this.editDebt,
    this.initialDate,
  });

  /// م356 — تاريخُ الإدخال الافتراضي (اليومُ المفتوحُ في دفتر اليوم).
  final String? initialDate;

  /// وضع التعديل: السجل/التركيبة الأصلية (null = زيارة جديدة).
  final Map<String, Object?>? editEntry;

  /// نوع الأصل: r سجل، p تركيبة.
  final String editKind;

  /// دين الأصل المرتبط إن وُجد.
  final Map<String, Object?>? editDebt;

  bool get isEdit => editEntry != null;
}

/// حالة لوح «زيارة جديدة» في نسخة الكمبيوتر — null = مغلق.
/// يضبطه [openAddRecordSheet] (فرع الديسكتوب) و_newVisit/Ctrl+N، ويعيده
/// Esc/زر الإغلاق/الحفظ الناجح إلى null.
final addRecordDockProvider = StateProvider<AddRecordDockRequest?>(
  (ref) => null,
);

/// م167/ج — موضع اللوح المسحوب (إحداثيات مساحة العمل). null = المرسى
/// الافتراضي (بداية RTL). يضبطه سحبُ الرأس ويُحفظ في تفضيلات الجهاز.
final addRecordDockPosProvider = StateProvider<Offset?>((ref) => null);

/// عرض اللوح — دالة مشتركة (اللوح نفسه وصدفة سطح المكتب للقص الذكي).
/// م342 — أرحب: كان .52 بسقف 840 (832 على 1600) — «أحسها مضغوطة شوية».
double addRecordPanelWidth(Size screen) =>
    (screen.width * .60).clamp(760.0, 1040.0);

/// اللوح الجانبي العائم — يُبنى فقط حين [addRecordDockProvider] غير null.
class AddRecordSidePanel extends ConsumerStatefulWidget {
  const AddRecordSidePanel({
    super.key,
    required this.request,
    this.growFromBottom = false,
    this.onDrag,
    this.onDragEnd,
  });

  final AddRecordDockRequest request;

  /// م167/ج — سحب اللوح من رأسه (تمرران من صدفة سطح المكتب).
  /// م340 — اللوحُ المُرسى بقاعه (الموضعُ الافتراضيُّ أسفلَ الوسط) ينمو
  /// **للأعلى**، فتحريكُ الحجم يُثبِّت القاعَ لا القمّة — وإلا قفز المحتوى
  /// أثناء التوسّع (كشفُ «الدفعة الأولى») وانزاحت مناطقُ اللمس عن رسمها.
  /// واللوحُ المسحوبُ إلى موضعٍ مطلق (مُرسى بقمّته) يبقى ينمو للأسفل.
  final bool growFromBottom;

  final void Function(Offset delta)? onDrag;
  final VoidCallback? onDragEnd;

  @override
  ConsumerState<AddRecordSidePanel> createState() => _AddRecordSidePanelState();
}

class _AddRecordSidePanelState extends ConsumerState<AddRecordSidePanel> {
  /// يقود انزلاق الدخول: يبدأ خارج الحافة ثم ينزلق للداخل بعد أول إطار.
  bool _in = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _in = true);
    });
  }

  void _close() => ref.read(addRecordDockProvider.notifier).state = null;

  @override
  Widget build(BuildContext context) {
    final req = widget.request;
    final screen = MediaQuery.sizeOf(context);
    // عرضٌ مريح لصفوف الحقول الثنائية؛ ينكمش على الشاشات الضيقة كي يبقى
    // جزءٌ من مساحة العمل مرئياً دائماً.
    // م167/ب — لوح أعرض بهوامش أرحب (طلب المالك: استغلال الشاشة بلا تلاصق).
    final width = addRecordPanelWidth(screen);
    // سقفُ ارتفاعٍ تعانق البطاقة المحتوى دونه: صافي مساحة العمل (تقديرٌ
    // متحفّظ ‎128 للهيدر/الشريط/الهوامش) — التمرير يعمل فوق هذا السقف فقط.
    final maxH = (screen.height - 128).clamp(360.0, 1000.0);

    return AnimatedSlide(
      // في RTL: Offset(-1,0) خارج حافة البداية (اليمين) — فينزلق منها.
      offset: _in ? Offset.zero : const Offset(-1, 0),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      // م146/و (قرار المالك «معانقة متحركة»): بطاقةٌ عائمة تعانق محتواها —
      // لا شريط بارتفاعٍ كامل ولا فراغٌ ميت أسفله. التوسعات تنمي قاعها
      // بانتقالٍ ناعمٍ واحد (AnimatedSize)، وConstrainedBox يسقُف الارتفاع
      // بصافي مساحة العمل فيعمل التمرير فوق ذلك السقف فقط.
      child: AnimatedSize(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        alignment: widget.growFromBottom
            ? Alignment.bottomCenter
            : Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxH),
          child: Container(
            width: width,
            decoration: const BoxDecoration(
              // ظلٌّ مزدوج الطبقات يمنح البطاقة عمقاً ورقياً مريحاً فوق مساحة العمل.
              boxShadow: [
                BoxShadow(
                  color: Color.fromRGBO(10, 48, 36, .22),
                  blurRadius: 32,
                  spreadRadius: 1,
                  offset: Offset(0, 12),
                ),
                BoxShadow(
                  color: Color.fromRGBO(10, 48, 36, .10),
                  blurRadius: 10,
                  offset: Offset(0, 2),
                ),
              ],
            ),
            child: Material(
              color: BrandColors.surface,
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(
                  color: BrandColors.gold.withValues(alpha: .38),
                  width: 1.1,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _PanelHeader(
                    onDrag: widget.onDrag,
                    onDragEnd: widget.onDragEnd,
                    isEdit: req.isEdit,
                    title: req.isEdit ? 'تعديل السجل' : 'زيارة جديدة',
                    subtitle: req.isEdit
                        ? 'عدّل ما تشاء ثم احفظ — يستبدل السجل الأصلي'
                        : 'Enter للحقل التالي · Ctrl+Enter حفظ · Ctrl+Shift+Enter حفظٌ وإضافة',
                    onClose: _close,
                  ),
                  // المحتوى يعانَق بارتفاعه الطبيعي؛ Flexible يسمح بالتمرير
                  // فقط حين يبلغ المحتوى سقف ConstrainedBox أعلاه.
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(22, 16, 22, 18),
                      child: AddRecordScreen(
                        // مفتاحٌ مقترن بهوية الطلب: تبديل «جديد↔تعديل» أو
                        // سجلٍ لآخر يعيد إنشاء حالة النموذج بلا تسرّب حقول.
                        key: ValueKey(
                          'panel-${req.isEdit ? '${req.editKind}-${req.editEntry!['id']}' : 'new-${req.initialDate ?? ''}'}',
                        ),
                        compact: true,
                        horizontal: true,
                        editEntry: req.editEntry,
                        editKind: req.editKind,
                        editDebt: req.editDebt,
                        initialDate: req.initialDate,
                        onSaved: _close,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// الترويسة الزمردية الرفيعة — عنوانٌ وتلميح Esc وزرُّ إغلاق. لا أوضاع
/// ارتفاعٍ بعد اليوم: اللوح ثابت الإطار والتوسعات داخلية ناعمة.
class _PanelHeader extends StatelessWidget {
  const _PanelHeader({
    required this.title,
    required this.subtitle,
    required this.onClose,
    this.isEdit = false,
    this.onDrag,
    this.onDragEnd,
  });

  final String title;
  final String subtitle;
  final VoidCallback onClose;
  final bool isEdit;

  /// م167/ج — سحب اللوح بالإمساك بالرأس.
  final void Function(Offset delta)? onDrag;
  final VoidCallback? onDragEnd;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: onDrag == null
          ? MouseCursor.defer
          : SystemMouseCursors.grab,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanUpdate: onDrag == null ? null : (d) => onDrag!(d.delta),
        onPanEnd: onDragEnd == null ? null : (_) => onDragEnd!(),
        child: Container(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 11, 12, 11),
          decoration: const BoxDecoration(
            gradient: BrandColors.brandGradient,
            border: Border(
              bottom: BorderSide(
                color: Color.fromRGBO(201, 162, 75, .32),
                width: 1,
              ),
            ),
          ),
          child: Row(
            children: [
              // م167/ج — مقبض السحب: أيقونة تدل على قابلية النقل.
              Icon(
                Icons.drag_indicator_rounded,
                size: 16,
                color: Colors.white.withValues(alpha: .55),
              ),
              const SizedBox(width: 6),
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: const Color.fromRGBO(217, 180, 92, .18),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: const Color.fromRGBO(217, 180, 92, .40),
                    width: .9,
                  ),
                ),
                child: Icon(
                  isEdit ? Icons.edit_note_rounded : Icons.add_rounded,
                  size: 19,
                  color: BrandColors.goldLight,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      key: const Key('dock-title'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: BrandColors.goldLight.withValues(alpha: .88),
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              // تلميح الاختصار — Esc يغلق (معالجته في DesktopShell).
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: .10),
                  borderRadius: BorderRadius.circular(7),
                  border: Border.all(
                    color: const Color.fromRGBO(201, 162, 75, .28),
                  ),
                ),
                child: Text(
                  'Esc',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: .80),
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              // زر الإغلاق (Esc).
              Tooltip(
                message: 'إغلاق (Esc)',
                child: InkWell(
                  key: const Key('dock-close'),
                  customBorder: const CircleBorder(),
                  onTap: onClose,
                  child: Container(
                    width: 34,
                    height: 34,
                    margin: const EdgeInsetsDirectional.only(start: 8),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: .09),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: const Color.fromRGBO(201, 162, 75, .26),
                      ),
                    ),
                    child: const Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: BrandColors.goldLight,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
