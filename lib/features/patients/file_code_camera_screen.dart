/// ============================================================================
///  م385 — كاميرا الهاتف لقراءة بطاقة المريض
/// ============================================================================
///
///  مطلبُ المالك حرفياً: «أكمل قارئَ USB وكاميرا الهاتف... المسحُ يفتح الملفَّ
///  الصحيح، **ولا يلوّث حقولَ الكتابة أو يفقد نموذجاً غيرَ محفوظ أو يفتح
///  الملفَّ مرّاتٍ متكرّرة**. وفّر الإدخالَ اليدويَّ بديلاً عند تعذُّر المسح».
///
///  فكلُّ سطرٍ هنا يخدم واحداً من هذه الشروط الأربعة صريحاً.
///
///  ## ① لا تلويثَ لحقلِ كتابةٍ ولا فقدانَ نموذج
///
///  الشاشةُ **مسارٌ مدفوعٌ يعيد قيمةً** (`Navigator.push` → `pop(code)`)، ولا
///  تكتب في أيِّ حقلٍ ولا تلمس قاعدةَ البيانات إطلاقاً. والشاشةُ التي تحتها
///  تبقى **حيّةً في المكدَّس** بحالتها كما هي — فنموذجٌ نصفُ ممتلئٍ يعود كما
///  كان حين تُغلق الكاميرا.
///
///  🔴 وهذا سببُ رفضِ البديل الذي بدا أسهل: مستمعٌ عامٌّ للكاميرا يكتب في
///  الحقلِ الذي عليه التركيزُ. كان سيكتب محارفَ الرمز في **حقلِ مبلغٍ مفتوحٍ**
///  إن صادف، وهو مسٌّ بالمال من بابٍ خلفيّ.
///
///  ## ② لا يُفتح الملفُّ مرّاتٍ متكرّرة
///
///  ثلاثةُ أقفالٍ لا قفلٌ واحد، لأنّ لكلٍّ منها مسارَ فشلٍ مختلفاً:
///   • [_busy] — يمنع لقطةً ثانيةً في أثناء فكِّ الأولى (الفكُّ يأخذ وقتاً،
///     والمستخدمُ يضغط ثانيةً حين لا يرى استجابة).
///   • [_done] — يمنع **أيَّ** إعادةِ إرجاعٍ بعد النجاح الأوّل، فلو وصل حدثٌ
///     متأخّرٌ بعد `pop` لا يُدفع مسارٌ ثانٍ.
///   • `mounted` — يمنع العملَ على شاشةٍ أُغلقت.
///
///  ## ③ الإدخالُ اليدويُّ بديلٌ **حاضرٌ دائماً**
///
///  زرُّ «أكتب الرقم بيدي» ظاهرٌ في كلِّ حالة — **ومنها حالةُ فشلِ الكاميرا
///  نفسِها**. فلو رُفض الإذنُ أو لم يوجد عتادٌ فالشاشةُ لا تصير طريقاً
///  مسدوداً: تُغلق ويعود المستخدمُ إلى حقل البحث.
///
///  ## ④ القراءة التلقائية اختياريةٌ ومحدودة المعدّل
///
///  افتراضياً تبقى اللقطة اليدوية كما هي. عند تفعيل الإعداد، تُلتقط صورةٌ
///  منخفضة الدقّة كل فترة قصيرة (لا بثّ عشرات الإطارات في الثانية) وتُفكّ
///  على معالج الواجهة؛ لا يكتب الرمز في أي حقل ولا يحفظه. أول رقم ملف صحيح
///  يرفع [_done] ويلغي المؤقت قبل إرجاع النتيجة، فلا تتكرر الفتحة.
///
///  وتبقى اللقطة اليدوية متاحة في وضع القراءة التلقائية كبديل فوري. إذا تعذر
///  الحصول على الإطار أو إذن الكاميرا يبقى الإدخال اليدوي متاحاً.
///
///  ⚠️ **حدّ التحقق**: لا تتوفر كاميرا عتاد في بيئة التطوير؛ تُختبر الدورة
///  باستخدام إطار QR اصطناعي ومنطق الأقفال. تجربة التركيز/الطاقة على هاتف
///  حقيقي مطلوبة قبل اعتماد الإعداد عند المالك.
library;

import '../../core/theme/phone_glass_theme.dart';
import 'dart:async';
import 'dart:io' show File;
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

