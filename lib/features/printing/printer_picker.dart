/// ============================================================================
///  م386 — اختيارُ الطابعةِ والطباعةُ المباشرة: مسلكُ التجربة
/// ============================================================================
///
///  مطلبُ المالك: «أكمل مرحلةَ الطباعة المباشرة واجعله متوافقاً مع أنواعٍ
///  كثيرةٍ من الطابعات الصغيرة والمنتشرة».
///
///  ## 🔴 والقاعدةُ الحاكمةُ هنا: **الطباعةُ المباشرةُ تُضاف ولا تحلّ محلَّ شيء**
///
///  المشاركةُ وطباعةُ النظام **تعملان مع أيِّ طابعةٍ دائماً**، وهما موجودتان
///  سلفاً في بطاقة اللاصقة. فأيُّ فشلٍ في المسار المباشر **لا يترك المستخدمَ
///  بلا مخرج** — بل يُحوّله إليهما بنصٍّ صريح.
///
///  ولذلك لا يُخفى المسارُ القديمُ ولا يُزاح: زرٌّ رابعٌ يُضاف فوقَه.
library;

import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart' show BrandColors;
import '../patients/file_code_label.dart' show ThermalRaster;
import 'ble_transport.dart';
import 'thermal_protocol.dart';
import 'thermal_transport.dart';

/// النقلُ المستعمَل — يُستبدل في الاختبار.
///
/// 🔴 ومنفذُ الاستبدالِ هذا هو ما يجعل مسلكَ الواجهةِ **قابلاً للاختبار**
/// بلا بلوتوث: تُحقن نسخةٌ مزيَّفةٌ فتُختبر القائمةُ والرسائلُ والحراسة.
ThermalTransport Function() thermalTransportFactory =
    () => BleThermalTransport();

/// م386 — المهلةُ بين قطعِ BLE — **منفذُ اختبارٍ** ثانٍ.
///
/// 🔴 ولماذا لزم: المهلةُ في الإنتاج ضرورةٌ (الطابعاتُ الرخيصةُ تُهمل الكتابةَ
/// التالية إن وصلت قبل أن تفرغ من الأولى). لكنّ لاصقةً كاملةً مئاتُ قطعٍ ⇒
/// ثوانٍ من الانتظار الحقيقيّ، و`pumpAndSettle` لا يتجاوزها فتُقاس القطعُ
/// **ناقصةً** فيسقط اختبارٌ صحيح. ⇒ تُصفَّر في الاختبار وحدَه.
Duration thermalChunkGap = const Duration(milliseconds: 8);

/// يفتح ورقةَ اختيارِ الطابعةِ ثمّ يطبع [raster] عليها.
Future<void> showDirectPrintSheet(
  BuildContext context,
  ThermalRaster raster,
) async {
  final transport = thermalTransportFactory();
  if (!transport.isSupported) {
    // ══════════════════════════════════════════════════════════════════
    //  م387 — 🔴 **تصحيحُ رسالةٍ كانت تكذب**
    // ══════════════════════════════════════════════════════════════════
    //
    //  النصُّ السابق: «متاحةٌ على **الهاتف** فقط. على الكمبيوتر استعمل…».
    //  وقد أرسل المالكُ صورةً وهو **على الهاتف** والرسالةُ تقول له استعملها
    //  على الهاتف. أي أنّها تُرسله إلى حيث يقف أصلاً.
    //
    //  والجذر: كُتب النصُّ لسببٍ واحدٍ («أنت على المكتب»)، ثمّ صار
    //  `isSupported` يعيد `false` **دائماً** بعد نزع حزمة البلوتوث في
    //  م386/ب — فبقيت الرسالةُ تشرح سبباً لم يعد هو السبب.
    //
    //  🔴 وهذا يخالف قاعدةَ المشروع صريحاً: **حجبٌ بمخرجٍ زائفٍ أسوأُ من
    //  حجبٍ بلا مخرج** — لأنّ المستخدمَ يُعيد المحاولةَ مرّةً بعد مرّةٍ على
    //  طريقٍ لن يعمل أبداً.
    //
    //  ⇒ النصُّ الآن يقول **السببَ الحقيقيّ** ويسمّي بديلَين **يعملان مع
    //  أيِّ طابعة** — وكلاهما حاضرٌ في البطاقة نفسِها تحت هذا الزرّ.
    _toast(
        context,
        'الطباعة المباشرة بالبلوتوث معلَّقة مؤقتاً — لم تكن متوافقة مع '
        'التطبيق فأُوقفت حتى تُستكمل بأمان.\n\n'
        'استعمل «مشاركة» لإرسال البطاقة إلى تطبيق الطابعة، أو «طباعة '
        'النظام أو PDF» — وكلاهما يعمل مع أي طابعة.');
    return;
  }
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _PickerSheet(transport: transport, raster: raster),
  );
}

