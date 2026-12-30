/// قسم صور الأشعة في ملف المريض — توأم قسم الأشعة في PatientProfile.vue:
/// غلاف بلون العلامة الشفاف، ترويسة «⊕ صور الأشعة (N)» مع مبدّل نمط توأم
/// (زران أيقونيان والفعّال أخضر بأيقونة بيضاء)، شبكة مصغرات 52×52 بثلاث
/// حالات (سبينر استرجاع من R2 / فشل أحمر بصورة مكسورة / الصورة)، تحديد
/// متعدد بالضغط المطوّل 500ms (شريط أحمر «N محددة» + حذف/إلغاء + مربعات ✓)،
/// عرض تفصيلي بصفوف خضراء شفافة (اسم + تاريخ عربي + شارة «مرفوعة»/«بانتظار
/// الرفع» + أزرار مربعة للتسمية والحذف + تسمية سطرية يحفظها Enter).
/// وشارةُ «جاري التحميل...» أثناء الرفع. م207 — وزرُّ الرفع المتقطع
/// الذي كان هنا حُذف: كان مدخلاً ثانياً لنفس `_upload` التي يناديها
/// الزرُّ العائم في البطاقة، فصار المدخلُ واحداً صريحاً.
/// الأونلاين: مصغرة غائبة تُسترجَع من R2 في الخلفية (والفشل يعلَّم أحمر
/// وتُمنح فرصة جديدة عند عودة الاتصال)، والرفع المتصل يصرَّف فوراً برسالة
/// «تم رفع صور الأشعة بنجاح» مقابل «تم حفظ الصور — سيتم رفعها تلقائياً عند
/// الاتصال» (دلالات anyQueued حرفياً). عزل العيادة (المرحلة H): الوسم دائم
/// والترشيح خلف علم CLINIC_XRAY_ISOLATION (القديمة غير الموسومة تظهر دائماً).
library;

import 'dart:async' show Timer;
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/utils/exclusive_action.dart';
import '../xrays/prepare_recycle.dart';
import '../../core/utils/js_compat.dart' show jsOr;
import '../../data/cloud/r2_client.dart' show R2Client;
import '../desktop/desktop_gate.dart' show isDesktopUi;
import '../../core/theme/phone_glass_theme.dart';
import '../../core/theme/app_theme.dart';
import '../../data/sync/db_sync.dart'
    show getMetaJson, getMetaValue, setMetaJson;
import '../patients/audit_trail.dart' show AuditAction, recordAudit;
import 'storage_meter.dart' show StorageMeter, humanBytesAr;
import 'xray_gallery_keys.dart' show galleryXrayKeys;
import 'xray_ingest.dart' show ingestXrayBatch;
import 'xray_store.dart';
import 'xray_viewer.dart';
import '../staff/staff_gate.dart' show gateStaff;
import '../../data/license/license_state.dart' show xrayUploadAllowedProvider;
import 'xray_delete.dart' show applyXrayDeletes;
import '../../core/widgets/app_toast.dart' show captureAppToast, showAppToast;
import '../../widgets/app_skeleton.dart'
    show AppSkeleton, AppSkeletonGate, AppSkeletonVariant;

typedef XrayPick = Future<List<(String, Uint8List)>> Function();

/// م207 — لواحقُ الصور المقبولة: مرشِّحُنا نحن لا مرشِّحُ النظام (انظر
/// [defaultXrayPick]).
const List<String> kXrayExtensions = ['jpg', 'jpeg', 'png', 'webp', 'bmp'];

/// هل الاسمُ صورةٌ مقبولة؟ يُقاس على اللاحقة بلا حساسيةٍ لحالة الأحرف.
bool isAcceptedXrayName(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) return false;
  return kXrayExtensions.contains(name.substring(dot + 1).toLowerCase());
}

/// منتقي «الملفات» الافتراضي — file_selector (منتقي مستندات النظام؛ لا
/// يحتاج إذناً)؛ الاختبارات تستبدله.
///
/// م207 — بلاغ المالك: «من الملفات» لا يفتح مديرَ الملفات. والسببُ مقيسٌ في
/// `file_selector_android`: كلُّ لاحقةٍ تُترجَم نوعاً MIME وتُحقن في
/// `EXTRA_MIME_TYPES`، فيهبط منتقي SAF على جِذر **الصور** بدل مستعرض
/// الملفات — منتقي صورٍ ثانٍ لا مديرَ ملفات، وهو عينُ ما اشتكى منه.
///
/// فعلى أندرويد نُسقط قيدَ النوع (فيبقى `*/*` وحده ⇒ المستعرضُ الحقيقي
/// بمجلداته)، **ونرشِّح نحن** اللواحقَ بعد الاختيار — فلا يتسرّب غيرُ
/// الصور. وعلى الكمبيوتر يبقى القيدُ كما هو: حوارُ ويندوز يعرض المجلدات
/// أصلاً، والقيدُ هناك راحةٌ لا حجاب.
Future<List<(String, Uint8List)>> defaultXrayPick() async {
  const group = XTypeGroup(label: 'صور', extensions: kXrayExtensions);
  final onAndroid = defaultTargetPlatform == TargetPlatform.android;
  final files = await openFiles(
    acceptedTypeGroups: onAndroid ? const <XTypeGroup>[] : const [group],
  );
  final out = <(String, Uint8List)>[];
  for (final f in files) {
    if (onAndroid && !isAcceptedXrayName(f.name)) continue;
    out.add((f.name, await f.readAsBytes()));
  }
  return out;
}

final xrayFilePickProvider = Provider<XrayPick>((ref) => defaultXrayPick);

/// م39 — منتقي «المعرض»: منتقي صور النظام باختيار متعدد (image_picker).
/// أندرويد 13+ عبر إذن قراءة الصور والأقدم عبر قراءة التخزين (المانيفست)
/// — النظام يتولى نافذة الإذن؛ الرفض يعيد قائمة فارغة بهدوء.
Future<List<(String, Uint8List)>> defaultXrayGalleryPick() async {
  try {
    final files = await ImagePicker().pickMultiImage();
    return [for (final f in files) (f.name, await f.readAsBytes())];
  } catch (_) {
    return const []; // إذن مرفوض/منصة بلا معرض — بلا انهيار.
  }
}

final xrayGalleryPickProvider = Provider<XrayPick>(
  (ref) => defaultXrayGalleryPick,
);

/// م172 — متحكم خارجي لقسم الأشعة: يتيح للزر العائم السياقي في بطاقة
/// المريض تشغيل الرفع، أو إدخال لقطات الكاميرا الداخلية في نفس مسار
/// الرفع حرفياً (ضغط/وسم/حصة/طابور).
class XraySectionController {
  _XraySectionState? _state;
  bool get attached => _state != null;
  Future<void> upload() async => _state?._upload();
  Future<void> addCaptured(List<(String, Uint8List)> shots) async =>
      _state?._ingestBytes(shots);
}