import 'file_code_qr_decode.dart';

/// ما تعيده الشاشةُ عند الإغلاق.
///
/// 🔴 ليست `String?`: «أُغلقت بلا مسح» و«اطلب منّي الإدخالَ اليدويّ» نتيجتان
/// مختلفتا العلاج عند المستدعي — الثانيةُ تُركّز حقلَ البحث، والأولى لا تفعل
/// شيئاً. ودمجُهما في `null` يجعل الزرَّ الذي وعد بالكتابة اليدوية **لا يفعل
/// شيئاً** — أي طريقاً مسدوداً بمخرجٍ زائف.
enum FileCodeCameraExit {
  /// أُغلقت الشاشةُ بلا نتيجة.
  cancelled,

  /// طلب المستخدمُ كتابةَ الرقم بيده.
  manualEntry,
}

/// نتيجةُ شاشة الكاميرا.
class FileCodeCameraResult {
  const FileCodeCameraResult.scanned(this.code)
      : exit = null,
        assert(code != '');
  const FileCodeCameraResult.exit(this.exit) : code = null;

  /// رقمُ الملفِّ المقروءُ (مطبَّعٌ) — غيرُ فارغٍ عند النجاح وحدَه.
  final String? code;

  /// سببُ الخروج بلا مسح.
  final FileCodeCameraExit? exit;

  bool get isScanned => code != null;
}

/// يفتح الكاميرا لقراءة بطاقة المريض ويعيد النتيجة.
Future<FileCodeCameraResult?> openFileCodeCamera(
  BuildContext context, {
  bool autoRead = false,
}) =>
    Navigator.of(context).push<FileCodeCameraResult>(
      MaterialPageRoute(
          builder: (_) => FileCodeCameraScreen(autoRead: autoRead)),
    );

class FileCodeCameraScreen extends StatefulWidget {
  const FileCodeCameraScreen({
    super.key,
    this.debugFrame,
    this.debugFrameStream,
    this.debugDelay,
    this.autoRead = false,
  });

  /// منفذُ اختبارٍ على نمط `XrayCameraScreen.debugPreview` (م173/د): بايتاتُ
  /// صورةٍ تُستعمل بدل عتادِ الكاميرا، فتُختبر أقفالُ الشاشة ومساراتُ
  /// رسائلها بلا جهاز.
  final Uint8List? debugFrame;

  /// إطاراتٌ اختباريةٌ متتابعة لمحاكاة «لم يُقرأ» ثم قراءةٍ ناجحة بلا عتاد.
  final Stream<Uint8List>? debugFrameStream;

  /// م385 — تأخيرٌ اصطناعيٌّ قبل الفكِّ، **للاختبار وحدَه**.
  ///
  /// 🔴 ولماذا لزم منفذٌ ثانٍ: قفلُ «لا تُقبل ضغطةٌ ثانيةٌ في أثناء القراءة»
  /// حارسٌ حقيقيٌّ — لكنّ الشاهدَ السالبَ عليه **لم يسقط**، لأنّ الفكَّ في
  /// وضع الاختبار أسرعُ من أن تقع المسابقةُ أصلاً: تُغلق الشاشةُ قبل أن
  /// تصل الضغطةُ الثانية. أي أنّ الحارسَ كان **غيرَ قابلٍ للقياس**، و«حارسٌ
  /// لا يُقاس» لا يختلف عن «حارسٍ غيرِ موجود» عند أوّل إصلاحٍ يمسّه.
  ///
  /// ⇒ هذا التأخيرُ يُبطئ الفكَّ في الاختبار وحدَه فتقع المسابقةُ فعلاً
  /// ويُثبَت القفلُ. وفي الإنتاج `null` ⇒ صفرُ أثر.
  final Duration? debugDelay;

  /// يقرأ الرمز آلياً بعد ثباته إذا كان خيار الكاميرا مفعّلاً.
  final bool autoRead;

  @override
  State<FileCodeCameraScreen> createState() => _FileCodeCameraScreenState();
}

class _FileCodeCameraScreenState extends State<FileCodeCameraScreen> {
  CameraController? _controller;
  String? _error;
  Timer? _streamWatchdog;
  bool _startingStream = false;
  bool _restartingStream = false;
  DateTime _lastFrameSeen = DateTime.now();
  DateTime _lastStreamDecode = DateTime.fromMillisecondsSinceEpoch(0);

