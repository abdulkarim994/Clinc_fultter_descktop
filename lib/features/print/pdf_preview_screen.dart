/// م200 — معاينةُ PDF لنسخة الكمبيوتر: عرضٌ كامل قبل الطباعة، وتنقّلُ
/// صفحات، وطباعةٌ مباشرة، وحفظٌ بمكانٍ يختاره المستخدم.
///
///  البلاغ: «الطباعة على نسخة الكمبيوتر لا تعمل حالياً في جميع أقسام
///  التطبيق». والجذر المقيس ليس في إضافة الطباعة (مسجَّلةٌ سليمة في
///  `generated_plugin_registrant.cc` وpdfium يُشحَن) ولا في الخطوط
///  (أصولٌ محلية بلا شبكة)، بل في **قيمةِ إرجاعٍ مُهمَلة**:
///
///    `Printing.layoutPdf` نوعُها `Future<bool>`. وعلى ويندوز يُبلَّغ
///    الفشلُ أو الإلغاء بـ`completed:false` **بلا مفتاح `error`**
///    (`printing/windows/print_job.cpp`)، فيكمل المستقبل بـ`false`
///    **ولا يرفع استثناء** (`method_channel.dart`). والبوابةُ المركزية
///    كانت تُهمل القيمة وتعيد «أُرسل إلى الطابعة» — فلا يُجرَّب تراجعٌ
///    ولا يعلم المستخدم شيئاً. كلُّ زرِّ طباعةٍ يُظهر نجاحاً ولا يُنتج شيئاً.
///
///  ومفاقمةٌ خاصةٌ بويندوز: الحوارُ القديم (`PrintDlg`) يُفتح بـ
///  `hwndOwner = nullptr` فقد يظهر **خلف** نافذة التطبيق، فيبدو أن
///  «لا شيء حدث» حتى لو عمل كلُّ شيء.
///
///  ولأن المالك طلب «معاينةٌ داخل نافذة مناسبة للكمبيوتر، وتنقّلٌ بين
///  الصفحات، وطباعةٌ مباشرة، وحفظُ PDF، ولا إرسالَ بلا معاينة» — فهذه
///  الشاشة هي الجواب: `PdfPreview` من حزمة printing تعرض الصفحات عبر
///  pdfium نفسه (يعمل على ويندوز)، ونضيف حفظاً بمسارٍ يختاره المستخدم
///  لأن مجلد `exports` الداخلي يُمسح عند تصغير النافذة (م200/ج).
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart'
    show FileSaveLocation, XTypeGroup, getSaveLocation;
import 'package:flutter/material.dart';
import 'package:printing/printing.dart';

import '../../core/theme/app_theme.dart' show BrandColors;

/// نتيجةُ المعاينة كما تُعرض للمستخدم في السناك بار.
enum PdfPreviewOutcome { printed, saved, closed, failed }

/// يعرض معاينةَ [bytes] في نافذةٍ مناسبةٍ للكمبيوتر. يعيد وصفاً عربياً.
Future<String> showDesktopPdfPreview(
  BuildContext context,
  Uint8List bytes,
  String filename,
) async {
  final res = await showDialog<String>(
    context: context,
    barrierDismissible: true,
    builder: (_) => _PdfPreviewDialog(bytes: bytes, filename: filename),
  );
  return res ?? 'أُغلقت المعاينة';
}

class _PdfPreviewDialog extends StatefulWidget {
  const _PdfPreviewDialog({required this.bytes, required this.filename});
  final Uint8List bytes;
  final String filename;

  @override
  State<_PdfPreviewDialog> createState() => _PdfPreviewDialogState();
}

class _PdfPreviewDialogState extends State<_PdfPreviewDialog> {
  String _note = '';
  bool _busy = false;