/// م198 — حالةُ نقطة الرفع، مشتركةً بين وضعي العرض.
enum _XrayDot { none, pending, justUploaded }

class XraySection extends ConsumerStatefulWidget {
  const XraySection({
    super.key,
    required this.patientName,
    this.patientId = '',
    this.clinic = '',
    this.phone = '',
    this.controller, // م172 — ربط الزر العائم السياقي بالقسم.
  });

  /// م172 — متحكم اختياري للزر العائم في البطاقة.
  final XraySectionController? controller;

  final String patientName;
  final String patientId;

  /// عيادة الفتح — لوسم الصور الجديدة (دائم) وترشيح العزل (خلف العلم).
  final String clinic;

  /// م-عزل الهوية — هاتف الهوية المفتوحة: يعزل معرض السميّ (سطل «اسم|هاتف»)
  /// ويُختم على صف xrays الجديد (patient_id هوياتي). فارغٌ ⇒ السلوك القائم
  /// (سطل الاسم وحده) — لا فقد لأي صورة قديمة.
  final String phone;

  @override
  ConsumerState<XraySection> createState() => _XraySectionState();
}

class _XraySectionState extends ConsumerState<XraySection> {
  bool uploading = false;

  /// م191/أ — منفّذ الحذف كلقطةٍ مبنيّةٍ في [initState].
  ///
  /// لماذا لقطة لا `ref.read` عند الحاجة: الحذف المعلَّق يجب أن **يُنفَّذ**
  /// في [dispose]، و Riverpod يرفض `ref` هناك صراحةً («Using ref when a
  /// widget is about to or has been unmounted is unsafe») — وتوصيتُه
  /// نفسها: احفظ حالة المزوّدات في حقلٍ من الحالة. المزوّدات هنا كلها
  /// `Provider` لكائناتٍ ثابتة (مستودعات/خزنة/قاعدة/مقياس)، فحفظُها آمن.
  late final void Function(List<String> keys) _applyDelete;

  @override
  void initState() {
    super.initState();
    widget.controller?._state = this; // م172
    _applyDelete = _buildDeleteApplier();
    // م176 — المفاتيح التي شوهدت نقطتها الحمراء (مخزن محلي لا يتزامن).
    _seenUploads = {
      for (final e in getMetaJson<List>(
        ref.read(localDbProvider),
        'xray.up_seen',
        const [],
      ))
        '$e',
    };
  }

  /// م176 — نقطة «نجاح الرفع» الحمراء: تظهر مرةً واحدة للمستخدم —
  /// المشاهد سابقاً محفوظ محلياً، والمعروض بهذه الجلسة يبقى ظاهراً فيها.
  late Set<String> _seenUploads;
  final Set<String> _sessionDots = {};

  String? editingKey;
  final renameCtl = TextEditingController();

  // التحديد المتعدد.
  //
  // م198 — **بالمفاتيح لا بأرقام المواضع.** كانت مجموعةَ فهارس مرئية، وأي
  // إعادةِ بناءٍ بين الاختيار والنقر تُزيح المواضع: استرجاعُ مصغّرةٍ من R2
  // يرفع `xrayVersionProvider`، ودورةُ مزامنةٍ تُدخل صورةً أو تُخرجها، فيصير
  // الموضعُ 3 صورةً أخرى — فيُحذف ما لم يُختَر. الحدودُ كانت مفحوصةً فلا
  // انهيار، لكن **الصورة الخطأ تُحذف بصمت**، وهو أسوأ من الانهيار.
  bool msMode = false;
  final selected = <String>{};

  // م142 — مؤقتات الحذف المؤجَّل (نافذة التراجع 3ث الافتراضية).
  // م191/أ — صارت خريطةً: لكل مؤقتٍ مفاتيحُه، كي يُنفَّذ المعلَّق عند
  // التخلّص بدل أن يُلغى (انظر [dispose]).
  final _pendingDeletes = <Timer, List<String>>{};

  @override
  void dispose() {
    if (widget.controller?._state == this) {
      widget.controller?._state = null; // م172 — فك ربط المتحكم.
    }
    // ═══ م191/أ — الحذف المعلَّق يُنفَّذ لا يُلغى ═══
    // كان التخلّص يلغي المؤقتات (والمؤقت نفسه يعود مبكراً بـ`!mounted`)،
    // فمن حذف صورةً ثم غادر الشاشة خلال ثلاث ثوانٍ **لم يُحذف شيء**: لا
    // بايت يُحرَّر ولا كائن R2 يُمسح ولا رسالة خطأ — والمستخدم موقنٌ أنه
    // حرّر مساحة، فيصطدم بالحد ثانيةً. الخروجُ ليس تراجعاً؛ التراجع زرُّه.
    final orphaned = <String>[
      for (final e in _pendingDeletes.entries) ...e.value,
    ];
    for (final t in _pendingDeletes.keys) {
      t.cancel();
    }
    _pendingDeletes.clear();
    if (orphaned.isNotEmpty) _applyDelete(orphaned);
    renameCtl.dispose();
    super.dispose();
  }

  /// م142 — مدة نافذة «التراجع» بالثواني قبل الحذف الفعلي. تُقرأ من مفتاح
  /// البيانات الوصفية المحلية `xray.delete_undo_secs` (int؛ الافتراضي 3
  /// حين تغيب/تفسد؛ 0 = مُعطَّلة ⇒ حذفٌ فوري بلا شريط تراجع). القيم السالبة
  /// تُثبَّت إلى الافتراضي.
  int _undoSecs() {
    final raw = getMetaValue(
      ref.read(localDbProvider),
      'xray.delete_undo_secs',
    );
    if (raw == null) return 3;
    final v = int.tryParse('$raw');
    if (v == null || v < 0) return 3;
    return v;
  }