  /// لقطةٌ جاريةٌ الآن (فكُّ الترميز يأخذ وقتاً).
  bool _busy = false;

  /// 🔴 نجحت مسحةٌ وأُرجعت النتيجةُ — فلا إرجاعَ ثانياً أبداً.
  bool _done = false;

  /// رسالةُ آخرِ محاولةٍ فاشلة — تُعرض للمستخدم بمخرجها.
  String? _hint;

  bool _torch = false;

  @override
  void initState() {
    super.initState();
    if (widget.debugFrameStream != null && widget.autoRead) {
      unawaited(_readDebugFrames(widget.debugFrameStream!));
    } else if (widget.debugFrame == null) {
      _init();
    } else if (widget.autoRead) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_busy && !_done) unawaited(_shoot());
      });
    }
  }

  Future<void> _init() async {
    try {
      final cams = await availableCameras();
      if (cams.isEmpty) {
        if (mounted) {
          setState(() => _error = 'لا توجد كاميرا على هذا الجهاز');
        }
        return;
      }
      final backIdx =
          cams.indexWhere((c) => c.lensDirection == CameraLensDirection.back);
      final ctl = CameraController(
        cams[backIdx < 0 ? 0 : backIdx],
        // الوضع اليدوي يستعمل high؛ القراءة المتكررة تخفّض إلى medium
        // لتقليل حجم كل لقطة ووقت فكّها على الواجهة والبطارية.
        widget.autoRead ? ResolutionPreset.medium : ResolutionPreset.high,
        enableAudio: false,
      );
      await ctl.initialize();
      if (!mounted) {
        await ctl.dispose();
        return;
      }
      setState(() {
        _controller = ctl;
        _error = null;
      });
      if (widget.autoRead) await _startAutoRead(ctl);
    } on CameraException catch (e) {
      // 🔴 رسالةٌ **بمخرجٍ** لا رمزُ خطأٍ عارياً — وبنصِّ الشاشة المُجرَّبة
      //  نفسِه (`xray_camera_screen`) فلا رسالتان لعطبٍ واحد.
      if (mounted) {
        setState(() => _error = e.code == 'CameraAccessDenied'
            ? 'رُفض إذن الكاميرا — امنح التطبيق الوصول للكاميرا من إعدادات '
                'النظام، أو اكتب الرقم بيدك'
            : 'تعذر فتح الكاميرا (${e.code}) — اكتب الرقم بيدك');
      }
    } catch (_) {
      if (mounted) {
        setState(() =>
            _error = 'تعذر فتح الكاميرا على هذا الجهاز — اكتب الرقم بيدك');
      }
    }
  }

  @override
  void dispose() {
    _streamWatchdog?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _startAutoRead(CameraController controller) async {
    if (!mounted || _done || _startingStream ||
        controller.value.isStreamingImages) {
      _armStreamWatchdog();
      return;
    }
    _startingStream = true;
    try {
      await controller.startImageStream(_onCameraFrame);
      _lastFrameSeen = DateTime.now();
      _armStreamWatchdog();
    } catch (_) {
      if (mounted) {
        setState(() => _hint =
            'تعذّر بدء القراءة التلقائية — سأحاول مجدداً؛ يمكنك أيضاً استخدام الالتقاط اليدوي');
        _armStreamWatchdog();
      }
    } finally {
      _startingStream = false;
    }
  }

  Future<void> _resumeAutoRead() async {
    final ctl = _controller;
    if (!mounted || !widget.autoRead || _done || ctl == null) return;
    await _startAutoRead(ctl);
  }

  void _armStreamWatchdog() {
    if (!widget.autoRead || _done || !mounted) return;
    _streamWatchdog ??= Timer.periodic(const Duration(seconds: 2), (_) {
      if (!mounted || _done || _busy || _restartingStream || _startingStream) {
        return;
      }
      if (DateTime.now().difference(_lastFrameSeen) < const Duration(seconds: 4)) {
        return;
      }
      unawaited(_restartAutoRead());
    });
  }

  Future<void> _restartAutoRead() async {
    final ctl = _controller;
    if (!mounted || _done || _busy || _restartingStream || _startingStream ||
        ctl == null) {
      return;
    }
    _restartingStream = true;
    try {
      if (ctl.value.isStreamingImages) await ctl.stopImageStream();
      await Future<void>.delayed(const Duration(milliseconds: 180));
      if (mounted && !_done) await _startAutoRead(ctl);
    } catch (_) {
      if (mounted) {
        setState(() => _hint =
            'أعيد تشغيل الكاميرا للمحاولة مجدداً — يمكنك أيضاً الضغط على الالتقاط اليدوي');
      }
    } finally {
      _restartingStream = false;
    }
  }

  Future<void> _readDebugFrames(Stream<Uint8List> frames) async {
    await for (final bytes in frames) {
      if (!mounted || _done) return;
      if (_busy) continue;
      _busy = true;
      _handleAutoResult(decodeFileCodeFromImageBytes(bytes));
    }
  }

  void _onCameraFrame(CameraImage image) {
    if (!mounted || _done) return;
    _lastFrameSeen = DateTime.now();
    if (_busy || _error != null) return;
    final now = DateTime.now();
    if (now.difference(_lastStreamDecode).inMilliseconds < 650) return;
    _lastStreamDecode = now;

    final plane = image.planes.isEmpty ? null : image.planes.first;
    if (plane == null) return;
    _busy = true; // يمنع تراكب فكّ إطارين على معالج الواجهة.
    QrDecodeResult result;
    try {
      result = decodeFileCodeFromLuminancePlane(
        plane.bytes,
        width: image.width,
        height: image.height,
        bytesPerRow: plane.bytesPerRow,
        bytesPerPixel: plane.bytesPerPixel,
        bgra8888: image.format.group == ImageFormatGroup.bgra8888,
      );
    } catch (_) {
      _busy = false;
      return;
    }
    if (!mounted || _done) return;
    _handleAutoResult(result);
  }

  void _handleAutoResult(QrDecodeResult result) {
    if (!mounted || _done) return;
    if (result.outcome == QrDecodeOutcome.ok) {
      _done = true;
      _streamWatchdog?.cancel();
      final ctl = _controller;
      if (ctl?.value.isStreamingImages == true) {
        unawaited(ctl!.stopImageStream().catchError((_) {}));
      }
      Navigator.of(context).pop(FileCodeCameraResult.scanned(result.code!));
      return;
    }

    if (result.outcome == QrDecodeOutcome.noCode ||
        result.outcome == QrDecodeOutcome.badImage) {
      // صورةٌ غير صالحة/بلا QR في إطارٍ واحد ليست نهاية المسح؛ استمرّ بهدوء.
      _busy = false;
      if (_hint != null) setState(() => _hint = null);
      return;
    }
    setState(() {
      _busy = false;
      _hint = qrDecodeMessage(result);
    });
  }

  Future<void> _toggleTorch() async {
    final ctl = _controller;
    if (ctl == null) return;
    try {
      await ctl.setFlashMode(_torch ? FlashMode.off : FlashMode.torch);
      if (mounted) setState(() => _torch = !_torch);
    } catch (_) {
      // لا مصباحَ على هذه الكاميرا — لا رسالةَ خطأٍ لميزةٍ ثانوية.
    }
  }

  /// يلتقط ويفكّ. 🔴 كلُّ الأقفالِ الثلاثةِ تُفحص قبل أيِّ عمل.
  Future<void> _shoot() async {
    if (_busy || _done || !mounted) return;
    setState(() {
      _busy = true;
      _hint = null;
    });

    Uint8List? bytes;
    try {
      if (widget.debugFrame != null) {
        bytes = widget.debugFrame;
      } else {
        final ctl = _controller;
        if (ctl == null) return;
        if (ctl.value.isStreamingImages) await ctl.stopImageStream();
        final shot = await ctl.takePicture();
        try {
          bytes = await shot.readAsBytes();
        } finally {
          try {
            await File(shot.path).delete();
          } catch (_) {
            // قد تنظف المنصة إطار الالتقاط المؤقت بنفسها.
          }
        }
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _hint = 'تعذّر التصوير — أعد المحاولة، أو اكتب الرقم بيدك';
        });
        if (widget.autoRead) await _resumeAutoRead();
      }
      return;
    }

    // منفذُ اختبارٍ (انظر [FileCodeCameraScreen.debugDelay]) — `null` في
    // الإنتاج فلا انتظارَ ولا أثر.
    final d = widget.debugDelay;
    if (d != null) await Future<void>.delayed(d);

    final res = decodeFileCodeFromImageBytes(bytes!);
    if (!mounted) return;

    if (res.outcome == QrDecodeOutcome.ok) {
      // 🔴 يُرفع القفلُ **قبل** الإرجاع لا بعده: بينهما إطارٌ يمكن أن تقع
      //  فيه ضغطةٌ ثانية، فلو تُرك مرفوعاً لدُفع مسارٌ ثانٍ للملفّ نفسِه.
      _done = true;
      Navigator.of(context).pop(FileCodeCameraResult.scanned(res.code!));
      return;
    }

    setState(() {
      _busy = false;
      _hint = widget.autoRead &&
              (res.outcome == QrDecodeOutcome.noCode ||
                  res.outcome == QrDecodeOutcome.badImage)
          ? null
          : qrDecodeMessage(res);
    });
    if (widget.autoRead) await _resumeAutoRead();
  }

  void _manual() {
    if (_done) return;
    _done = true;
    final ctl = _controller;
    if (ctl?.value.isStreamingImages == true) {
      unawaited(ctl!.stopImageStream().catchError((_) {}));
    }
    Navigator.of(context)
        .pop(const FileCodeCameraResult.exit(FileCodeCameraExit.manualEntry));
  }

  @override
  Widget build(BuildContext context) {
    final ctl = _controller;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('امسح بطاقة المريض',
            style: TextStyle(fontSize: 14)),
        actions: [
          if (ctl != null)
            IconButton(
              key: const Key('qr-torch'),
              tooltip: 'المصباح',
              icon: Icon(_torch
                  ? Icons.flashlight_on_rounded
                  : Icons.flashlight_off_rounded),
              onPressed: _toggleTorch,
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      _error!,
                      key: const Key('qr-error'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 13, color: Colors.white, height: 1.7),
                    ),
                  )
                else if (ctl != null)
                  CameraPreview(ctl)
                else if (widget.debugFrame != null)
                  const ColoredBox(color: Colors.black26)
                else
                  const CircularProgressIndicator(),
                // إطارُ التوجيه — يطابق منطقةَ **قصِّ القلب** في الفاكّ
                // (٧٠٪ من الضلع الأقصر) فما يراه المستخدمُ هو ما يُقرأ فعلاً.
                if (_error == null)
                  IgnorePointer(
                    child: FractionallySizedBox(
                      widthFactor: 0.7,
                      child: AspectRatio(
                        aspectRatio: 1,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            border: Border.all(
                                color: Colors.white70, width: 2),
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Container(
            width: double.infinity,
            color: GlassColors.active(context) ? GlassColors.of(context).surface : Colors.black,
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
            child: Column(
              children: [
                Text(
                  _hint ?? (widget.autoRead
                      ? 'القراءة التلقائية مستمرة؛ حرّك الرمز ببطء داخل الإطار. سيفتح الملف عند قراءته، ويمكنك الالتقاط يدوياً أو كتابة الرقم.'
                      : 'اجعل الرمز داخل الإطار ثم اضغط التقاط. ويمكنك كتابة الرقم بيدك في أي وقت.'),
                  key: const Key('qr-hint'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.6,
                    color: _hint == null ? Colors.white70 : GlassColors.of(context).red,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextButton(
                        // 🔴 حاضرٌ **دائماً** — ومنها حالةُ فشل الكاميرا.
                        key: const Key('qr-manual'),
                        onPressed: _manual,
                        child: const Text('أكتب الرقم بيدي',
                            style: TextStyle(fontSize: 12.5)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton.icon(
                        key: const Key('qr-shoot'),
                        // يُعطَّل عند الانتظار أو فشلِ الكاميرا — فلا زرٌّ
                        // يُضغط ولا يحدث شيء.
                        onPressed: (_busy || _error != null) ? null : _shoot,
                        icon: _busy
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white),
                              )
                            : Icon(
                                widget.autoRead
                                    ? Icons.photo_camera_outlined
                                    : Icons.qr_code_scanner_rounded,
                                size: 18,
                              ),
                        label: Text(
                            _busy
                                ? 'أقرأ…'
                                : widget.autoRead
                                    ? 'التقاط يدوي'
                                    : 'التقاط',
                            style: const TextStyle(fontSize: 12.5)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