  /// حفظٌ بمسارٍ يختاره المستخدم. لماذا لا مجلد التطبيق: `sweepEphemeral`
  /// يمسح `exports` عند `hidden`/`detached`، و**تصغيرُ النافذة** على ويندوز
  /// يُطلق `hidden` — فأي ملفٍ يُحفظ هناك يختفي بلا أن يفهم المستخدم لماذا.
  Future<void> _save() async {
    setState(() {
      _busy = true;
      _note = '';
    });
    try {
      final FileSaveLocation? loc = await getSaveLocation(
        suggestedName: widget.filename,
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'PDF',
            extensions: ['pdf'],
            mimeTypes: ['application/pdf'],
          ),
        ],
      );
      if (loc == null) {
        if (mounted) setState(() => _busy = false);
        return; // ألغى المستخدم — لا رسالةَ خطأ
      }
      var path = loc.path;
      if (!path.toLowerCase().endsWith('.pdf')) path = '$path.pdf';
      await File(path).writeAsBytes(widget.bytes, flush: true);
      if (!mounted) return;
      Navigator.of(context).pop('حُفظ في $path');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _note = 'تعذّر الحفظ: $e';
      });
    }
  }

  /// طباعةٌ مباشرة — **وتقرأ نتيجة العملية** بدل إهمالها. الإلغاء ليس
  /// فشلاً، وغيابُ طابعةٍ ليس نجاحاً؛ التمييز بينهما هو كل الفرق.
  Future<void> _print() async {
    setState(() {
      _busy = true;
      _note = '';
    });
    try {
      final ok = await Printing.layoutPdf(
        onLayout: (_) async => widget.bytes,
        name: widget.filename,
        // ويندوز: الحوار الحديث مملوكٌ لنافذة التطبيق فلا يظهر خلفها.
        usePrinterSettings: false,
      );
      if (!mounted) return;
      if (ok) {
        Navigator.of(context).pop('أُرسل إلى الطابعة');
        return;
      }
      setState(() {
        _busy = false;
        _note = 'لم تُرسل الطباعة — إن لم تكن هناك طابعة فاحفظ الملف PDF.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _note = 'تعذّرت الطباعة: $e — يمكنك حفظ الملف PDF.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final w = (size.width * .82).clamp(640.0, 1100.0);
    final h = (size.height * .88).clamp(480.0, 1000.0);
    return Dialog(
      key: const Key('pdf-preview-dialog'),
      insetPadding: const EdgeInsets.all(20),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: SizedBox(
        width: w,
        height: h,
        child: Column(
          children: [
            // ترويسة: اسم الملف وزر الإغلاق.
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              color: BrandColors.surface2,
              child: Row(
                children: [
                  const Icon(
                    Icons.picture_as_pdf_rounded,
                    size: 20,
                    color: BrandColors.gold,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      widget.filename,
                      key: const Key('pdf-preview-title'),
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    key: const Key('pdf-preview-close'),
                    tooltip: 'إغلاق',
                    onPressed: _busy
                        ? null
                        : () => Navigator.of(context).pop('أُغلقت المعاينة'),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
            ),
            // المعاينة نفسها: كل الصفحات بتمرير، وpdfium يرسمها على ويندوز.
            Expanded(
              child: PdfPreview(
                key: const Key('pdf-preview-body'),
                build: (_) async => widget.bytes,
                // أزرارُ الحزمة تُطفأ: لنا شريطُنا العربي أدناه، ولأن
                // زرَّ الطباعة الداخلي يُهمل نتيجته كما كانت البوابة.
                allowPrinting: false,
                allowSharing: false,
                canChangePageFormat: false,
                canChangeOrientation: false,
                canDebug: false,
                useActions: false,
                // م476 — خلفيةُ الصفحةِ تتبع الثيم (لا رمادياً فاتحاً ثابتاً في الداكن).
                scrollViewDecoration: BoxDecoration(
                  color: BrandColors.darkMode
                      ? const Color(0xFF0B2A20)
                      : const Color(0xFFEDEDED),
                ),
                loadingWidget: const Center(
                  child: CircularProgressIndicator(strokeWidth: 2.4),
                ),
              ),
            ),
            if (_note.isNotEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                color: const Color.fromRGBO(239, 68, 68, .08),
                child: Text(
                  _note,
                  key: const Key('pdf-preview-note'),
                  style: const TextStyle(
                    fontSize: 12,
                    height: 1.6,
                    fontWeight: FontWeight.w700,
                    color: BrandColors.red,
                  ),
                ),
              ),
            // شريطُ الأفعال — بالعربية وبترتيب RTL الطبيعي.
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: BrandColors.line)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'راجع الملف قبل الطباعة.',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: BrandColors.ink.withValues(alpha: .6),
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  OutlinedButton.icon(
                    key: const Key('pdf-preview-save'),
                    onPressed: _busy ? null : _save,
                    icon: const Icon(Icons.save_alt_rounded, size: 18),
                    label: const Text('حفظ PDF'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    key: const Key('pdf-preview-print'),
                    onPressed: _busy ? null : _print,
                    icon: _busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2.2),
                          )
                        : const Icon(Icons.print_rounded, size: 18),
                    label: const Text('طباعة'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