  void _writeConfig(Map<String, Object?> next) {
    ref.read(reposProvider).settings.set('app.config', next);
    // النبضة بعد الإطار — إشعار وسط بناء طبقة الحوار يستأنف اشتراكات
    // موقوفة فيرمي تأكيد Riverpod (النمط المعتمد في المشروع).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(configRevProvider.notifier).state++;
    });
    setState(() {});
  }

  void _snack(String msg) =>
      showAppToast(context, msg);

  // ── القائمة المرئية: مفاتيح الإعدادات − المحذوف، + ترشيح العزل ──
  // م-عزل الهوية — القراءة المتدرجة بهاتف الهوية (سطل «اسم|هاتف») + الاسم
  // القديم: صورُ السميّ الجديدة (تحت هاتفه) لا تظهر هنا، والقديمة تبقى.
  // م355/ب — المصدرُ جدولُ `xrays` خلف مفتاح `xrayRowsSource` (الافتراضُ
  // مُشغَّل)، ومطفأً يعود مسارُ الإعدادات حرفياً — انظر galleryXrayKeys.
  List<String> _visibleKeys(Map<String, Object?> cfg) => galleryXrayKeys(
    xrays: ref.read(reposProvider).xrays,
    db: ref.read(localDbProvider),
    cfg: cfg,
    patient: widget.patientName,
    patientId: widget.patientId,
    phone: widget.phone,
    clinic: widget.clinic,
  );

  /// م39 — مصدر الصور: ورقة سفلية بخيارين (توأم خيارات النظام التي
  /// يعرضها input type=file في الأصل): «من المعرض» أو «من الملفات».
  Future<XrayPick?> _pickSource() {
    // م207 — الكمبيوتر: **لا حوارَ مصدرٍ أصلاً**. الخيارُ الآخر «من
    // المعرض» هو منتقي صور الهاتف (image_picker) ولا وجودَ له على ويندوز،
    // فكان الحوارُ يسأل سؤالاً بجوابٍ واحد: نقرةٌ زائدة قبل كل رفع. والزرُّ
    // يفتح مستعرضَ الملفات مباشرةً كما طلب المالك. ومسارُ الهاتف أدناه
    // كما هو حرفياً — الخياران باقيان حيث لهما معنى.
    if (isDesktopUi(context)) {
      return Future.value(ref.read(xrayFilePickProvider));
    }
    return showModalBottomSheet<XrayPick>(
      context: context,
      showDragHandle: true,
      builder: _pickBody,
    );
  }

  Widget _pickBody(BuildContext sheetCtx) => SafeArea(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          key: const Key('xr-src-gallery'),
          leading: Icon(
            Icons.photo_library_rounded,
            color: (GlassColors.active(context) ? GlassColors.of(context).brandIcon : BrandColors.brand600),
          ),
          title: const Text(
            'من المعرض',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          subtitle: const Text(
            'صور الجهاز — اختيار متعدد',
            style: TextStyle(fontSize: 11.5),
          ),
          onTap: () =>
              Navigator.pop(sheetCtx, ref.read(xrayGalleryPickProvider)),
        ),
        ListTile(
          key: const Key('xr-src-files'),
          leading: Icon(
            Icons.folder_open_rounded,
            color: GlassColors.of(context).gold,
          ),
          title: const Text(
            'من الملفات',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          subtitle: const Text(
            'مستندات وملفات الجهاز',
            style: TextStyle(fontSize: 11.5),
          ),
          onTap: () => Navigator.pop(sheetCtx, ref.read(xrayFilePickProvider)),
        ),
        const SizedBox(height: 6),
      ],
    ),
  );

  // ── الرفع بدلالات anyQueued: متصل ⇒ تصريف فوري ──
  /// م348 — رفعُ الأشعة موقوفٌ للحساب (من الخطة أو من اللوحة)؟ دفاعٌ ثانٍ
  /// خلف إخفاء التبويب والأزرار — والخادمُ (storage_can_upload) ثالث.
  bool _xrayBlocked() {
    if (ref.read(xrayUploadAllowedProvider)) return false;
    if (mounted) {
      showAppToast(context, 'رفع صور الأشعة غير متاح في خطتك الحالية.');
    }
    return true;
  }

  Future<void> _upload() async {
    if (_xrayBlocked()) return;
    final source = await _pickSource();
    if (source == null || !mounted) return;
    // م127 — إضافة صور الأشعة ضمن صلاحية إضافة الزيارات.
    if (!gateStaff(context, 'records.add')) return;
    final picked = await source();
    if (picked.isEmpty) {
      if (mounted) {
        showAppToast(context, 'لم تُختر صور — إن رُفض الإذن فامنح التطبيق الوصول '
              'للصور من إعدادات النظام');
      }
      return;
    }
    await _ingestBytes(picked);
  }

  /// م172 — مسار إدخال البايتات المشترك (المنتقيات والكاميرا الداخلية):
  /// الحصة ثم الضغط والوسم والطابور — حرفياً كما كان داخل _upload.
  /// م276/هـ — 🔴 **العملُ لا يعيش في عمر الشاشة.**
  ///
  /// بلاغُ المالك: «بمجرد الخروج يتوقف رفع الصور… برجع ما بلاقي ولا صورة».
  /// والجذرُ أنّ هذه الدالّةَ كانت تحمل العملَ **وثلاثةَ حرّاسِ `mounted`**
  /// تقتل الدفعةَ عند الخروج — أوّلُها بعد نداءِ شبكةٍ، أي **قبل إدخال
  /// صورةٍ واحدة**، وهو تفسيرُ «ما بلاقي ولا صورة» حرفياً.
  ///
  /// فصار الدورُ هنا **العرضَ وحدَه**: تُلتقط الأدواتُ المملوكةُ للحاوية
  /// قبل أوّل `await`، ويمضي العملُ في `ingestXrayBatch` حتى النهاية،
  /// و`mounted` تسأل بعدها عن **إمكان العرض** لا عن جدوى العمل.
  Future<void> _ingestBytes(List<(String, Uint8List)> picked) async {
    if (picked.isEmpty || !mounted) return;
    if (_xrayBlocked()) return; // م348 — يغطي مسارَ الكاميرا أيضاً
    if (!gateStaff(context, 'records.add')) return;
    setState(() => uploading = true);

    // ── تُلتقط قبل أيِّ `await`: كلُّها مملوكةٌ لحاوية المزوّدات فتعمّر
    //    أطولَ من هذه الشاشة، ولا تُقرأ من `ref` بعد موتها. ──
    final store = ref.read(xrayStoreProvider);
    final repos = ref.read(reposProvider);
    final meter = ref.read(storageMeterProvider);
    final sync = ref.read(syncContextProvider);
    final pipeline = ref.read(xrayPipelineProvider);
    final rev = ref.read(configRevProvider.notifier);
    final cfg = Map<String, Object?>.from(ref.read(appConfigProvider));

    final out = await ingestXrayBatch(
      store: store,
      repos: repos,
      meter: meter,
      sync: sync,
      pipeline: pipeline,
      config: cfg,
      patientName: widget.patientName,
      patientId: widget.patientId,
      picked: picked,
      clinic: widget.clinic,
      phone: widget.phone,
      // نبضةُ الواجهة من مُشعِرِ الحاوية — لا `setState` تسقط بعد الموت.
      onConfigChanged: () => rev.state++,
    );

    // ــ من هنا فصاعداً: عرضٌ فقط. الخروجُ يُسكِت الرسالةَ ولا يُلغي عملاً. ــ
    if (!mounted) return;
    setState(() => uploading = false);
    if (out.quotaBlocked) {
      await _showStorageFullDialog(meter);
      return;
    }
    if (out.skippedFull > 0) {
      await _showStorageFullDialog(meter, skipped: out.skippedFull);
    }
    if (!mounted) return;
    _snack(
      out.failed > 0
          ? 'خطأ في رفع الصورة'
          : out.anyQueued
          ? 'تم حفظ الصور — سيتم رفعها تلقائياً عند الاتصال'
          : 'تم رفع صور الأشعة بنجاح',
    );
  }

  /// م134 — حوار «التخزين ممتلئ»: يشرح الخيارين (حذف صور قديمة أو ترقية
  /// الاشتراك) — والرفع يعود تلقائياً بمجرد تحرّر مساحة (الفحص يُعاد في كل
  /// محاولة). [skipped] > 0 يعني أن بعض صور الدفعة رُفضت لا الدفعة كلها.
  Future<void> _showStorageFullDialog(
    StorageMeter meter, {
    int skipped = 0,
  }) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        key: const Key('storage-full-dialog'),
        title: const Text('التخزين ممتلئ', style: TextStyle(fontSize: 16)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              skipped > 0
                  ? 'رُفعت الصور التي تسع، وتعذّر قبول $skipped منها لامتلاء '
                        'مساحة التخزين.'
                  : 'لا مساحة كافية لرفع صور أشعة جديدة.',
              style: const TextStyle(fontSize: 13.5),
            ),
            const SizedBox(height: 10),
            Text(
              'المستهلك ${humanBytesAr(meter.usedBytes)} من '
              '${humanBytesAr(meter.quotaBytes)}.',
              style: TextStyle(
                fontSize: 12.5,
                color: (GlassColors.active(context) ? GlassColors.of(context).mut : Color(0xFF6B7E77)),
                height: 1.5,
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'يمكنك:',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
            ),
            const SizedBox(height: 4),
            const Text(
              '• حذف صور أشعة قديمة لتحرير مساحة.\n'
              '• أو ترقية الاشتراك لزيادة الحصة.',
              style: TextStyle(fontSize: 12.5, height: 1.6),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('حسناً'),
          ),
        ],
      ),
    );
  }

  // ── حذف مفرد (onXrayDelete) ──
  //
  // م142 — الحذف مؤجَّل خلف نافذة «تراجع»: عند النقر نعرض شريطاً «سيُحذف بعد
  // N ثوانٍ» بزر تراجع، ونؤجّل الحذف الفعلي حتى ينقضي المؤقت. التراجع يُلغي
  // المؤقت فلا يُحذف شيء (لم يُزَل بعد). N=0 يعني حذفاً فورياً بلا شريط.
  void _delete(String key) {
    // م127 — حذف صور الأشعة ضمن صلاحية حذف السجلات.
    if (!gateStaff(context, 'records.delete')) return;
    _scheduleDelete([key], onCommit: () => _snack('تم حذف الصورة'));
  }

  // ── حذف جماعي (deleteSelectedXrays): كتابة إعدادات واحدة ──
  void _deleteSelected(List<String> keys) {
    // م142 — كانت البوابة غائبة عن الحذف الجماعي (موجودة في المفرد): نضيفها.
    if (!gateStaff(context, 'records.delete')) return;
    // م198 — نرشّح بترتيب المعروض لا بترتيب الإدخال، ونُسقط ما اختفى من
    // القائمة (حذفٌ من جهازٍ آخر) — فلا يُحذف إلا ما اختاره المستخدم فعلاً.
    final picked = [
      for (final k in keys)
        if (selected.contains(k)) k,
    ];
    if (picked.isEmpty) return;
    setState(() {
      msMode = false;
      selected.clear();
    });
    _scheduleDelete(
      picked,
      onCommit: () => _snack('تم حذف ${picked.length} صورة'),
    );
  }

  /// م142 — جدولة حذفٍ مؤجَّل خلف نافذة التراجع (أو فوري عند N=0). عند
  /// الانقضاء يُنفَّذ [_commitDelete] لكل المفاتيح دفعةً واحدة ثم [onCommit].
  Future<void> _scheduleDelete(List<String> keys, {required VoidCallback onCommit}) =>
      runExclusive(this,'_scheduleDelete',()=>_scheduleDeleteImpl(keys,onCommit:onCommit));

  Future<void> _scheduleDeleteImpl(List<String> keys, {required VoidCallback onCommit}) async {
    if (keys.isEmpty || _pendingDeletes.values.any((pending)=>keys.any(pending.contains)) ||
        !await prepareRecycleImages(ref,keys) || !mounted) return;
    final secs = _undoSecs();
    if (secs <= 0) {
      // معطَّلة ⇒ حذفٌ فوري بلا شريط تراجع.
      if (_commitDelete(keys)) onCommit();
      return;
    }
    final messenger = captureAppToast(context); // م239
    late final Timer timer;
    timer = Timer(Duration(seconds: secs), () {
      _pendingDeletes.remove(timer);
      if (!mounted) return;
      // نزيل شريط «سيُحذف بعد N ثوانٍ» قبل رسالة التأكيد كي تظهر الأخيرة فوراً
      // بدل أن تصطف خلف شريطٍ لا يزال يتلاشى.
      messenger.hide();
      if (_commitDelete(keys)) onCommit();
    });
    _pendingDeletes[timer] = List<String>.of(keys);
    messenger.show(
      'سيُحذف بعد $secs ثوانٍ',
      duration: Duration(seconds: secs),
      actionLabel: 'تراجع',
      onAction: () {
        // التراجع: إلغاء المؤقت فقط — لم يُحذف شيء بعد.
        if (_pendingDeletes.remove(timer) != null) timer.cancel();
      },
    );
  }

  /// م142 — الحذف الفعلي (بعد انقضاء نافذة التراجع أو فوراً عند N=0): إزالة
  /// مفاتيح المعرض من config بكتابةٍ واحدة + حذف محلي + تحرير الحصة + حارس
  /// المحذوف + طابور حذف R2، ثم تصريفٌ فوري لطابور R2 عند الاتصال كي يُحذف
  /// الكائن الآن لا في مزامنة الثلاثين ثانية القادمة، مع تبليغ الخادم.
  bool _commitDelete(List<String> keys) {
    if (keys.isEmpty || !ref.read(xrayUploadAllowedProvider)) return false;
    _applyDelete(keys);
    // النبضة بعد الإطار — إشعار وسط بناء طبقة الحوار يستأنف اشتراكات
    // موقوفة فيرمي تأكيد Riverpod (النمط المعتمد في المشروع).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(configRevProvider.notifier).state++;
    });
    setState(() {});
    return true;
  }

  /// م191/أ — يبني منفّذ الحذف: يلتقط المزوّدات مرةً واحدة ثم يعمل
  /// **بلا أي مساسٍ بالحالة المرئية** (لا `setState` ولا `context` ولا
  /// `ref`)، فيصلح للنداء من [dispose]. والتحديث المرئي في [_commitDelete].
  void Function(List<String>) _buildDeleteApplier() {
    final repos = ref.read(reposProvider);
    final store = ref.read(xrayStoreProvider);
    final db = ref.read(localDbProvider);
    final meter = ref.read(storageMeterProvider); // م134
    final syncCtx = ref.read(syncContextProvider);
    final queue = ref.read(xrayUploadQueueProvider);
    return (keys) {
      if (keys.isEmpty) return;
      // م352 — الدلالةُ الكاملةُ للحذف في دالةٍ مشتركة (`xray_delete.dart`)
      // يستعملها مستكشفُ الأشعة أيضاً — فلا يفترق حذفُ الموضعَين أبداً.
      applyXrayDeletes(
        repos: repos,
        store: store,
        db: db,
        meter: meter,
        syncCtx: syncCtx,
        queue: queue,
        targets: [
          for (final k in keys)
            (key: k, patient: widget.patientName, phone: widget.phone),
        ],
      );
    };
  }

  void _saveRename(String key) {
    // م191/ب-٢ — تسمية صورة الأشعة كانت بلا أي فحص.
    if (!gateStaff(context, 'xrays.manage')) return;
    final cfg = Map<String, Object?>.from(ref.read(appConfigProvider));
    // م355/أ — الاسمُ يصل الصفَّ والإعداداتَ معاً (كتابةٌ مزدوجة).
    _writeConfig(applyXrayRename(
        ref.read(reposProvider).xrays, cfg, key, renameCtl.text));
    setState(() => editingKey = null);
    _snack('تم حفظ الاسم');
  }

  void _openViewer(List<String> keys, int index) {
    final store = ref.read(xrayStoreProvider);
    final remote = ref.read(r2ClientProvider);
    final isOnline = ref.read(syncContextProvider).isOnline;
    final cfg = ref.read(appConfigProvider);
    // م79 — تسجيل الاطّلاع على صورة أشعة.
    //
    // يُسجَّل عند **فتح العارض** لا عند كل تنقّل بين الصور داخله: التنقّل
    // بالسهم يُنتج عشرات القيود للجلسة الواحدة فيغرق السجلّ، والحدث
    // المعتبَر هو أن مستخدماً فتح أشعة هذا المريض في هذا الوقت.
    recordAudit(
      ref.read(localDbProvider),
      action: AuditAction.viewXray,
      entity: 'xrays',
      entityId: index >= 0 && index < keys.length ? keys[index] : null,
      detail: {'count': keys.length},
    );
    // م355/ب — بياناتُ الصورة من الصف أوّلاً ثم الإعدادات (xrayMetaOf).
    final xr = ref.read(reposProvider).xrays;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => XrayViewerScreen(
          keys_: keys,
          startIndex: index,
          bytesOf: store.fullImageBytes,
          fullBytesOf: store.fileBytes,
          fetchFull: remote == null
              ? null
              : (k) async {
                  if (!isOnline()) throw Exception('offline');
                  final full = remote is R2Client
                      ? await remote.downloadFull(k)
                      : await remote.fetchBytes(k, thumb: false);
                  if (full == null || full.isEmpty) return null;
                  store.cacheDownload(k, full);
                  return full;
                },
          nameOf: (k) {
            final n = '${xrayMetaOf(xr, cfg, k)['name'] ?? ''}';
            return n.isEmpty ? 'أشعة' : n;
          },
          // م174 — ختم التاريخ (العارض والمقارنة) + ترتيب قبل/بعد.
          dateOf: (k) => _arDateLabel(xrayMetaOf(xr, cfg, k)),
          tsOf: (k) {
            final ts = xrayMetaOf(xr, cfg, k)['createdAt'];
            return ts is num ? ts.toInt() : 0;
          },
          patientName: widget.patientName,
          centerName: '${jsOr(cfg['centerName'], 'المركز')}',
          onDelete: _delete,
        ),
      ),
    );
  }

  // ── التحديد المتعدد (ضغط مطوّل 500ms) ──
  void _enterMs(String key) => setState(() {
    msMode = true;
    selected
      ..clear()
      ..add(key);
  });

  void _toggleSelect(String key) => setState(() {
    if (!selected.remove(key)) selected.add(key);
    if (selected.isEmpty) msMode = false;
  });

  /// تاريخ عربي — توأم toLocaleDateString('ar'): «٢٧ يوليو ٢٠٢٦».
  String _arDateLabel(Map<String, Object?> meta) {
    final ts = meta['createdAt'];
    if (ts is! num || ts <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ts.toInt());
    const months = [
      'يناير',
      'فبراير',
      'مارس',
      'أبريل',
      'مايو',
      'يونيو',
      'يوليو',
      'أغسطس',
      'سبتمبر',
      'أكتوبر',
      'نوفمبر',
      'ديسمبر',
    ];
    const ar = ['٠', '١', '٢', '٣', '٤', '٥', '٦', '٧', '٨', '٩'];
    String n(int v) => '$v'.split('').map((c) => ar[int.parse(c)]).join();
    return '${n(d.day)} ${months[d.month - 1]} ${n(d.year)}';
  }

  // ── مصغرة بثلاث حالات: صورة / سبينر استرجاع / فشل أحمر ──
  Widget _thumb(String key, {double size = 52, double radius = 8}) {
    final bytes = ref.read(xrayStoreProvider).thumbnailBytes(key);
    if (bytes != null) {
      final cacheW = (size * MediaQuery.devicePixelRatioOf(context))
          .round()
          .clamp(96, 512);
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: GlassColors.of(context).line),
        ),
        clipBehavior: Clip.antiAlias,
        child: Image.memory(
          bytes,
          fit: BoxFit.cover,
          cacheWidth: cacheW,
          gaplessPlayback: true,
        ),
      );
    }
    final restorer = ref.read(xrayThumbRestorerProvider);
    final online = ref.read(syncContextProvider).isOnline();
    // بلا عامل R2 لا استرجاع ممكناً ⇒ حالة الفشل مباشرة.
    var failedState = restorer == null;
    if (restorer != null) {
      restorer.request(key, online: online);
      failedState = restorer.isFailed(key);
    }
    if (failedState) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: const Color.fromRGBO(239, 68, 68, .08),
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: GlassColors.of(context).line),
        ),
        child: const Icon(
          Icons.broken_image_outlined,
          size: 16,
          color: Color.fromRGBO(239, 68, 68, .5),
        ),
      );
    }
    return AppSkeletonGate(
      isLoading: true,
      hasData: false,
      placeholderWidth: size,
      placeholderHeight: size,
      silentPlaceholder: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: const Color.fromRGBO(27, 94, 71, .06),
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: GlassColors.of(context).line),
        ),
      ),
      skeletonBuilder: (_) => AppSkeleton(
        variant: AppSkeletonVariant.mediaTile,
        width: size,
        height: size,
        borderRadius: BorderRadius.circular(radius),
      ),
      builder: (_) => const SizedBox.shrink(),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(xrayVersionProvider); // نبضات الاسترجاع الخلفي
    final cfg = ref.watch(appConfigProvider);
    final keys = _visibleKeys(cfg);
    final details = '${cfg['xrayViewMode']}' == 'details';
    final xraysRepo = ref.watch(reposProvider).xrays;

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: (GlassColors.active(context) ? GlassColors.of(context).brandIcon.withValues(alpha: .04) : const Color.fromRGBO(27, 94, 71, .04)),
        border: Border.all(color: (GlassColors.active(context) ? GlassColors.of(context).brandIcon.withValues(alpha: .13) : const Color.fromRGBO(27, 94, 71, .13))),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── شريط التحديد المتعدد / الترويسة ──
          if (msMode)
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: const Color.fromRGBO(239, 68, 68, .06),
                border: Border.all(
                  color: const Color.fromRGBO(239, 68, 68, .15),
                ),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${selected.length} محددة',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: (GlassColors.active(context) ? GlassColors.of(context).brandText : BrandColors.brand700),
                      ),
                    ),
                  ),
                  _msBtn(
                    key: const Key('xray-ms-del'),
                    label: 'حذف',
                    bg: const Color.fromRGBO(239, 68, 68, .15),
                    border: const Color.fromRGBO(239, 68, 68, .3),
                    color: const Color(0xFFF87171),
                    onTap: () => _deleteSelected(keys),
                  ),
                  const SizedBox(width: 6),
                  _msBtn(
                    key: const Key('xray-ms-cancel'),
                    label: 'إلغاء',
                    bg: GlassColors.of(context).ink.withValues(alpha: .04),
                    border: GlassColors.of(context).line,
                    color: GlassColors.of(context).brand700,
                    onTap: () => setState(() {
                      msMode = false;
                      selected.clear();
                    }),
                  ),
                ],
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  Expanded(
                    child: Opacity(
                      opacity: .55,
                      child: Row(
                        children: [
                          Icon(
                            Icons.add_circle_outline_rounded,
                            size: 11,
                            color: GlassColors.of(context).ink,
                          ),
                          const SizedBox(width: 4),
                          // م176 — قصاصة رشيقة مع خط المساحة الجديد.
                          Flexible(
                            child: Text(
                              'صور الأشعة (${keys.length})',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: GlassColors.of(context).ink,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  // م176 — خط المساحة (المستخدم من الكلي حسب الاشتراك)
                  // بسلوك عداد الاشتراك نفسه — يتحدث مع كل حذف/إضافة.
                  _storageMini(),
                  const SizedBox(width: 8),
                  // مبدّل النمط التوأم — xray-seg.
                  Container(
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      color: GlassColors.of(context).ink.withValues(alpha: .04),
                      border: Border.all(
                        color: GlassColors.of(context).ink.withValues(alpha: .08),
                      ),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _segBtn(
                          key: const Key('xray-seg-grid'),
                          icon: Icons.grid_view_rounded,
                          on: !details,
                          onTap: () => _setViewMode(cfg, 'grid'),
                        ),
                        const SizedBox(width: 2),
                        _segBtn(
                          key: const Key('xray-seg-details'),
                          icon: Icons.view_list_rounded,
                          on: details,
                          onTap: () => _setViewMode(cfg, 'details'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

          // ── المحتوى ──
          if (keys.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Opacity(
                opacity: .55,
                child: Text(
                  'لا توجد صور أشعة',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: GlassColors.of(context).ink),
                ),
              ),
            )
          else if (!details)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                padding: EdgeInsets.zero,
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 58,
                  mainAxisExtent: 52,
                  crossAxisSpacing: 6,
                  mainAxisSpacing: 6,
                ),
                itemCount: keys.length,
                itemBuilder: (context, i) => Center(
                  child: SizedBox(
                    width: 52,
                    height: 52,
                    child: GestureDetector(
                      key: Key('xray-thumb-$i'),
                      onTap: () => msMode
                          ? _toggleSelect(keys[i])
                          : _openViewer(keys, i),
                      onLongPress: () => _enterMs(keys[i]),
                      child: Stack(
                        children: [
                          _thumb(keys[i]),
                          // م198 — حالةُ الرفع في الشبكة أيضاً: كانت الشبكة
                          // عمياء عنها تماماً (لا تقرأ `upload_status`)، فصورةٌ
                          // معلّقةٌ تبدو مثل المرفوعة حرفياً. النقطةُ هنا
                          // بدلالةِ القائمة نفسها بقرار المالك: برتقالية أثناء
                          // الرفع، ثم حمراء **مرةً واحدة** بعد النجاح.
                          if (!msMode) _gridDot(xraysRepo, keys[i], i),
                          if (msMode)
                            Positioned(
                              top: 2,
                              right: 2,
                              child: Container(
                                key: Key('xray-check-$i'),
                                width: 18,
                                height: 18,
                                decoration: BoxDecoration(
                                  color: selected.contains(keys[i])
                                      ? (GlassColors.active(context) ? GlassColors.of(context).brand600.withValues(alpha: .9) : const Color.fromRGBO(27, 94, 71, .9))
                                      : Colors.white.withValues(alpha: .7),
                                  border: Border.all(
                                    color: selected.contains(keys[i])
                                        ? GlassColors.of(context).brand
                                        : Colors.black.withValues(alpha: .3),
                                    width: 1.5,
                                  ),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: selected.contains(keys[i])
                                    ? const Icon(
                                        Icons.check_rounded,
                                        size: 13,
                                        color: Colors.white,
                                      )
                                    : null,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(
                children: [
                  for (var i = 0; i < keys.length; i++)
                    _detRow(cfg, xraysRepo, keys, i),
                ],
              ),
            ),

          // ── الرفع ──
          if (uploading)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                color: (GlassColors.active(context) ? GlassColors.of(context).brandIcon.withValues(alpha: .12) : const Color.fromRGBO(27, 94, 71, .12)),
                border: Border.all(color: (GlassColors.active(context) ? GlassColors.of(context).brandIcon.withValues(alpha: .3) : const Color.fromRGBO(27, 94, 71, .3))),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: GlassColors.of(context).brand700,
                    ),
                  ),
                  SizedBox(width: 8),
                  Text(
                    'جاري التحميل...',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: (GlassColors.active(context) ? GlassColors.of(context).brandText : BrandColors.brand700),
                    ),
                  ),
                ],
              ),
            )
        ],
      ),
    );
  }

  void _setViewMode(Map<String, Object?> cfg, String mode) {
    if ('${cfg['xrayViewMode']}' != mode) {
      _writeConfig({...cfg, 'xrayViewMode': mode});
    }
  }

  Widget _segBtn({
    required Key key,
    required IconData icon,
    required bool on,
    required VoidCallback onTap,
  }) => Material(
    color: on ? (GlassColors.active(context) ? GlassColors.of(context).brand600.withValues(alpha: .95) : const Color.fromRGBO(27, 94, 71, .95)) : Colors.transparent,
    borderRadius: BorderRadius.circular(7),
    child: InkWell(
      key: key,
      borderRadius: BorderRadius.circular(7),
      onTap: onTap,
      child: SizedBox(
        width: 30,
        height: 26,
        child: Icon(
          icon,
          size: 15,
          color: on ? Colors.white : (GlassColors.active(context) ? GlassColors.of(context).mut : const Color(0xFF6B7280)),
        ),
      ),
    ),
  );

  Widget _msBtn({
    required Key key,
    required String label,
    required Color bg,
    required Color border,
    required Color color,
    required VoidCallback onTap,
  }) => Material(
    color: bg,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
      side: BorderSide(color: border),
    ),
    child: InkWell(
      key: key,
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ),
    ),
  );

  /// أزرار العرض التفصيلي المربعة — xray-det-btn التوأم.
  Widget _detBtn({
    Key? key,
    required Widget child,
    required VoidCallback onTap,
    Color? bg,
    Color? border,
  }) => Material(
    color: bg ?? GlassColors.of(context).ink.withValues(alpha: .03),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
      side: BorderSide(color: border ?? GlassColors.of(context).ink.withValues(alpha: .08)),
    ),
    child: InkWell(
      key: key,
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: SizedBox(width: 28, height: 28, child: Center(child: child)),
    ),
  );

  /// م176 — خط المساحة المصغر برأس البطاقة: «المستخدم من الكلي» + شريط
  /// تقدمٍ رفيع بعتبات ألوان عداد الاشتراك نفسها (يُقرأ حياً كل بناء).
  Widget _storageMini() {
    final meter = ref.read(storageMeterProvider);
    final used = meter.usedBytes;
    final quota = meter.quotaBytes;
    final ratio = quota <= 0 ? 0.0 : (used / quota).clamp(0.0, 1.0);
    final color = switch (ratio) {
      >= 0.95 => (GlassColors.active(context) ? GlassColors.of(context).red : const Color(0xFFC0392B)),
      >= 0.9 => GlassColors.of(context).goldDark,
      >= 0.8 => GlassColors.of(context).gold,
      _ => GlassColors.of(context).brand,
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // انكماشٌ رشيق على الشاشات الضيقة/الخطوط العريضة (لا فيضان).
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 96),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              '${humanBytesAr(used)} من ${humanBytesAr(quota)}',
              key: const Key('xray-storage-mini'),
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w700,
                color: GlassColors.of(context).mut,
              ),
            ),
          ),
        ),
        const SizedBox(height: 2),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: SizedBox(
            width: 76,
            child: LinearProgressIndicator(
              value: ratio == 0 ? 0.02 : ratio,
              minHeight: 4,
              backgroundColor: color.withValues(alpha: .15),
              valueColor: AlwaysStoppedAnimation(color),
            ),
          ),
        ),
      ],
    );
  }

  /// صف العرض التفصيلي — xray-det-row التوأم.
  /// م198 — حالةُ رفع صورةٍ واحدة، بدلالةٍ **واحدة** للقائمة والشبكة.
  ///
  ///  كانت الشبكة عمياء تماماً عن `upload_status`: بلاغُ المالك أن الصورة
  ///  قيد الرفع لا تُميَّز فيها. واستخراجُ الحكم هنا يمنع انحرافَ الدلالتين
  ///  عن بعضهما لاحقاً — وضعان يقرآن الحقيقة نفسها من مكانٍ واحد.
  ///
  ///  الدلالة (قرار المالك: «نفس القائمة حرفياً»):
  ///   • غير مرفوعة ⇒ برتقالية (ما تزال ترفع).
  ///   • رُفعت ولم تُشاهَد ⇒ حمراء **مرةً واحدة**؛ تُختم مشاهدتها محلياً
  ///     فلا تعود، وتبقى طوال الجلسة كي يراها المستخدم فعلاً.
  ///   • رُفعت وشوهدت ⇒ لا نقطة.
  _XrayDot _dotState(dynamic xraysRepo, String key) {
    final row = xraysRepo.getById(key);
    final uploaded = '${row?['upload_status']}' == 'uploaded';
    if (!uploaded) return _XrayDot.pending;
    // م176 — الختمُ محليّ (`xray.up_seen`) فلا تتكرر النقطة عبر الجلسات.
    if (!_seenUploads.contains(key)) {
      _sessionDots.add(key);
      _seenUploads.add(key);
      final db = ref.read(localDbProvider);
      final snapshot = _seenUploads.toList();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        setMetaJson(db, 'xray.up_seen', snapshot);
      });
    }
    return _sessionDots.contains(key) ? _XrayDot.justUploaded : _XrayDot.none;
  }

  /// نقطةُ الحالة في وضع الشبكة — زاويةُ المصغّرة، بحدٍّ أبيض كي تُرى على
  /// الصور الفاتحة والداكنة معاً.
  Widget _gridDot(dynamic xraysRepo, String key, int i) {
    final st = _dotState(xraysRepo, key);
    if (st == _XrayDot.none) return const SizedBox.shrink();
    final pending = st == _XrayDot.pending;
    return Positioned(
      top: 3,
      right: 3,
      child: Container(
        key: Key(pending ? 'xray-gdot-pending-$i' : 'xray-gdot-done-$i'),
        width: 9,
        height: 9,
        decoration: BoxDecoration(
          color: pending ? const Color(0xFFF59E0B) : const Color(0xFFEF4444),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 1.2),
        ),
      ),
    );
  }

  Widget _detRow(
    Map<String, Object?> cfg,
    dynamic xraysRepo,
    List<String> keys,
    int i,
  ) {
    final key = keys[i];
    final meta = xrayMetaOf(xraysRepo, cfg, key); // م355/ب — الصفُّ أوّلاً
    final row = xraysRepo.getById(key);
    final uploaded = '${row?['upload_status']}' == 'uploaded';
    final name = '${meta['name'] ?? ''}';
    final date = _arDateLabel(meta);
    // م176 — حجم الملف بجانب التاريخ (من خريطة أحجام عداد التخزين).
    final sz = ref.read(storageMeterProvider).sizeOf(key);
    final dateSize = [
      if (date.isNotEmpty) date,
      if (sz > 0) humanBytesAr(sz),
    ].join(' · ');
    // م198 — الحكم من الدالة المشتركة (نفسها التي تخدم الشبكة) بدل تكراره.
    final showDot = _dotState(xraysRepo, key) == _XrayDot.justUploaded;
    // م198 — التحديد المتعدد في وضع القائمة أيضاً (طلب المالك: «مو بس
    // الشبكة»). كان محصوراً في الشبكة لأن `onLongPress` لم يوجد إلا هناك،
    // فمن يعمل بوضع القائمة لا يملك حذفاً جماعياً بتّةً. الآن الضغطةُ
    // المطوّلة على الصف تدخل الوضع، والنقرةُ تُبدّل الاختيار، وشريطُ
    // «N محددة · حذف · إلغاء» واحدٌ للوضعين — فالسلوك متماثل هاتفاً وكمبيوتر.
    final picked = selected.contains(key);
    return GestureDetector(
      key: Key('xray-det-cell-$i'),
      onLongPress: () => _enterMs(key),
      onTap: msMode ? () => _toggleSelect(key) : null,
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: msMode && picked
              ? (GlassColors.active(context) ? GlassColors.of(context).brandIcon.withValues(alpha: .12) : const Color.fromRGBO(27, 94, 71, .12))
              : (GlassColors.active(context) ? GlassColors.of(context).brandIcon.withValues(alpha: .04) : const Color.fromRGBO(27, 94, 71, .04)),
          border: Border.all(
            color: msMode && picked
                ? GlassColors.of(context).brand
                : (GlassColors.active(context) ? GlassColors.of(context).brandIcon.withValues(alpha: .1) : const Color.fromRGBO(27, 94, 71, .1)),
          ),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            if (msMode) ...[
              Container(
                key: Key('xray-det-check-$i'),
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  color: picked
                      ? (GlassColors.active(context) ? GlassColors.of(context).brand600.withValues(alpha: .9) : const Color.fromRGBO(27, 94, 71, .9))
                      : Colors.white,
                  border: Border.all(
                    color: picked
                        ? GlassColors.of(context).brand
                        : Colors.black.withValues(alpha: .25),
                    width: 1.5,
                  ),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: picked
                    ? const Icon(
                        Icons.check_rounded,
                        size: 14,
                        color: Colors.white,
                      )
                    : null,
              ),
              const SizedBox(width: 8),
            ],
            InkWell(
              onTap: () => msMode ? _toggleSelect(key) : _openViewer(keys, i),
              child: _thumb(key, size: 48, radius: 10),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: editingKey == key
                  ? Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const Key('xray-rename'),
                            controller: renameCtl,
                            autofocus: true,
                            maxLength: 60,
                            style: TextStyle(
                              fontSize: 13,
                              color: (GlassColors.active(context) ? GlassColors.of(context).brandText : BrandColors.brand700),
                            ),
                            onSubmitted: (_) => _saveRename(key),
                            decoration: InputDecoration(
                              isDense: true,
                              counterText: '',
                              hintText: 'اسم الصورة',
                              filled: true,
                              fillColor: GlassColors.of(context).surface,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 6,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: BorderSide(
                                  color: (GlassColors.active(context) ? GlassColors.of(context).line : Color.fromRGBO(17, 74, 56, .45)),
                                ),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(8),
                                borderSide: BorderSide(
                                  color: (GlassColors.active(context) ? GlassColors.of(context).line : Color.fromRGBO(17, 74, 56, .45)),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        _detBtn(
                          key: const Key('xray-rename-save'),
                          bg: const Color.fromRGBO(34, 197, 94, .12),
                          border: const Color.fromRGBO(34, 197, 94, .25),
                          onTap: () => _saveRename(key),
                          child: const Icon(
                            Icons.check_rounded,
                            size: 15,
                            color: Color(0xFF22C55E),
                          ),
                        ),
                        const SizedBox(width: 4),
                        _detBtn(
                          key: const Key('xray-rename-cancel'),
                          onTap: () => setState(() => editingKey = null),
                          child: Text(
                            '✕',
                            style: TextStyle(
                              fontSize: 12,
                              color: GlassColors.of(context).mut,
                            ),
                          ),
                        ),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                name.isEmpty ? 'أشعة' : name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: (GlassColors.active(context) ? GlassColors.of(context).brandText : BrandColors.brand700),
                                ),
                              ),
                            ),
                            // م176 — نقطة نجاح الرفع الحمراء (تظهر مرةً
                            // واحدة — تُختم مشاهدتها محلياً) بدل الشارة.
                            if (showDot) ...[
                              const SizedBox(width: 5),
                              Container(
                                key: Key('xray-dot-$i'),
                                width: 8,
                                height: 8,
                                decoration: const BoxDecoration(
                                  color: Color(0xFFEF4444),
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            if (dateSize.isNotEmpty) ...[
                              Flexible(
                                child: Opacity(
                                  opacity: .5,
                                  child: Text(
                                    dateSize,
                                    key: Key('xray-datesize-$i'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: GlassColors.of(context).ink,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                            ],
                            // م176 — «مرفوعة» أزيلت (حلت محلها النقطة) —
                            // شارة الانتظار وحدها تبقى.
                            if (!uploaded)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color.fromRGBO(234, 179, 8, .15),
                                  border: Border.all(
                                    color: const Color.fromRGBO(
                                      234,
                                      179,
                                      8,
                                      .25,
                                    ),
                                  ),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.schedule_rounded,
                                      size: 9,
                                      color: (GlassColors.active(context) ? GlassColors.of(context).goldDark : Color(0xFFB8860B)),
                                    ),
                                    const SizedBox(width: 3),
                                    Text(
                                      'بانتظار الرفع',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: (GlassColors.active(context) ? GlassColors.of(context).goldDark : const Color(0xFFB8860B)),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
            ),
            // م198 — أزرارُ الصف تُخفى أثناء التحديد المتعدد: نقرةٌ على
            // «حذف» أو «إعادة تسمية» وسط اختيارٍ جماعي نيّةٌ ملتبسة، وإخفاؤها
            // يجعل الوضعَ صريحاً كما في الشبكة.
            if (editingKey != key && !msMode) ...[
              const SizedBox(width: 6),
              // م176 — التعديل والحذف مجموعان بقائمة ثلاث نقاطٍ واحدة
              // (قرار المالك) — بنفس مفاتيح الاختبارات على عنصرَي القائمة.
              MenuAnchor(
                style: MenuStyle(
                  backgroundColor: WidgetStatePropertyAll(GlassColors.of(context).surface),
                  elevation: const WidgetStatePropertyAll(6),
                  shape: WidgetStatePropertyAll(
                    RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: GlassColors.of(context).line),
                    ),
                  ),
                ),
                menuChildren: [
                  MenuItemButton(
                    key: Key('xray-rename-btn-$i'),
                    onPressed: () => setState(() {
                      editingKey = key;
                      renameCtl.text = name;
                    }),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.edit_rounded,
                          size: 15,
                          color: (GlassColors.active(context) ? GlassColors.of(context).mut : Color(0xFF6B7280)),
                        ),
                        SizedBox(width: 8),
                        Text('تعديل الاسم', style: TextStyle(fontSize: 12.5)),
                      ],
                    ),
                  ),
                  MenuItemButton(
                    key: Key('xray-del-btn-$i'),
                    onPressed: () => _delete(key),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.delete_outline_rounded,
                          size: 15,
                          color: Color(0xFFF87171),
                        ),
                        SizedBox(width: 8),
                        Text(
                          'حذف',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Color(0xFFF87171),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                builder: (ctx, controller, _) => _detBtn(
                  key: Key('xray-more-$i'),
                  onTap: () => controller.isOpen
                      ? controller.close()
                      : controller.open(),
                  child: Icon(
                    Icons.more_vert_rounded,
                    size: 15,
                    color: (GlassColors.active(context) ? GlassColors.of(context).mut : Color(0xFF6B7280)),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

