/// م200 — بلاغ المالك: «الطباعة على نسخة الكمبيوتر لا تعمل حالياً في جميع
/// أقسام التطبيق»، مع طلبٍ صريح: معاينةُ PDF قبل الطباعة، وتنقّلٌ بين
/// الصفحات، وطباعةٌ مباشرة، وحفظُ PDF، و«لا يتم إرسال الطباعة مباشرة بدون
/// معاينة».
///
///  **الجذر المقيس — وليس ما يبدو:**
///   • إضافةُ الطباعة مسجَّلةٌ سليمة على ويندوز
///     (`windows/flutter/generated_plugin_registrant.cc`) وpdfium يُشحَن.
///   • الخطوطُ العربية أصولٌ محلية (Cairo + Amiri) بلا أي طلبِ شبكة.
///   • ولا حارسَ منصّةٍ يُعطّل الطباعة على ويندوز في الكود كله.
///
///  العطلُ **قيمةُ إرجاعٍ مُهمَلة**: `Printing.layoutPdf` نوعُها
///  `Future<bool>`، وعلى ويندوز يُبلَّغ الفشلُ أو الإلغاء بـ
///  `completed:false` **بلا مفتاح `error`**، فيكمل المستقبل بـ`false`
///  ولا يرفع استثناء. والبوابةُ المركزية كانت تُهمل القيمة وتعيد
///  «أُرسل إلى الطابعة» — فلا تُجرَّب المشاركة ولا يُحفظ ملف، ويرى
///  المستخدم نجاحاً أخضر ولا يُطبع شيء.
///
///  ومفاقمتان خاصتان بويندوز:
///   • الحوار القديم يُفتح بمالكٍ فارغ فيظهر خلف نافذة التطبيق.
///   • **تصغيرُ النافذة يُطلق `hidden`**، وكانسُ المؤقتات يمحو مجلد
///     `exports` — فأي PDF حُفظ يختفي.
///
///  هذه الاختبارات تحرس العقد: البوابةُ تقرأ النتيجة، والتراجعُ يعمل،
///  والمعاينةُ هي المسار على الكمبيوتر، والصادراتُ تنجو من التصغير.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/features/desktop/security/temp_cleaner.dart'
    show sweepEphemeral;
import 'package:dental_clinic_flutter/features/print/print_service.dart'
    show decodeLogoDataUrl;
import 'package:dental_clinic_flutter/features/print/reports.dart';
import 'package:flutter_test/flutter_test.dart';

/// خطوطُ الطباعة الحقيقية من الأصول — نُثبت أنها محلية بلا شبكة.
Future<PdfFonts> _fonts() async {
  final dir = Directory.current.path;
  ByteData load(String rel) {
    final b = File('$dir/$rel').readAsBytesSync();
    return ByteData.view(Uint8List.fromList(b).buffer);
  }

  return PdfFonts(
    regular: load('assets/fonts/Cairo-Regular.ttf'),
    bold: load('assets/fonts/Cairo-Bold.ttf'),
    fallback: load('assets/fonts/Amiri-Regular.ttf'),
  );
}

