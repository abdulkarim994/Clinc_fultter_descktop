/// ============================================================================
///  م383 — بطاقةُ المريض: ثلاثةُ مسالكَ للطباعة
/// ============================================================================
///
///  لماذا ثلاثةٌ ولا إرسالٌ مباشرٌ بالبلوتوث بعد
///  ─────────────────────────────────────────────
///  طابعةُ المالك من فئةٍ **عامّةٍ (Generic)** تُباع باسمٍ واحدٍ وفيها ثلاثُ
///  عائلاتِ بروتوكولٍ لا تتكلّم بعضها. والاسمُ التجاريُّ ورقمُ الموديل في
///  إعلانِ البيع **لا يحدّدان البروتوكول** — وقاعدةُ المشروع صريحة: لا
///  يُفترض بروتوكولُ BLE من شكل الطابعة أو اسمها.
///
///  ⇒ فبدل تنفيذٍ مخمَّنٍ يفشل عند أوّل تجربة، تُعطى **مسالكُ تعمل مع كلِّ
///  طابعاتِ الفئة**:
///
///  ① **حفظٌ في الصور** — ثمّ تُفتح صورةُ اللاصقة من تطبيق الطابعة نفسِه.
///     وكلُّ طابعاتِ هذه الفئة تُشحن بتطبيقٍ يطبع صورةً من المعرض.
///  ② **مشاركة** — تُسلّم الصورةَ إلى تطبيق الطابعة مباشرةً بلا مرورٍ
///     بالمعرض (أسرعُ نقرةً).
///  ③ **طباعةُ النظام / PDF** — لطابعةٍ مسجَّلةٍ في النظام أو لحفظ ملفٍّ
///     يُطبع دفعةً واحدة.
///
///  🔴 والإرسالُ المباشرُ يبقى **مطلباً معلَّقاً** لا مُسقَطاً: يلزمه اسمُ
///  البلوتوث الذي تُعلنه الطابعةُ لتحديد عائلتها، ثمّ حزمةُ BLE، ثمّ تجربةٌ
///  على الجهاز. ولا يُعلن مكتملاً قبل ذلك.
///
///  ولا يُدَّعى أنّ المشاركةَ لا تفشل
///  ─────────────────────────────────
///  كلُّ مسلكٍ هنا **يقول نتيجتَه**: النجاحُ يُخبر، والفشلُ يشرح ويعطي
///  البديل. فزرٌّ يُضغط فلا يحدث شيءٌ هو العطبُ الذي تُمنع الشاشةُ منه.
library;

import '../../core/theme/phone_glass_theme.dart';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/widgets/app_toast.dart' show showAppToast;
import '../printing/printer_picker.dart'
    show printOnSavedPrinter, showDirectPrintSheet;
import 'file_code_label.dart';
import '../../app/providers.dart' show appConfigProvider;
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// يعرض بطاقةَ رقمِ الملفِّ ومسالكَ إخراجِها.
Future<void> showFileCodeCard(BuildContext context, String code) async {
  final FileCodeLabel label;
  final ThermalRaster thermal;
  try {
    label = renderFileCodeLabel(code, modulePx: 12);
    // م386 — الصورةُ الحراريّةُ بمقاس رأسِ الطابعة الحقيقيّ (384 نقطة لورق
    //  57/58مم). وهي **مختلفةٌ عن `label.png`**: تلك للعرض والمشاركة، وهذه
    //  بتّاتٌ خامّةٌ يفهمها الرأسُ الحراريّ.
    thermal = renderFileCodeThermal(code);
  } catch (_) {
    showAppToast(context, 'رقم الملف غير صالح — أعد منحه من ترويسة الملف');
    return;
  }

  if (!context.mounted) return;
  // م426 — الطابعة المحفوظة في الإعدادات تُقرأ هنا وتُمرَّر للبطاقة: فوجودُها
  // يجعل «طباعة مباشرة» تطبع فوراً عليها بلا منتقي (مطلب المالك)، وغيابُها
  // يفتح المنتقي كما كان.
  // 🔴 القراءة متساهلة عمداً: بلا ProviderScope (اختبارٌ أو مسارٌ مجرَّد)
  // نعيد null فيعمل المنتقي — ولا يسقط الاستدعاء بـ«No ProviderScope found».
  Map<String, Object?>? savedPrinter;
  try {
    final cfg = ProviderScope.containerOf(context, listen: false)
        .read(appConfigProvider);
    savedPrinter = cfg['thermalPrinter'] is Map
        ? Map<String, Object?>.from(cfg['thermalPrinter'] as Map)
        : null;
  } catch (_) {
    savedPrinter = null;
  }
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _FileCodeCardSheet(
        code: code, label: label, thermal: thermal, savedPrinter: savedPrinter),
  );
}