/// م426 — طباعةٌ فوريةٌ على طابعةٍ محفوظةٍ (بلا منتقي).
///
/// مطلبُ المالك: «من ملف المريض يطبع فوراً بدون اختيار» — فبعد أن تُختار
/// الطابعةُ في الإعدادات مرّةً، تُحفظ ويُطبع عليها بنقرةٍ واحدة. يعيد `true`
/// حين يُطبع (أو يُحاول) على المختارة، و`false` حين لا مختارةَ فيُفتح
/// المنتقي (السلوكُ القديم) بدل أن يصمت.
Future<bool> printOnSavedPrinter(
  BuildContext context,
  ThermalRaster raster, {
  required String? deviceId,
  required String? deviceName,
  String? familyId,
}) async {
  if (deviceId == null || deviceId.isEmpty) return false;
  final transport = thermalTransportFactory();
  if (!transport.isSupported) return false;
  final family = familyId == null
      ? null
      : PrinterFamily.values
          .where((f) => f.name == familyId)
          .cast<PrinterFamily?>()
          .firstWhere((f) => true, orElse: () => null);
  _toast(context, 'أطبع على «$deviceName»… لا تُبعد الهاتف عن الطابعة');
  final report = await printRaster(
    transport: transport,
    device: ThermalDevice(id: deviceId, name: deviceName ?? 'الطابعة'),
    raster: raster,
    overrideFamily: family,
    betweenChunks: thermalChunkGap,
  );
  if (context.mounted) _toast(context, printReportMessage(report));
  return true;
}

void _toast(BuildContext c, String m) => showDialog<void>(
      context: c,
      builder: (d) => AlertDialog(
        key: const Key('print-msg'),
        content: SingleChildScrollView(
          child: Text(m, style: const TextStyle(fontSize: 12.5, height: 1.7)),
        ),
        actions: [
          TextButton(
            key: const Key('print-msg-close'),
            onPressed: () => Navigator.pop(d),
            child: const Text('حسناً'),
          ),
        ],
      ),
    );

class _PickerSheet extends StatefulWidget {
  const _PickerSheet({required this.transport, required this.raster});

  final ThermalTransport transport;
  final ThermalRaster raster;

  @override
  State<_PickerSheet> createState() => _PickerSheetState();
}