void main() {
  group('م200/١ — أصولُ الطباعة موجودةٌ محلياً (لا شبكة، لا خطٌّ ناقص)', () {
    test('الخطوط الثلاثة موجودةٌ في الأصول', () {
      for (final f in [
        'assets/fonts/Cairo-Regular.ttf',
        'assets/fonts/Cairo-Bold.ttf',
        'assets/fonts/Amiri-Regular.ttf',
      ]) {
        expect(File(f).existsSync(), isTrue, reason: '$f مفقود');
        expect(File(f).lengthSync(), greaterThan(1000));
      }
    });

    test('إضافةُ الطباعة مسجَّلةٌ في مُسجِّل إضافات ويندوز', () {
      final reg =
          File('windows/flutter/generated_plugin_registrant.cc').readAsStringSync();
      expect(reg.contains('printing_plugin.h'), isTrue);
      expect(reg.contains('PrintingPluginRegisterWithRegistrar'), isTrue,
          reason: 'لو غابت لما عملت الطباعة أصلاً — وهي حاضرة');
      final cmake =
          File('windows/flutter/generated_plugins.cmake').readAsStringSync();
      expect(cmake.contains('printing'), isTrue);
      expect(cmake.contains('file_selector_windows'), isTrue,
          reason: 'حفظُ PDF بمسارٍ يختاره المستخدم يعتمد عليها');
    });
  });

  group('م200/٢ — البوابة المركزية تقرأ النتيجة ولا تُهملها', () {
    test('الكود لا يُهمل نتيجة layoutPdf ولا sharePdf', () {
      final src =
          File('lib/features/print/print_service.dart').readAsStringSync();
      // العطل الأصلي: `await Printing.layoutPdf(...)` بلا قراءة القيمة.
      expect(src.contains('final ok =\n        await Printing.layoutPdf') ||
          src.contains('final ok = await Printing.layoutPdf'), isTrue,
          reason: 'القيمة يجب أن تُلتقط في متغيّر');
      expect(src.contains("if (ok) return 'أُرسل إلى الطابعة'"), isTrue,
          reason: 'النجاح مشروطٌ بالنتيجة لا مفترضاً');
      expect(src.contains('final shared = await Printing.sharePdf'), isTrue);
      expect(src.contains("if (shared) return 'فُتحت المشاركة'"), isTrue);
      // ولا يبقى الإعلانُ غير المشروط.
      expect(
        src.contains(
            "await Printing.layoutPdf(onLayout: (_) async => bytes, name: filename);\n    return 'أُرسل"),
        isFalse,
        reason: 'الإعلانُ غير المشروط هو العطل نفسه',
      );
    });

    test('الكمبيوتر يمرّ بالمعاينة قبل أي إرسال', () {
      final src =
          File('lib/features/print/print_service.dart').readAsStringSync();
      expect(src.contains('isDesktopUi(context)'), isTrue);
      expect(src.contains('showDesktopPdfPreview(context, bytes, filename)'),
          isTrue, reason: 'طلب المالك: لا إرسال بلا معاينة');
      // والمعاينة قبل layoutPdf **داخل جسم الدالة** (لا في الترويسة:
      // تعليقُ رأس الملف يذكر layoutPdf أيضاً فيخدع البحث الساذج).
      final body = src.substring(src.indexOf('Future<String> printOrSharePdf'));
      expect(body.indexOf('showDesktopPdfPreview'),
          lessThan(body.indexOf('Printing.layoutPdf')),
          reason: 'لا إرسالَ قبل معاينة');
    });

    test('كلُّ مسارات الطباعة تمرّ بالبوابة وتمرّر السياق', () {
      final lib = Directory('lib');
      var calls = 0, withContext = 0;
      for (final f in lib
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))) {
        if (f.path.endsWith('print_service.dart')) continue;
        final src = f.readAsStringSync();
        var i = 0;
        while (true) {
          i = src.indexOf('printOrSharePdf(', i);
          if (i < 0) break;
          calls++;
          // نقرأ 400 محرفاً بعد النداء ونتحقق من وجود السياق فيه.
          final tail = src.substring(i, (i + 400).clamp(0, src.length));
          final close = tail.indexOf(');');
          if (close > 0 && tail.substring(0, close).contains('context:')) {
            withContext++;
          }
          i += 16;
        }
      }
      expect(calls, greaterThanOrEqualTo(20),
          reason: 'الجرد: أكثر من عشرين مسار طباعة');
      expect(withContext, calls,
          reason: 'مسارٌ بلا سياق = مسارٌ بلا معاينةٍ على الكمبيوتر');
    });
  });

  group('م200/٣ — شاشةُ المعاينة تملك ما طلبه المالك', () {
    test('طباعةٌ مباشرة وحفظُ PDF وإغلاق — وقراءةُ نتيجة الطباعة', () {
      final src = File('lib/features/print/pdf_preview_screen.dart')
          .readAsStringSync();
      for (final k in [
        "Key('pdf-preview-dialog')",
        "Key('pdf-preview-print')",
        "Key('pdf-preview-save')",
        "Key('pdf-preview-close')",
        "Key('pdf-preview-body')",
      ]) {
        expect(src.contains(k), isTrue, reason: '$k مفقود');
      }
      expect(src.contains('PdfPreview('), isTrue,
          reason: 'عرضُ كل الصفحات بتمرير — pdfium يرسمها على ويندوز');
      expect(src.contains('final ok = await Printing.layoutPdf'), isTrue);
      expect(src.contains('getSaveLocation('), isTrue,
          reason: 'الحفظ بمسارٍ يختاره المستخدم لا في مجلدٍ يُكنس');
    });

    test('لا يُعلن نجاحاً حين تعود الطباعة بـfalse', () {
      final src = File('lib/features/print/pdf_preview_screen.dart')
          .readAsStringSync();
      final i = src.indexOf('final ok = await Printing.layoutPdf');
      final after = src.substring(i);
      expect(after.contains('if (ok) {'), isTrue);
      expect(after.contains('لم تُرسل الطباعة'), isTrue,
          reason: 'الرسالةُ صادقة: لم تُرسل، واقترحْ حفظ PDF');
    });
  });

  group('م200/٤ — الصادرات تنجو من تصغير النافذة', () {
    test('تصغيرٌ (hidden) لا يمسح exports، وإغلاقٌ (detached) يمسحها', () async {
      final tmp = Directory.systemTemp.createTempSync('m200_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final exports = Directory('${tmp.path}/exports')..createSync();
      final cache = Directory('${tmp.path}/cache')..createSync();
      File('${exports.path}/report.pdf').writeAsStringSync('x');
      File('${cache.path}/junk.tmp').writeAsStringSync('x');

      // تصغير: نُبقي الصادرات ونكنس المؤقتات.
      await sweepEphemeral(tmp.path, removeExports: false);
      expect(File('${exports.path}/report.pdf').existsSync(), isTrue,
          reason: 'تصغيرُ النافذة على ويندوز يُطلق hidden — لا إغلاق');
      expect(File('${cache.path}/junk.tmp').existsSync(), isFalse);

      // إغلاقٌ فعلي: تُكنس.
      await sweepEphemeral(tmp.path);
      expect(File('${exports.path}/report.pdf').existsSync(), isFalse);
    });

    test('الغلافُ الحيّ يمرّر الشرط الصحيح', () {
      final src = File('lib/features/desktop/desktop_shell.dart')
          .readAsStringSync();
      expect(src.contains('removeExports: closing'), isTrue);
      expect(
        src.contains('final closing = state == AppLifecycleState.detached;'),
        isTrue,
        reason: 'الإغلاقُ وحده يمحو، لا التصغير',
      );
    });
  });

  group('م200/٥ — توليدُ PDF عربي صحيح (صفحةٌ وصفحات وجدولٌ طويل)', () {
    test('جدولٌ قصير ⇒ ملفُ PDF صالح', () async {
      final bytes = await simpleTablePdf(
        await _fonts(),
        title: 'كشف حساب',
        subtitle: '2026-08',
        headers: const ['التاريخ', 'البيان', 'المبلغ'],
        rows: const [
          ['2026-08-01', 'دفعة نقدية', '150,000'],
          ['2026-08-02', 'تحويل', '75,500'],
        ],
        totRow: const ['', 'الإجمالي', '225,500'],
      );
      expect(bytes.length, greaterThan(1000));
      // توقيعُ PDF الحقيقي.
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    });

    test('جدولٌ طويل (200 صفاً) ⇒ صفحاتٌ متعددة بلا انهيار', () async {
      final rows = <List<String>>[
        for (var i = 1; i <= 200; i++)
          ['2026-08-${(i % 28) + 1}', 'مريض رقم $i — معالجة عصب', '${i * 1000}'],
      ];
      final bytes = await simpleTablePdf(
        await _fonts(),
        title: 'تقريرٌ طويل',
        headers: const ['التاريخ', 'البيان', 'المبلغ'],
        rows: rows,
      );
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
      // ملفٌ متعدد الصفحات أكبر بكثير من صفحةٍ واحدة.
      expect(bytes.length, greaterThan(8000));
      final body = String.fromCharCodes(bytes);
      expect(body.contains('/Page'), isTrue);
    });

    test('أرقامٌ ومبالغُ ونصٌّ عربي طويل لا يُسقط التوليد', () async {
      final bytes = await simpleTablePdf(
        await _fonts(),
        title: 'فاتورةٌ تجريبية — د. عبدالكريم الإبراهيم',
        subtitle: 'العيادة المركزية · آب 2026',
        headers: const ['البند', 'الكمية', 'السعر', 'الإجمالي'],
        rows: const [
          ['تركيبة زيركون كاملة السيراميك', '3', '40,000', '120,000'],
          ['حشو عصب خلفي مع بناء لبّي', '1', '85,750', '85,750'],
        ],
        totRow: const ['', '', 'الإجمالي', '205,750'],
      );
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    });

    test('الشعارُ المرمَّز يُفكّ، وSVG يُتجاهل بلا انهيار', () {
      // بكسلٌ شفاف PNG صالح.
      const png =
          'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJ'
          'AAAADUlEQVR42mP8z8DwHwAFAAH/q842iQAAAABJRU5ErkJggg==';
      expect(decodeLogoDataUrl(png), isNotNull);
      expect(decodeLogoDataUrl('data:image/svg+xml;base64,PHN2Zy8+'), isNull);
      expect(decodeLogoDataUrl(null), isNull);
      expect(decodeLogoDataUrl('غير صالح'), isNull);
    });
  });

  group('م200/٦ — طباعةُ إجمالي الخزينة (كان الفرعَ الوحيد بلا طباعة)', () {
    test('الزرُّ ودالتُه موجودان ويمرّان بالبوابة', () {
      final src = File('lib/features/finance/treasury_tables.dart')
          .readAsStringSync();
      expect(src.contains("Key('tr2-tot-print')"), isTrue);
      expect(src.contains('_printTotals(context, ref)'), isTrue);
      final totals = src.substring(src.indexOf('class TreasuryTotalsTable'));
      expect(
        RegExp(r"onPressed:\s*staffAllowed\('print'\)\s*&&\s*_scopedPrintAllowed\(ref\)")
            .hasMatch(totals),
        isTrue,
        reason: 'الطباعة صلاحيةٌ — الزرُّ يُعطَّل بلا إذن أو نطاق صالح',
      );
      final i = totals.indexOf('Future<void> _printTotals');
      final end = totals.indexOf('@override', i);
      expect(end, greaterThan(i));
      // Delimit the complete function, not a fixed-length prefix: scoped
      // reporting adds identity checks before the same print/share gateway.
      final fn = totals.substring(i, end);
      expect(fn.contains('printOrSharePdf('), isTrue);
      expect(fn.contains('context: context'), isTrue);
      expect(fn.contains('صافي الخزينة (بعد الخصم)'), isTrue,
          reason: 'المطبوعُ هو المرئي حرفاً بحرف');
      expect(fn.contains('إجمالي المقبوضات'), isTrue,
          reason: 'العضو المقيّد لا يطبع صافي الخزينة الشامل');
      expect(fn.lastIndexOf('_scopedPrintAllowed(ref)'), lessThan(fn.indexOf('printOrSharePdf(')));
      expect(fn.lastIndexOf('_scopedPrintAllowed(ref)'), greaterThan(fn.indexOf('await simpleTablePdf(')));
    });
  });
}