class _FileCodeCardSheet extends StatefulWidget {
  const _FileCodeCardSheet({
    required this.code,
    required this.label,
    required this.thermal,
    this.savedPrinter,
  });

  final String code;
  final FileCodeLabel label;

  /// م386 — البتّاتُ الخامّةُ للطباعة المباشرة (لا `png` العرض).
  final ThermalRaster thermal;

  /// م426 — الطابعة المحفوظة في الإعدادات ({id, name, family}). وجودُها
  /// يجعل «طباعة مباشرة» تطبع فوراً بلا منتقي.
  final Map<String, Object?>? savedPrinter;

  @override
  State<_FileCodeCardSheet> createState() => _FileCodeCardSheetState();
}

class _FileCodeCardSheetState extends State<_FileCodeCardSheet> {
  bool _busy = false;

  Uint8List get _png => widget.label.png;

  void _say(String msg) {
    if (mounted) showAppToast(context, msg);
  }

  /// يشغّل عملاً ويضمن **خبراً في كلِّ نهاية** — نجاحاً أو فشلاً.
  Future<void> _run(Future<void> Function() job) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await job();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// م426 — طباعة مباشرة: على الطابعة المحفوظة فوراً بلا منتقي، وإلا المنتقي.
  Future<void> _printDirect(BuildContext ctx) async {
    final saved = widget.savedPrinter;
    if (saved != null && '${saved['id'] ?? ''}'.isNotEmpty) {
      final printed = await printOnSavedPrinter(
        ctx,
        widget.thermal,
        deviceId: '${saved['id']}',
        deviceName: '${saved['name'] ?? 'الطابعة'}',
        familyId: saved['family']?.toString(),
      );
      if (printed) return;
      // سقطت المحفوظة (حُذف إقرانها مثلاً) — نفتح المنتقي بدل الصمت.
    }
    if (ctx.mounted) showDirectPrintSheet(ctx, widget.thermal);
  }

  Future<void> _saveToGallery() => _run(() async {
        try {
          await Gal.putImageBytes(_png, name: 'file_${widget.code}');
          _say('حُفظت بطاقة ${widget.code} في الصور — '
              'افتحها الآن من تطبيق الطابعة واطبعها');
        } catch (_) {
          _say('تعذّر الحفظ في الصور — تحقّق من إذن الوصول للصور، '
              'أو استعمل «مشاركة» بدلاً منه');
        }
      });

  Future<void> _share() => _run(() async {
        try {
          await Share.shareXFiles(
            [
              XFile.fromData(_png,
                  mimeType: 'image/png', name: 'file_${widget.code}.png'),
            ],
            subject: 'بطاقة ملف ${widget.code}',
          );
          // 🔴 لا يُدَّعى أنّ الطابعةَ طبعت: المشاركةُ تسلّم الصورةَ فقط.
          _say('سُلّمت البطاقة — اختر تطبيق الطابعة لإتمام الطباعة');
        } catch (_) {
          _say('تعذّرت المشاركة — استعمل «حفظ في الصور» ثم اطبع من '
              'تطبيق الطابعة');
        }
      });