class _PickerSheetState extends State<_PickerSheet> {
  List<ThermalDevice>? _devices;
  bool _scanning = false;
  bool _printing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scan();
  }

  Future<void> _scan() async {
    setState(() {
      _scanning = true;
      _error = null;
    });
    List<ThermalDevice> found;
    try {
      found = await widget.transport.scan();
    } catch (_) {
      // 🔴 أكثرُ سببٍ واقعيٍّ: البلوتوثُ مطفأٌ أو الإذنُ مرفوض. والرسالةُ
      //  تسمّي الاثنين لأنّ المستخدمَ لا يُفرّق بينهما ولا يجب أن يُفرّق.
      if (mounted) {
        setState(() {
          _scanning = false;
          _error = 'تعذّر البحث عن الطابعات — تأكّد أن البلوتوث مشغَّل وأن '
              'التطبيق مسموح له بالوصول إلى «الأجهزة القريبة»، ثم أعد '
              'المحاولة. أو استعمل «مشاركة» أو «طباعة النظام».';
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _devices = found;
      _scanning = false;
    });
  }

  Future<void> _print(ThermalDevice d, {PrinterFamily? override}) async {
    if (_printing) return;
    setState(() => _printing = true);

    final report = await printRaster(
      transport: widget.transport,
      device: d,
      raster: widget.raster,
      overrideFamily: override,
      betweenChunks: thermalChunkGap,
    );

    if (!mounted) return;
    setState(() => _printing = false);
    // 🔴 النجاحُ يُغلق الورقةَ والفشلُ **يُبقيها مفتوحةً**: فالمستخدمُ
    //  يحتاج أن يُعيد المحاولةَ أو يختار طابعةً أخرى بلا أن يبدأ من جديد.
    if (report.ok) Navigator.of(context).pop();
    if (!mounted) return;
    _toast(context, printReportMessage(report));
  }

  /// يسأل عن النوعِ يدوياً حين يتعذّر الكشفُ — **مخرجُ التوافق**.
  ///
  /// 🔴 وهو ما يجعل الوعدَ «متوافقٌ مع أنواعٍ كثيرة» صحيحاً: جدولُ الأسماء
  /// سيتقادم، وموديلٌ جديدٌ باسمٍ غريبٍ يبقى قابلاً للاستعمال لأنّ المالكَ
  /// يقدر أن يقول «هذه ESC/POS» ويجرّب. وبلا هذا الخيار كان «غيرُ معروف»
  /// طريقاً مسدوداً.
  Future<void> _askFamily(ThermalDevice d) async {
    final f = await showDialog<PrinterFamily>(
      context: context,
      builder: (dCtx) => AlertDialog(
        key: const Key('pick-family'),
        title: const Text('حدّد نوع الطابعة', style: TextStyle(fontSize: 14)),
        content: const SingleChildScrollView(
          child: Text(
            'لم أتعرّف على النوع من اسم الطابعة. جرّب النوع الأول أولاً — '
            'فهو الأشيع. وإن خرج ورق فارغ أو أسود فأوقف الطابعة وجرّب الثاني.',
            style: TextStyle(fontSize: 12, height: 1.7),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dCtx),
            child: const Text('إلغاء'),
          ),
          TextButton(
            key: const Key('pick-escpos'),
            onPressed: () => Navigator.pop(dCtx, PrinterFamily.escPos),
            child: const Text('الشائع (ESC/POS)'),
          ),
          TextButton(
            key: const Key('pick-cat'),
            onPressed: () => Navigator.pop(dCtx, PrinterFamily.catBle),
            child: const Text('طابعة صغيرة خاصة'),
          ),
        ],
      ),
    );
    if (f == null || !mounted) return;
    await _print(d, override: f);
  }

  @override
  Widget build(BuildContext context) {
    final devices = _devices;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('اختر الطابعة',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900)),
            const SizedBox(height: 4),
            Text('الأقرب أولاً — تأكّد أن الطابعة مشغَّلة',
                style: TextStyle(fontSize: 11, color: BrandColors.mut)),
            const SizedBox(height: 10),
            if (_scanning)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2)),
                    SizedBox(width: 10),
                    Text('أبحث…', style: TextStyle(fontSize: 12.5)),
                  ],
                ),
              )
            else if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Text(_error!,
                    key: const Key('print-scan-error'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontSize: 12.5, height: 1.7, color: BrandColors.red)),
              )
            else if (devices == null || devices.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 10),
                child: Text(
                  'لم أجد طابعات قريبة. شغّل الطابعة وقرّبها ثم أعد البحث — '
                  'أو استعمل «مشاركة» أو «طباعة النظام»، وكلاهما يعمل مع أي '
                  'طابعة.',
                  key: Key('print-none'),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.5, height: 1.7),
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 260),
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final d in devices)
                      ListTile(
                        key: Key('printer-${d.id}'),
                        enabled: !_printing,
                        dense: true,
                        leading: Icon(
                          d.family == PrinterFamily.unknown
                              ? Icons.help_outline_rounded
                              : Icons.print_rounded,
                          color: d.family == PrinterFamily.unknown
                              ? BrandColors.mut
                              : BrandColors.brandIcon,
                        ),
                        title: Text(d.name,
                            style: const TextStyle(
                                fontSize: 13, fontWeight: FontWeight.w700)),
                        // 🔴 يُخبر بالنوعِ **قبل** الطباعة لا بعدها: فالمالكُ
                        //  يعرف أنّ الجهازَ مجهولٌ فيتوقّع سؤالَ التحديد.
                        subtitle: Text(printerFamilyMessage(d.family, d.name),
                            style: TextStyle(
                                fontSize: 10.5, color: BrandColors.mut)),
                        onTap: () => d.family == PrinterFamily.unknown
                            ? _askFamily(d)
                            : _print(d),
                      ),
                  ],
                ),
              ),
            if (_printing)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('أطبع… لا تُبعد الهاتف عن الطابعة',
                    key: Key('print-busy'),
                    style: TextStyle(fontSize: 12)),
              ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: TextButton.icon(
                    key: const Key('print-rescan'),
                    onPressed: (_scanning || _printing) ? null : _scan,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('إعادة البحث',
                        style: TextStyle(fontSize: 12.5)),
                  ),
                ),
                Expanded(
                  child: TextButton(
                    key: const Key('print-close'),
                    onPressed:
                        _printing ? null : () => Navigator.of(context).pop(),
                    child: const Text('إغلاق',
                        style: TextStyle(fontSize: 12.5)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