  Future<void> _printPdf() => _run(() async {
        try {
          // صفحةٌ بمقاس اللاصقة نفسِها لا A4 — وإلا خرج رمزٌ ضائعٌ في ورقة.
          final wPt = widget.label.width / kThermalDpi * 72;
          final hPt = widget.label.height / kThermalDpi * 72;
          final doc = pw.Document();
          doc.addPage(
            pw.Page(
              pageFormat: PdfPageFormat(wPt, hPt, marginAll: 0),
              build: (_) => pw.Center(
                child: pw.Image(pw.MemoryImage(_png), fit: pw.BoxFit.contain),
              ),
            ),
          );
          final bytes = await doc.save();
          final ok = await Printing.layoutPdf(
            onLayout: (_) => bytes,
            name: 'file_${widget.code}',
          );
          _say(ok
              ? 'أُرسلت البطاقة إلى الطباعة'
              : 'أُلغيت الطباعة — البطاقة ما زالت هنا');
        } catch (_) {
          _say('تعذّرت الطباعة على هذا الجهاز — '
              'استعمل «حفظ في الصور» ثم اطبع من تطبيق الطابعة');
        }
      });

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'بطاقة ملف ${widget.code}',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w900,
                color: GlassColors.of(context).brandText,
              ),
            ),
            const SizedBox(height: 10),
            // معاينةٌ لِما سيُطبع حرفياً — لا رسمٌ تقريبيّ.
            Container(
              padding: const EdgeInsets.all(8),
              color: Colors.white,
              child: Image.memory(_png, width: 150, filterQuality: FilterQuality.none),
            ),
            const SizedBox(height: 6),
            Text(
              'الرمز والرقم فقط — بلا اسم ولا هاتف',
              style: TextStyle(fontSize: 11, color: GlassColors.of(context).mut),
            ),
            const SizedBox(height: 14),
            if (_busy)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            // م386 — 🔴 **الطباعةُ المباشرة**: أوّلُ خيارٍ لأنّه مطلبُ المالك
            //  الأصليّ، وما تحته **بدائلُ تعمل دائماً** لا تُزاح ولا تُخفى.
            //  فأيُّ فشلٍ في المباشر يجد المستخدمُ تحته مخرجَين جاهزَين.
            _action(
              key: const Key('fc-direct'),
              icon: Icons.bluetooth_rounded,
              title: 'طباعة مباشرة على الطابعة',
              subtitle: widget.savedPrinter != null
                  ? 'فوراً على «${widget.savedPrinter!['name']}»'
                  : 'بلوتوث — للطابعات الحرارية الصغيرة',
              onTap: () => _printDirect(context),
            ),
            _action(
              key: const Key('fc-save'),
              icon: Icons.photo_library_rounded,
              title: 'حفظ في الصور',
              subtitle: 'ثم اطبعها من تطبيق الطابعة',
              onTap: _saveToGallery,
            ),
            _action(
              key: const Key('fc-share'),
              icon: Icons.share_rounded,
              title: 'مشاركة',
              subtitle: 'أرسلها إلى تطبيق الطابعة مباشرة',
              onTap: _share,
            ),
            _action(
              key: const Key('fc-print'),
              icon: Icons.print_rounded,
              title: 'طباعة النظام أو PDF',
              subtitle: 'لطابعة مسجَّلة في الجهاز',
              onTap: _printPdf,
            ),
          ],
        ),
      ),
    );
  }

  Widget _action({
    required Key key,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) =>
      ListTile(
        key: key,
        enabled: !_busy,
        leading: Icon(icon, color: GlassColors.of(context).brandIcon),
        title: Text(title,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
        subtitle: Text(subtitle,
            style: TextStyle(fontSize: 11, color: GlassColors.of(context).mut)),
        onTap: onTap,
      );
}
