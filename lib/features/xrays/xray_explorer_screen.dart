/// م352–م354 — **مستكشفُ صور الأشعة — عيادةٌ ← مريضٌ ← صور، بتحميلٍ كسول**
///
/// ## بلاغُ المالك (2026-09-04)
///
/// م352: «الدخولُ على كامل صور الأشعة لهذا الحساب: مجلداتٌ أنيقةٌ ومرتّبة
/// (المجلد باسم ملف المريض) شبيهةٌ بويندوز 11 … قائمةٌ أو مصغّرات … الحذفُ
/// الحقيقيُّ مع شريط المساحة … حذفُ المجلد كاملاً أو مشاركتُه zip … الكمبيوتر
/// والهاتف». م353: «السهمُ لليمين · أزرارٌ أصغر · الصورُ تتحمّل بمجرد دخول
/// المجلد · مشاركةٌ متعددة · الرجوعُ مستوىً واحداً».
///
/// م354: «اجعل الفرزَ أوّل شيءٍ حسب العيادة على شكل مجلدٍ شكلُه مختلف وداخله
/// مجلداتُ المرضى … لا تحمّل كلَّ صور الأشعة مرةً واحدة من السحابة، حمّل فقط
/// المجلدَ الذي أفتحه … وطريقةُ عرض المجلدات ما لازم يحمّل كلَّ المجلدات مرةً
/// وحدة — نفس سلوك سجل المرضى … يتحمّل 10 سنوات».
///
/// ## التصميم
///
/// * **ودجةٌ واحدةٌ للمنصّتين**: الهاتفُ شاشةٌ كاملة، والمكتبُ نافذةٌ واسعة
///   ([openXrayExplorer]).
/// * **ثلاثةُ مستويات**: الجذرُ مجلداتُ العيادات (شكلٌ مميّز: لونُ العلامة
///   وشارةُ عيادة) ← مجلداتُ المرضى داخل العيادة ← صورُ المريض. الصورُ القديمةُ
///   بلا عيادة في مجلد «بلا عيادة».
/// * **الحقيقةُ من جدول `xrays` بـSQL** ([XrayTreeSource]) لا من الإعدادات:
///   استعلاماتٌ مجمَّعةٌ مفهرسة، وترقيمٌ بنموّ الحدّ (60) كسجلّ المرضى — حجمُ
///   ما يُقرأ يتبع ما على الشاشة لا حجمَ الأرشيف. الاسمُ وحدَه من `xrayMeta`.
/// * **تحميلٌ كسولٌ صارم**: لا شيءَ يُطلب من السحابة إلا مصغّراتُ البلاطات
///   **المبنيّة** (الظاهرة) داخل مجلد المريض المفتوح؛ لا استرجاعٌ مسبقٌ لكلِّ
///   المجلد، ومعايناتُ أيقونات المجلدات من المخبأ المحلي فقط.
/// * الحذفُ بالدلالة المشتركة ([applyXrayDeletes]) على السطل الحقيقيّ في
///   الإعدادات ([xrayBucketOfKey]) خلف تأكيدٍ صريحٍ وبوابةِ `records.delete`.
/// * المشاركةُ بخيارَين (zip / صورٌ متعددة)؛ النسخُ الكاملةُ الغائبةُ تُجلب من
///   R2 قبل المشاركة.
/// * زرُّ الرجوع يعود مستوىً واحداً: تحديدٌ ← مريضٌ ← عيادةٌ ← الجذر ← خروج.
library;

import 'dart:io' show Directory, File;
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart'
    show FileSaveLocation, XTypeGroup, getDirectoryPath, getSaveLocation;
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart' show getTemporaryDirectory;
import 'package:share_plus/share_plus.dart' show Share, XFile;

import '../../app/providers.dart';
import '../../core/utils/exclusive_action.dart';
import '../xrays/prepare_recycle.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/phone_glass_theme.dart';
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../../widgets/app_skeleton.dart'
    show AppSkeleton, AppSkeletonGate, AppSkeletonVariant;
import '../../data/cloud/r2_client.dart' show R2Client;
import '../desktop/desktop_gate.dart' show isDesktopUi;
import '../staff/staff_gate.dart' show gateStaff;
import 'storage_meter.dart' show StorageLevel, humanBytesAr;
import 'xray_delete.dart' show applyXrayDeletes;
import 'xray_explorer_model.dart';
import 'xray_store.dart' show xrayMetaFor;
import 'xray_tree_source.dart';
import 'xray_viewer.dart' show XrayViewerScreen;

/// يفتح المستكشف: شاشةً كاملةً على الهاتف، ونافذةً واسعةً على المكتب.
Future<void> openXrayExplorer(BuildContext context) {
  if (isDesktopUi(context)) {
    final size = MediaQuery.sizeOf(context);
    return showDialog<void>(
      context: context,
      useRootNavigator: true,
      builder: (_) => Dialog(
        insetPadding: const EdgeInsets.all(24),
        clipBehavior: Clip.hardEdge,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: SizedBox(
          key: const Key('xe-desktop'),
          width: (size.width * .92).clamp(720.0, 1280.0),
          height: (size.height * .9).clamp(480.0, 1000.0),
          child: const XrayExplorerScreen(embedded: true),
        ),
      ),
    );
  }
  return Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute(builder: (_) => const XrayExplorerScreen()),
  );
}

/// طريقةُ المشاركة التي يختارها المستخدم.
enum XrayShareMode { zip, files }

class XrayExplorerScreen extends ConsumerStatefulWidget {
  const XrayExplorerScreen({super.key, this.embedded = false});

  /// داخل نافذةِ المكتب (بلا Scaffold كامل، وزرُّ إغلاقٍ بدل الرجوع).
  final bool embedded;

  @override
  ConsumerState<XrayExplorerScreen> createState() => _XrayExplorerScreenState();
}

class _XrayExplorerScreenState extends ConsumerState<XrayExplorerScreen> {
  XrayView _view = XrayView.grid;
  bool _viewTouched = false;
  XraySort _sort = XraySort.newest;
  String _query = '';
  bool _searching = false;
  final _searchCtl = TextEditingController();

  /// المستوى: `_clinic == null` الجذر؛ ثم مرضى العيادة؛ ثم صورُ `_patient`.
  XrayClinicNode? _clinic;
  XrayPatientNode? _patient;

  /// سقفُ ما يُطلب الآن من المرضى/الصور — يكبر عند نهاية التمرير (م354).
  int _patientLimit = kXrayPageSize;
  int _itemLimit = kXrayPageSize;

  final Set<String> _selected = {};
  bool _busy = false;

  @override
  void dispose() {
    _searchCtl.dispose();
    super.dispose();
  }

  // ── البيانات ─────────────────────────────────────────────────────────────

  XrayTreeSource _source(Map<String, Object?> cfg) {
    final meter = ref.read(storageMeterProvider);
    return XrayTreeSource(
      ref.read(localDbProvider),
      nameOf: (k) => '${xrayMetaFor(cfg, k)['name'] ?? ''}',
      metaTsOf: (k) {
        final ts = xrayMetaFor(cfg, k)['createdAt'];
        return ts is num ? ts.toInt() : 0;
      },
      sizeOf: meter.sizeOf,
    );
  }

  List<XrayClinicNode> _sortedClinics(List<XrayClinicNode> all) {
    final q = _query.trim().toLowerCase();
    final list = [
      for (final c in all)
        if (q.isEmpty || c.title.toLowerCase().contains(q)) c,
    ];
    list.sort((a, b) {
      final c = switch (_sort) {
        XraySort.newest => b.latestTs.compareTo(a.latestTs),
        XraySort.name => a.title.compareTo(b.title),
        XraySort.size || XraySort.count => b.images.compareTo(a.images),
      };
      return c != 0 ? c : a.title.compareTo(b.title);
    });
    return list;
  }

  void _toast(String msg) {
    if (mounted) showAppToast(context, msg);
  }

  void _bump() {
    // النبضة بعد الإطار — النمط المعتمد في المشروع (لا إشعار وسط البناء).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(configRevProvider.notifier).state++;
      ref.read(xrayVersionProvider.notifier).state++;
    });
  }

  // ── التنقّل بين المستويات ────────────────────────────────────────────────

  void _openClinic(XrayClinicNode c) {
    setState(() {
      _clinic = c;
      _patient = null;
      _patientLimit = kXrayPageSize;
      _selected.clear();
      _closeSearch();
    });
  }

  /// م354 — فتحُ مجلدِ مريض لا يطلب شيئاً مسبقاً: البلاطاتُ **المبنيّة** وحدَها
  /// تطلب مصغّراتَها الغائبة ([_thumbTile])، والصفحةُ الأولى 60 صورة.
  void _openFolder(XrayPatientNode f) {
    setState(() {
      _patient = f;
      _itemLimit = kXrayPageSize;
      _selected.clear();
      _closeSearch();
    });
  }

  void _closeSearch() {
    _searching = false;
    _searchCtl.clear();
    _query = '';
  }

  /// زرُّ الرجوع (النظام/الإيماءة) يعود **مستوىً واحداً**: تحديدٌ ← مريضٌ ←
  /// عيادةٌ ← الجذر ← خروجٌ من الشاشة.
  void _backOneLevel() {
    setState(() {
      if (_selected.isNotEmpty) {
        _selected.clear();
      } else if (_patient != null) {
        _patient = null;
      } else {
        _clinic = null;
        _patientLimit = kXrayPageSize;
      }
    });
  }

  /// نموُّ الحدّ عند ظهور بلاطة «المزيد» — حارسٌ ضد التكرار في الإطار نفسِه:
  /// لا نموَّ إن كان الحدُّ يسبق المحمَّلَ أصلاً (طلبٌ قائم).
  void _growPatients(int loaded) {
    if (_patientLimit > loaded) return;
    setState(() => _patientLimit += kXrayPageSize);
  }

  void _growItems(int loaded) {
    if (_itemLimit > loaded) return;
    setState(() => _itemLimit += kXrayPageSize);
  }

  // ── الحذف ────────────────────────────────────────────────────────────────

  Future<bool> _confirm(String title, String body) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        key: const Key('xe-confirm-delete'),
        title: Text(title, style: const TextStyle(fontSize: 16)),
        content: Text(body, style: const TextStyle(fontSize: 13, height: 1.6)),
        actions: [
          TextButton(
            key: const Key('xe-confirm-cancel'),
            onPressed: () => Navigator.pop(c, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('xe-confirm-ok'),
            style: FilledButton.styleFrom(foregroundColor: GlassColors.active(context) ? GlassColors.of(context).brand900 : null, backgroundColor: GlassColors.of(context).red),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('حذف نهائي'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _deleteItems(XrayPatientNode f, List<String> keys) =>
      runExclusive(this,'_deleteItems',()=>_deleteItemsImpl(f,keys));

  Future<void> _deleteItemsImpl(XrayPatientNode f, List<String> keys) async {
    if (keys.isEmpty) return;
    if (!gateStaff(context, 'records.delete')) return;
    final n = keys.length;
    if (!await _confirm(
      n == 1 ? 'حذف الصورة؟' : 'حذف $n صور؟',
      'تُحذف من هذا الجهاز ومن السحابة ومن كل الأجهزة، ويمكن للإدارة استعادتها من سلة هذا الجهاز.\n'
      'المجلد: ${f.title}',
    )) {
      return;
    }
    if (!mounted) return;
    if(!await prepareRecycleImages(ref,keys) || !mounted) return;
    _applyDelete(f, keys);
    setState(() {
      _selected.clear();
      _patient = _shrink(f, n);
      _clinic = _shrinkClinic(n, patients: 0);
    });
    _toast(n == 1 ? 'حُذفت الصورة' : 'حُذفت $n صور');
  }

  Future<void> _deleteFolder(XrayPatientNode f) =>
      runExclusive(this,'_deleteFolder',()=>_deleteFolderImpl(f));

  Future<void> _deleteFolderImpl(XrayPatientNode f) async {
    if (!gateStaff(context, 'records.delete')) return;
    if (!await _confirm(
      'حذف مجلد «${f.title}» كاملاً؟',
      'تُحذف ${f.images} صورة من هذا الجهاز ومن السحابة ومن كل '
      'الأجهزة. الاستعادة متاحة للإدارة على هذا الجهاز. ملفُّ المريض نفسُه لا يُمسّ.',
    )) {
      return;
    }
    if (!mounted) return;
    final cfg = ref.read(appConfigProvider);
    final keys = [
      for (final i in _source(cfg).allItems(f.clinicId, f.pk)) i.key,
    ];
    if(!await prepareRecycleImages(ref,keys) || !mounted) return;
    _applyDelete(f, keys);
    setState(() {
      _selected.clear();
      if (_patient?.pk == f.pk) _patient = null;
      _clinic = _shrinkClinic(keys.length, patients: 1);
    });
    _toast('حُذف المجلد «${f.title}» (${keys.length} صورة)');
  }

  XrayPatientNode _shrink(XrayPatientNode f, int n) => XrayPatientNode(
        clinicId: f.clinicId,
        pk: f.pk,
        name: f.name,
        phone: f.phone,
        images: (f.images - n).clamp(0, f.images),
        bytes: 0, // الحجمُ يُعاد حسابُه بالاستعلام عند العودة للمستوى الأعلى
        latestTs: f.latestTs,
        latestKey: f.latestKey,
      );

  XrayClinicNode? _shrinkClinic(int images, {required int patients}) {
    final c = _clinic;
    if (c == null) return null;
    return XrayClinicNode(
      clinicId: c.clinicId,
      patients: (c.patients - patients).clamp(0, c.patients),
      images: (c.images - images).clamp(0, c.images),
      latestTs: c.latestTs,
    );
  }

  void _applyDelete(XrayPatientNode f, List<String> keys) {
    final cfg = ref.read(appConfigProvider);
    applyXrayDeletes(
      repos: ref.read(reposProvider),
      store: ref.read(xrayStoreProvider),
      db: ref.read(localDbProvider),
      meter: ref.read(storageMeterProvider),
      syncCtx: ref.read(syncContextProvider),
      queue: ref.read(xrayUploadQueueProvider),
      targets: [
        for (final k in keys)
          () {
            // السطلُ الحقيقيُّ في الإعدادات (هاتفُه كما كُتب) وإلا ما نعرفه.
            final (name, phone) = xrayBucketOfKey(cfg, k) ?? (f.name, f.phone);
            return (key: k, patient: name, phone: phone.isEmpty ? null : phone);
          }(),
      ],
    );
    _bump();
  }

  // ── المشاركة ─────────────────────────────────────────────────────────────

  /// يختار المستخدمُ طريقةَ المشاركة: zip واحد، أو صورٌ متعددة (كالمعرض).
  /// على المكتب: حفظُ zip، أو حفظُ الصور في مجلد.
  Future<XrayShareMode?> _pickShareMode(int count, bool desktop) {
    return showDialog<XrayShareMode>(
      context: context,
      builder: (c) => SimpleDialog(
        key: const Key('xe-share-mode'),
        title: Text(
          desktop ? 'حفظ $count صورة' : 'مشاركة $count صورة',
          style: const TextStyle(fontSize: 16),
        ),
        children: [
          SimpleDialogOption(
            key: const Key('xe-share-as-files'),
            onPressed: () => Navigator.pop(c, XrayShareMode.files),
            child: Row(
              children: [
                const Icon(Icons.photo_library_outlined, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    desktop
                        ? 'حفظ الصور كملفاتٍ منفصلة في مجلد'
                        : 'صورٌ متعددة — كما تُشارك من المعرض (واتساب وغيره)',
                    style: const TextStyle(fontSize: 13.5),
                  ),
                ),
              ],
            ),
          ),
          SimpleDialogOption(
            key: const Key('xe-share-as-zip'),
            onPressed: () => Navigator.pop(c, XrayShareMode.zip),
            child: Row(
              children: [
                const Icon(Icons.folder_zip_outlined, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    desktop ? 'حفظ ملف zip واحد' : 'ملف zip واحد',
                    style: const TextStyle(fontSize: 13.5),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// النسخُ الكاملةُ للصور: محلياً، وإلا من R2 (وتُحفظ محلياً)، وإلا المصغّرة.
  Future<(List<(String, Uint8List)> files, int lowRes, int missing)>
      _collectFull(List<XrayItem> items) async {
    final store = ref.read(xrayStoreProvider);
    final remote = ref.read(r2ClientProvider);
    final online = ref.read(syncContextProvider).isOnline();
    final files = <(String, Uint8List)>[];
    var lowRes = 0, missing = 0;
    for (final (i, it) in items.indexed) {
      Uint8List? b = store.fileBytes(it.key);
      if (b == null && remote != null && online) {
        try {
          b = await remote.fetchBytes(it.key, thumb: false);
          if (b != null && b.isNotEmpty) store.cacheDownload(it.key, b);
        } catch (_) {
          b = null;
        }
      }
      if (b == null || b.isEmpty) {
        b = store.thumbnailBytes(it.key);
        if (b != null) lowRes++;
      }
      if (b == null || b.isEmpty) {
        missing++;
        continue;
      }
      files.add((xrayZipEntryName(it, i), b));
    }
    return (files, lowRes, missing);
  }

  /// يشارك [only] من المحمَّل، أو **كلَّ** صور المجلد (استعلامٌ كامل — لا
  /// الصفحةَ الظاهرةَ وحدَها).
  Future<void> _share(XrayPatientNode f, {List<XrayItem>? only}) async {
    if (_busy) return;
    if (!gateStaff(context, 'xrays.manage')) return;
    final items = only ??
        _source(ref.read(appConfigProvider)).allItems(f.clinicId, f.pk);
    if (items.isEmpty) return;
    final desktop = isDesktopUi(context);
    final mode = await _pickShareMode(items.length, desktop);
    if (mode == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final (files, lowRes, missing) = await _collectFull(items);
      if (!mounted) return;
      if (files.isEmpty) {
        _toast('لا صورَ متاحةً — تحقّق من الاتصال ثم أعد المحاولة.');
        return;
      }
      final note = [
        if (lowRes > 0) '$lowRes بدقةٍ منخفضة (تعذّر جلب الأصل)',
        if (missing > 0) '$missing غيرُ متاحة',
      ].join(' · ');
      if (mode == XrayShareMode.zip) {
        final zip = await compute(buildXrayZip, files);
        final name = xrayZipFileNameFor(f.title, f.phone);
        if (!mounted) return;
        if (desktop) {
          final FileSaveLocation? loc = await getSaveLocation(
            suggestedName: name,
            acceptedTypeGroups: const [
              XTypeGroup(label: 'ZIP', extensions: ['zip']),
            ],
          );
          if (loc == null) return; // ألغى المستخدم — لا رسالةَ خطأ
          var path = loc.path;
          if (!path.toLowerCase().endsWith('.zip')) path = '$path.zip';
          await File(path).writeAsBytes(zip, flush: true);
          _toast('حُفظ ${files.length} صورة في $path${note.isEmpty ? '' : ' — $note'}');
        } else {
          final dir = await getTemporaryDirectory();
          final path = p.join(dir.path, name);
          await File(path).writeAsBytes(zip, flush: true);
          if (note.isNotEmpty) _toast(note);
          await Share.shareXFiles(
            [XFile(path, mimeType: 'application/zip')],
            subject: 'صور أشعة — ${f.title}',
          );
        }
      } else {
        if (desktop) {
          final dir = await getDirectoryPath();
          if (dir == null) return;
          for (final (name, bytes) in files) {
            await File(p.join(dir, name)).writeAsBytes(bytes, flush: true);
          }
          _toast('حُفظت ${files.length} صورة في $dir${note.isEmpty ? '' : ' — $note'}');
        } else {
          final tmp = await getTemporaryDirectory();
          final dir = Directory(
            p.join(tmp.path, 'xray_share_${DateTime.now().millisecondsSinceEpoch}'),
          )..createSync(recursive: true);
          final xfiles = <XFile>[];
          for (final (name, bytes) in files) {
            final path = p.join(dir.path, name);
            await File(path).writeAsBytes(bytes, flush: true);
            xfiles.add(XFile(path, mimeType: 'image/jpeg'));
          }
          if (note.isNotEmpty) _toast(note);
          await Share.shareXFiles(xfiles, subject: 'صور أشعة — ${f.title}');
        }
      }
    } catch (e) {
      _toast('تعذّرت المشاركة — أعد المحاولة.'); // م377
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ── العارض ───────────────────────────────────────────────────────────────

  void _openViewer(XrayPatientNode f, List<XrayItem> items, int index) {
    final store = ref.read(xrayStoreProvider);
    final remote = ref.read(r2ClientProvider);
    final isOnline = ref.read(syncContextProvider).isOnline;
    final cfg = ref.read(appConfigProvider);
    final keys = [for (final i in items) i.key];
    XrayItem? itemOf(String k) {
      for (final i in items) {
        if (i.key == k) return i;
      }
      return null;
    }
    Navigator.of(context, rootNavigator: true).push(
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
          nameOf: (k) => itemOf(k)?.displayName ?? 'أشعة',
          dateOf: (k) => xrayDateLabel(itemOf(k)?.createdAt ?? 0),
          tsOf: (k) => itemOf(k)?.createdAt ?? 0,
          patientName: f.title,
          centerName: '${cfg['centerName'] ?? 'المركز'}',
          onDelete: (k) => _deleteItems(f, [k]),
        ),
      ),
    );
  }

  // ── القوائم السياقية ─────────────────────────────────────────────────────

  Future<void> _folderMenu(XrayPatientNode f, {Offset? at}) async {
    final desktop = isDesktopUi(context);
    String? choice;
    if (desktop && at != null) {
      final overlay =
          Overlay.of(context).context.findRenderObject() as RenderBox;
      choice = await showMenu<String>(
        context: context,
        position: RelativeRect.fromRect(
          Rect.fromLTWH(at.dx, at.dy, 1, 1),
          Offset.zero & overlay.size,
        ),
        items:  [
          PopupMenuItem(
            key: Key('xe-ctx-open'),
            value: 'open',
            child: Text('فتح'),
          ),
          PopupMenuItem(
            key: Key('xe-ctx-share'),
            value: 'share',
            child: Text('مشاركة / حفظ الصور'),
          ),
          PopupMenuItem(
            key: Key('xe-ctx-delete'),
            value: 'delete',
            child: Text('حذف المجلد', style: TextStyle(color: GlassColors.of(context).red)),
          ),
        ],
      );
    } else {
      choice = await showModalBottomSheet<String>(
        context: context,
        builder: (c) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(f.title,
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                subtitle: Text(_countLabel(f)),
              ),
              ListTile(
                key: const Key('xe-act-open'),
                leading: const Icon(Icons.folder_open_rounded),
                title: const Text('فتح'),
                onTap: () => Navigator.pop(c, 'open'),
              ),
              ListTile(
                key: const Key('xe-act-share'),
                leading: const Icon(Icons.ios_share_rounded),
                title: const Text('مشاركة الصور (zip أو متعددة)'),
                onTap: () => Navigator.pop(c, 'share'),
              ),
              ListTile(
                key: const Key('xe-act-delete'),
                leading: Icon(Icons.delete_forever_rounded,
                    color: GlassColors.of(context).red),
                title: Text('حذف المجلد',
                    style: TextStyle(color: GlassColors.of(context).red)),
                onTap: () => Navigator.pop(c, 'delete'),
              ),
            ],
          ),
        ),
      );
    }
    if (!mounted) return;
    switch (choice) {
      case 'open':
        _openFolder(f);
      case 'share':
        await _share(f);
      case 'delete':
        await _deleteFolder(f);
    }
  }

  String _countLabel(XrayPatientNode f) =>
      '${f.images} صورة${f.bytes > 0 ? ' · ${humanBytesAr(f.bytes)}' : ''}';

  // ── البناء ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final cfg = ref.watch(appConfigProvider);
    ref.watch(xrayVersionProvider);
    final src = _source(cfg);
    final desktop = isDesktopUi(context);
    if (_view == XrayView.grid && desktop && !_viewTouched) {
      // المكتبُ يبدأ بقائمة التفاصيل (كما في ويندوز)، والهاتفُ بالمصغّرات.
      _view = XrayView.list;
      _viewTouched = true;
    }
    final clinic = _clinic;
    final patient = _patient;

    Widget level;
    if (clinic == null) {
      final clinics = _sortedClinics(src.clinics());
      // (م355/ج — حارسُ التوافق مع الإعدادات زال مع تقاعد معرض الإعدادات؛
      //  الجدولُ هو المصدرُ الوحيد.)
      level = clinics.isEmpty
          ? _empty(_query.isEmpty
              ? 'لا صورَ أشعةٍ في هذا الحساب بعد.'
              : 'لا نتائجَ لـ«$_query».')
          : Expanded(
              child: _view == XrayView.grid
                  ? _clinicGrid(clinics, desktop)
                  : _clinicList(clinics, desktop),
            );
    } else if (patient == null) {
      final page = src.patients(
        clinic.clinicId,
        sort: _sort,
        query: _query,
        limit: _patientLimit,
      );
      level = page.items.isEmpty
          ? _empty(_query.isEmpty ? 'لا مجلداتَ في هذه العيادة.' : 'لا نتائجَ لـ«$_query».')
          : Expanded(
              child: _view == XrayView.grid
                  ? _folderGrid(page, desktop)
                  : _folderList(page, desktop),
            );
    } else {
      final page = src.items(clinic.clinicId, patient.pk, limit: _itemLimit);
      level = page.items.isEmpty
          ? _empty('المجلد فارغ.')
          : Expanded(
              child: _view == XrayView.grid
                  ? _itemGrid(patient, page, desktop)
                  : _itemList(patient, page, desktop),
            );
    }

    final body = Column(
      children: [
        _topBar(desktop),
        _storageBar(),
        level,
      ],
    );
    // الرجوعُ مستوىً واحداً: يُلتقط زرُّ النظام ما دام هناك مستوىً أعلى.
    final scoped = PopScope(
      canPop: _clinic == null && _selected.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _backOneLevel();
      },
      child: body,
    );
    if (widget.embedded) {
      return Material(color: GlassColors.of(context).surface, child: scoped);
    }
    return Scaffold(
      backgroundColor: GlassColors.of(context).surface,
      body: SafeArea(child: scoped),
    );
  }

  /// زرٌّ مدمجٌ لشريط الأدوات — أصغرُ من الافتراضي كي تتّسع الأزرارُ الستّة
  /// بجوار اسم المريض على الهاتف بلا قصّ (بلاغ المالك).
  Widget _iconBtn({
    required Key key,
    required String tooltip,
    required Widget icon,
    VoidCallback? onPressed,
  }) {
    return IconButton(
      key: key,
      tooltip: tooltip,
      icon: icon,
      iconSize: 20,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      onPressed: onPressed,
    );
  }

  Widget _topBar(bool desktop) {
    final clinic = _clinic;
    final patient = _patient;
    final atRoot = clinic == null;
    final inFolder = patient != null;
    final canSearch = !inFolder;
    // (داخل مجلدِ مريضٍ ⇒ العيادةُ معلومةٌ دائماً — `?.` إرضاءً للمحلّل.)
    final crumb = inFolder ? (clinic?.title ?? '') : (atRoot ? null : 'صور الأشعة');
    final title = inFolder ? patient.title : (atRoot ? 'صور الأشعة' : clinic.title);
    final subtitle = inFolder
        ? _countLabel(patient)
        : (atRoot ? null : clinic.countLabel);
    return Container(
      key: const Key('xe-topbar'),
      padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
      decoration: BoxDecoration(
        color: GlassColors.active(context) ? GlassColors.of(context).surface : Colors.white,
        border: Border(bottom: BorderSide(color: GlassColors.of(context).line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              // `arrow_back` تنعكس في RTL فتشير إلى اليمين (اتجاهُ الرجوع).
              _iconBtn(
                key: const Key('xe-back'),
                tooltip: !atRoot ? 'رجوع مستوى' : (widget.embedded ? 'إغلاق' : 'رجوع'),
                icon: Icon(
                  atRoot && widget.embedded
                      ? Icons.close_rounded
                      : Icons.arrow_back_rounded,
                ),
                onPressed: () {
                  if (!atRoot) {
                    _backOneLevel();
                  } else {
                    Navigator.of(context).maybePop();
                  }
                },
              ),
              Expanded(
                child: _searching && canSearch
                    ? TextField(
                        key: const Key('xe-search'),
                        controller: _searchCtl,
                        autofocus: true,
                        decoration: InputDecoration(
                          hintText: atRoot
                              ? 'ابحث باسم العيادة…'
                              : 'ابحث باسم المريض أو هاتفه…',
                          isDense: true,
                          border: InputBorder.none,
                        ),
                        style: const TextStyle(fontSize: 13.5),
                        onChanged: (v) => setState(() {
                          _query = v;
                          _patientLimit = kXrayPageSize;
                        }),
                      )
                    : Row(
                        children: [
                          if (crumb != null) ...[
                            Flexible(
                              flex: 0,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 110),
                                child: Text(
                                  crumb,
                                  key: const Key('xe-crumb'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 11, color: GlassColors.of(context).mut),
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 2),
                              child: Icon(Icons.chevron_left_rounded,
                                  size: 14, color: GlassColors.of(context).mut),
                            ),
                          ],
                          Flexible(
                            child: Text(
                              title,
                              key: const Key('xe-title'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: atRoot ? 15.5 : 14,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
              if (canSearch)
                _iconBtn(
                  key: const Key('xe-search-toggle'),
                  tooltip: 'بحث',
                  icon: Icon(_searching ? Icons.search_off_rounded : Icons.search_rounded),
                  onPressed: () => setState(() {
                    _searching = !_searching;
                    if (!_searching) {
                      _searchCtl.clear();
                      _query = '';
                      _patientLimit = kXrayPageSize;
                    }
                  }),
                ),
              PopupMenuButton<XraySort>(
                key: const Key('xe-sort'),
                tooltip: 'ترتيب',
                icon: const Icon(Icons.sort_rounded, size: 20),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                initialValue: _sort,
                onSelected: (s) => setState(() {
                  _sort = s;
                  _patientLimit = kXrayPageSize;
                }),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: XraySort.newest, child: Text('الأحدث')),
                  PopupMenuItem(value: XraySort.name, child: Text('الاسم')),
                  PopupMenuItem(value: XraySort.size, child: Text('الحجم')),
                  PopupMenuItem(value: XraySort.count, child: Text('عدد الصور')),
                ],
              ),
              _iconBtn(
                key: const Key('xe-view-toggle'),
                tooltip: _view == XrayView.grid ? 'عرض قائمة' : 'عرض مصغّرات',
                icon: Icon(_view == XrayView.grid
                    ? Icons.view_list_rounded
                    : Icons.grid_view_rounded),
                onPressed: () => setState(() {
                  _viewTouched = true;
                  _view = _view == XrayView.grid ? XrayView.list : XrayView.grid;
                }),
              ),
              if (inFolder) ...[
                _iconBtn(
                  key: const Key('xe-share-zip'),
                  tooltip: 'مشاركة الصور (zip أو متعددة)',
                  icon: _busy
                      ? const SizedBox(
                          width: 16, height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.ios_share_rounded),
                  onPressed: _busy ? null : () => _share(patient),
                ),
                _iconBtn(
                  key: const Key('xe-delete-folder'),
                  tooltip: 'حذف المجلد كاملاً',
                  icon: Icon(Icons.delete_forever_rounded, color: GlassColors.of(context).red),
                  onPressed: () => _deleteFolder(patient),
                ),
              ],
            ],
          ),
          // عدُّ الصور وحجمُها سطرٌ ثانٍ صغير، لا يزاحم الاسمَ في السطر الأوّل.
          if (subtitle != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 40, bottom: 2),
              child: Text(
                subtitle,
                key: const Key('xe-subtitle'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: GlassColors.of(context).mut),
              ),
            ),
          if (inFolder && _selected.isNotEmpty) _selectionBar(patient),
        ],
      ),
    );
  }

  Widget _selectionBar(XrayPatientNode patient) {
    return Container(
      key: const Key('xe-selection-bar'),
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: GlassColors.of(context).red.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Flexible(
            child: Text('${_selected.length} محددة',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w800, color: GlassColors.of(context).red)),
          ),
          const SizedBox(width: 4),
          TextButton(
            key: const Key('xe-select-all'),
            style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact, textStyle: const TextStyle(fontSize: 12)),
            onPressed: () {
              // «الكل» = كلُّ صور المجلد (استعلامٌ كامل)، لا الصفحةَ الظاهرةَ وحدَها.
              final all = _source(ref.read(appConfigProvider))
                  .allItems(patient.clinicId, patient.pk);
              setState(() {
                _selected
                  ..clear()
                  ..addAll(all.map((i) => i.key));
              });
            },
            child: const Text('الكل'),
          ),
          _iconBtn(
            key: const Key('xe-share-selected'),
            tooltip: 'مشاركة المحدد',
            icon: const Icon(Icons.ios_share_rounded),
            onPressed: _busy ? null : () => _shareSelected(patient),
          ),
          _iconBtn(
            key: const Key('xe-delete-selected'),
            tooltip: 'حذف المحدد',
            icon: Icon(Icons.delete_outline_rounded, color: GlassColors.of(context).red),
            onPressed: () => _deleteItems(patient, _selected.toList()),
          ),
          _iconBtn(
            key: const Key('xe-selection-clear'),
            tooltip: 'إلغاء التحديد',
            icon: const Icon(Icons.close_rounded, size: 18),
            onPressed: () => setState(_selected.clear),
          ),
        ],
      ),
    );
  }

  Future<void> _shareSelected(XrayPatientNode patient) {
    final all = _source(ref.read(appConfigProvider))
        .allItems(patient.clinicId, patient.pk);
    return _share(patient, only: [
      for (final i in all)
        if (_selected.contains(i.key)) i,
    ]);
  }

  /// شريطُ المساحة: المستخدم من الحصة والمتبقّي — يتحدّث مع كلِّ حذف.
  Widget _storageBar() {
    final meter = ref.read(storageMeterProvider);
    final used = meter.usedBytes;
    final quota = meter.quotaBytes;
    final ratio = meter.ratio;
    final color = switch (meter.level) {
      StorageLevel.full || StorageLevel.warn90 => GlassColors.of(context).red,
      StorageLevel.warn80 => GlassColors.active(context)
          ? GlassColors.of(context).orange : const Color(0xFFD97706),
      StorageLevel.ok => GlassColors.active(context)
          ? GlassColors.of(context).brandIcon : GlassColors.of(context).brand600,
    };
    return Container(
      key: const Key('xe-storage-bar'),
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
      color: GlassColors.active(context) ? GlassColors.of(context).surface : Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.sd_storage_rounded, size: 15, color: GlassColors.of(context).mut),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'المستخدم ${humanBytesAr(used)} من ${humanBytesAr(quota)}',
                  key: const Key('xe-storage-used'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  'المتبقّي ${humanBytesAr((quota - used).clamp(0, quota))}',
                  key: const Key('xe-storage-remaining'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: color, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: ratio,
              minHeight: 7,
              backgroundColor: GlassColors.of(context).line,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _empty(String msg) => Expanded(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.folder_off_rounded, size: 56, color: GlassColors.of(context).line),
              const SizedBox(height: 10),
              Text(msg, key: const Key('xe-empty'), style: TextStyle(color: GlassColors.of(context).mut)),
            ],
          ),
        ),
      );

  /// بلاطةُ «المزيد»: تُبنى فقط حين تصل إلى مدى الرؤية (بناءٌ كسول) فتطلب
  /// الصفحةَ التالية بعد الإطار — وتُنقر أيضاً. هذا هو «حمّل ما أفتحه فقط».
  Widget _moreTile(Key key, VoidCallback grow, {bool row = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) grow();
    });
    final child = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text('تحميل المزيد…',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: GlassColors.of(context).mut)),
        ),
      ],
    );
    return InkWell(
      key: key,
      onTap: grow,
      child: Container(
        alignment: Alignment.center,
        padding: EdgeInsets.symmetric(vertical: row ? 10 : 0),
        child: child,
      ),
    );
  }

  // ── المصغّرات بثلاث حالات (كما في قسم الأشعة): صورة / سبينر / فشل ──────

  /// بايتاتُ المصغّرة إن كانت محليةً؛ وإلا تُطلب من R2 (خلفياً) وتعود `null`.
  /// تُنادى من البلاطات **المبنيّة** وحدَها ⇒ الطلباتُ تتبع ما على الشاشة.
  Uint8List? _thumbOrRequest(String key) {
    final store = ref.read(xrayStoreProvider);
    final bytes = store.thumbnailBytes(key);
    if (bytes != null) return bytes;
    final restorer = ref.read(xrayThumbRestorerProvider);
    if (restorer != null) {
      restorer.request(key, online: ref.read(syncContextProvider).isOnline());
    }
    return null;
  }

  /// بلاطةُ مصغّرةٍ تملأ مساحتَها: صورةٌ، أو سبينرُ استرجاع، أو فشلٌ.
  Widget _thumbTile(
    String key, {
    BorderRadius? radius,
    double tileLogicalSize = 140,
  }) {
    final bytes = _thumbOrRequest(key);
    if (bytes != null) {
      final cacheW = (tileLogicalSize * MediaQuery.devicePixelRatioOf(context))
          .round()
          .clamp(96, 512);
      return ClipRRect(
        borderRadius: radius ?? BorderRadius.zero,
        child: Image.memory(
          bytes,
          key: Key('xe-thumb-$key'),
          fit: BoxFit.cover,
          cacheWidth: cacheW,
          gaplessPlayback: true,
        ),
      );
    }
    final restorer = ref.read(xrayThumbRestorerProvider);
    final failed = restorer == null || restorer.isFailed(key);
    if (failed) {
      return Container(
        key: Key('xe-thumb-failed-$key'),
        decoration: BoxDecoration(
          color: const Color.fromRGBO(239, 68, 68, .08),
          borderRadius: radius,
        ),
        alignment: Alignment.center,
        child: const Icon(Icons.broken_image_outlined,
            size: 22, color: Color.fromRGBO(239, 68, 68, .55)),
      );
    }
    return Container(
      key: Key('xe-thumb-loading-$key'),
      decoration: BoxDecoration(
        color: const Color.fromRGBO(27, 94, 71, .06),
        borderRadius: radius,
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (_, constraints) {
          final w = constraints.maxWidth.isFinite ? constraints.maxWidth : tileLogicalSize;
          final h = constraints.maxHeight.isFinite ? constraints.maxHeight : tileLogicalSize;
          return AppSkeletonGate(
            isLoading: true,
            hasData: false,
            placeholderWidth: w,
            placeholderHeight: h,
            skeletonBuilder: (_) => AppSkeleton(
              variant: AppSkeletonVariant.mediaTile,
              width: w,
              height: h,
              borderRadius: radius ?? BorderRadius.zero,
            ),
            builder: (_) => const SizedBox.shrink(),
          );
        },
      ),
    );
  }

  // ── المستوى الأوّل: مجلداتُ العيادات (شكلٌ مميّز) ────────────────────────

  /// مجلدٌ بلون العلامة وشارةِ عيادةٍ بيضاء — يُفرَّق بنظرةٍ عن مجلدات المرضى
  /// الذهبية. لا معاينةَ صورٍ (لا شيءَ يُطلب من السحابة هنا).
  Widget _clinicIcon(double size, {bool untagged = false}) {
    final color = untagged ? (GlassColors.active(context) ? GlassColors.of(context).mut : const Color(0xFF6B7C76)) : GlassColors.of(context).brand600;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(Icons.folder_rounded, size: size, color: color),
          Positioned(
            bottom: size * .2,
            child: Container(
              width: size * .42,
              height: size * .42,
              decoration: BoxDecoration(
                color: GlassColors.active(context) ? GlassColors.of(context).surface2 : Colors.white,
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: Icon(
                untagged ? Icons.help_outline_rounded : Icons.local_hospital_rounded,
                size: size * .28,
                color: GlassColors.active(context)
                    ? (untagged ? GlassColors.of(context).mut : GlassColors.of(context).brandIcon)
                    : color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _clinicTap(XrayClinicNode c, Widget child) => InkWell(
        key: Key('xe-clinic-${c.widgetKey}'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => _openClinic(c),
        child: child,
      );

  Widget _clinicGrid(List<XrayClinicNode> all, bool desktop) {
    return GridView.builder(
      key: const Key('xe-clinic-grid'),
      padding: const EdgeInsets.all(12),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: desktop ? 190 : 150,
        mainAxisExtent: desktop ? 176 : 158,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: all.length,
      itemBuilder: (_, i) {
        final c = all[i];
        return _clinicTap(
          c,
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: GlassColors.of(context).brand600.withValues(alpha: .04),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: GlassColors.of(context).brand600.withValues(alpha: .35)),
            ),
            child: Column(
              children: [
                _clinicIcon(desktop ? 76 : 64, untagged: c.untagged),
                const SizedBox(height: 6),
                Text(
                  c.title,
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, height: 1.25),
                ),
                const SizedBox(height: 2),
                Text(
                  c.countLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10.5, color: GlassColors.of(context).mut),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _clinicList(List<XrayClinicNode> all, bool desktop) {
    return Column(
      children: [
        Container(
          key: const Key('xe-clinic-header'),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          color: GlassColors.of(context).surface2,
          child: Row(
            children: [
              Expanded(flex: 5, child: Text('العيادة', style: _hdr)),
              Expanded(flex: 2, child: Text('المرضى', style: _hdr)),
              Expanded(flex: 2, child: Text('الصور', style: _hdr)),
              if (desktop) Expanded(flex: 3, child: Text('آخر تعديل', style: _hdr)),
            ],
          ),
        ),
        Expanded(
          child: ListView.separated(
            key: const Key('xe-clinic-list'),
            itemCount: all.length,
            separatorBuilder: (_, _) => Divider(height: 1, color: GlassColors.of(context).line),
            itemBuilder: (_, i) {
              final c = all[i];
              return _clinicTap(
                c,
                Container(
                  color: GlassColors.active(context) ? GlassColors.of(context).surface : Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 5,
                        child: Row(
                          children: [
                            _clinicIcon(30, untagged: c.untagged),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(c.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                            ),
                          ],
                        ),
                      ),
                      Expanded(flex: 2, child: Text('${c.patients}', style: _cell)),
                      Expanded(flex: 2, child: Text('${c.images}', style: _cell)),
                      if (desktop)
                        Expanded(flex: 3, child: Text(xrayDateLabel(c.latestTs), style: _cell)),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // ── المستوى الثاني: مجلداتُ المرضى داخل العيادة ──────────────────────────

  /// أيقونةُ مجلد المريض مع معاينةِ أحدثِ صورةٍ **من المخبأ المحلي فقط** —
  /// لا طلبَ من السحابة لأيقونات المجلدات (م354).
  Widget _folderIcon(XrayPatientNode f, double size) {
    final thumb = ref.read(xrayStoreProvider).localThumbnailBytes(f.latestKey);
    final cacheW =
        ((size * .52) * MediaQuery.devicePixelRatioOf(context)).round().clamp(96, 512);
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(Icons.folder_rounded, size: size, color: GlassColors.of(context).goldDark.withValues(alpha: .9)),
          if (thumb != null)
            Positioned(
              bottom: size * .17,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: Image.memory(
                  thumb,
                  width: size * .52,
                  height: size * .36,
                  fit: BoxFit.cover,
                  cacheWidth: cacheW,
                  gaplessPlayback: true,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _folderTap({
    required XrayPatientNode f,
    required Widget child,
    required bool desktop,
  }) {
    return GestureDetector(
      onSecondaryTapDown: desktop ? (d) => _folderMenu(f, at: d.globalPosition) : null,
      child: InkWell(
        key: Key('xe-folder-${f.pk}'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => _openFolder(f),
        onLongPress: () => _folderMenu(f),
        child: child,
      ),
    );
  }

  Widget _folderGrid(XrayPage<XrayPatientNode> page, bool desktop) {
    final all = page.items;
    return GridView.builder(
      key: const Key('xe-grid'),
      padding: const EdgeInsets.all(12),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: desktop ? 170 : 130,
        mainAxisExtent: desktop ? 168 : 150,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: all.length + (page.hasMore ? 1 : 0),
      itemBuilder: (_, i) {
        if (i >= all.length) {
          return _moreTile(const Key('xe-more-patients'), () => _growPatients(all.length));
        }
        final f = all[i];
        return _folderTap(
          f: f,
          desktop: desktop,
          child: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: GlassColors.active(context) ? GlassColors.of(context).surface : Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: GlassColors.of(context).line),
            ),
            child: Column(
              children: [
                _folderIcon(f, desktop ? 72 : 60),
                const SizedBox(height: 6),
                Text(
                  f.title,
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, height: 1.25),
                ),
                const SizedBox(height: 2),
                Text(
                  _countLabel(f),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10.5, color: GlassColors.of(context).mut),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _folderList(XrayPage<XrayPatientNode> page, bool desktop) {
    final all = page.items;
    Widget header() => Container(
          key: const Key('xe-list-header'),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          color: GlassColors.of(context).surface2,
          child: Row(
            children: [
              Expanded(flex: 5, child: Text('الاسم', style: _hdr)),
              Expanded(flex: 2, child: Text('الصور', style: _hdr)),
              Expanded(flex: 2, child: Text('الحجم', style: _hdr)),
              if (desktop) Expanded(flex: 3, child: Text('آخر تعديل', style: _hdr)),
              const SizedBox(width: 40),
            ],
          ),
        );
    return Column(
      children: [
        header(),
        Expanded(
          child: ListView.separated(
            key: const Key('xe-list'),
            itemCount: all.length + (page.hasMore ? 1 : 0),
            separatorBuilder: (_, _) => Divider(height: 1, color: GlassColors.of(context).line),
            itemBuilder: (_, i) {
              if (i >= all.length) {
                return _moreTile(const Key('xe-more-patients'),
                    () => _growPatients(all.length), row: true);
              }
              final f = all[i];
              return _folderTap(
                f: f,
                desktop: desktop,
                child: Container(
                  color: GlassColors.active(context) ? GlassColors.of(context).surface : Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 5,
                        child: Row(
                          children: [
                            _folderIcon(f, 28),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(f.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                                  Text(f.subtitle,
                                      style: TextStyle(fontSize: 10.5, color: GlassColors.of(context).mut)),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(flex: 2, child: Text('${f.images}', style: _cell)),
                      Expanded(
                        flex: 2,
                        child: Text(
                          f.bytes > 0 ? humanBytesAr(f.bytes) : 'تقديري',
                          style: _cell,
                        ),
                      ),
                      if (desktop)
                        Expanded(flex: 3, child: Text(xrayDateLabel(f.latestTs), style: _cell)),
                      SizedBox(
                        width: 40,
                        child: _iconBtn(
                          key: Key('xe-folder-menu-${f.pk}'),
                          tooltip: 'خيارات',
                          icon: const Icon(Icons.more_vert_rounded, size: 18),
                          onPressed: () => _folderMenu(f),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // ── المستوى الثالث: صورُ المريض ──────────────────────────────────────────

  void _onItemTap(XrayPatientNode f, List<XrayItem> items, int index) {
    final k = items[index].key;
    if (_selected.isNotEmpty) {
      setState(() {
        if (!_selected.remove(k)) _selected.add(k);
      });
    } else {
      _openViewer(f, items, index);
    }
  }

  String _itemCaption(XrayItem it) {
    final d = xrayDateLabel(it.createdAt).split(' ').first;
    return it.bytes > 0 ? '$d · ${humanBytesAr(it.bytes)}' : d;
  }

  Widget _itemGrid(XrayPatientNode f, XrayPage<XrayItem> page, bool desktop) {
    final items = page.items;
    return GridView.builder(
      key: const Key('xe-items-grid'),
      padding: const EdgeInsets.all(12),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: desktop ? 180 : 130,
        mainAxisExtent: desktop ? 186 : 160,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: items.length + (page.hasMore ? 1 : 0),
      itemBuilder: (_, i) {
        if (i >= items.length) {
          return _moreTile(const Key('xe-more-items'), () => _growItems(items.length));
        }
        final it = items[i];
        final sel = _selected.contains(it.key);
        return InkWell(
          key: Key('xe-item-${it.key}'),
          borderRadius: BorderRadius.circular(12),
          onTap: () => _onItemTap(f, items, i),
          onLongPress: () => setState(() => _selected.add(it.key)),
          child: Container(
            decoration: BoxDecoration(
              color: GlassColors.active(context) ? GlassColors.of(context).surface : Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: sel ? GlassColors.of(context).red : GlassColors.of(context).line, width: sel ? 2 : 1),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      _thumbTile(
                        it.key,
                        radius: const BorderRadius.vertical(top: Radius.circular(11)),
                        tileLogicalSize: desktop ? 180 : 130,
                      ),
                      if (_selected.isNotEmpty)
                        Positioned(
                          top: 6,
                          right: 6,
                          child: Icon(
                            sel ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                            color: sel ? GlassColors.of(context).red : Colors.white,
                            size: 22,
                          ),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(it.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                      Text(
                        _itemCaption(it),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 10.5, color: GlassColors.of(context).mut),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _itemList(XrayPatientNode f, XrayPage<XrayItem> page, bool desktop) {
    final items = page.items;
    return Column(
      children: [
        Container(
          key: const Key('xe-items-header'),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          color: GlassColors.of(context).surface2,
          child: Row(
            children: [
              const SizedBox(width: 36),
              Expanded(flex: 5, child: Text('الاسم', style: _hdr)),
              Expanded(flex: 3, child: Text('التاريخ', style: _hdr)),
              if (desktop) Expanded(flex: 3, child: Text('العيادة', style: _hdr)),
              Expanded(flex: 2, child: Text('الحجم', style: _hdr)),
              const SizedBox(width: 36),
            ],
          ),
        ),
        Expanded(
          child: ListView.separated(
            key: const Key('xe-items-list'),
            itemCount: items.length + (page.hasMore ? 1 : 0),
            separatorBuilder: (_, _) => Divider(height: 1, color: GlassColors.of(context).line),
            itemBuilder: (_, i) {
              if (i >= items.length) {
                return _moreTile(const Key('xe-more-items'),
                    () => _growItems(items.length), row: true);
              }
              final it = items[i];
              final sel = _selected.contains(it.key);
              return InkWell(
                key: Key('xe-item-${it.key}'),
                onTap: () => _onItemTap(f, items, i),
                onLongPress: () => setState(() => _selected.add(it.key)),
                child: Container(
                  color: sel
                      ? GlassColors.of(context).red.withValues(alpha: .06)
                      : (GlassColors.active(context) ? GlassColors.of(context).surface : Colors.white),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 30,
                        height: 30,
                        child: _selected.isNotEmpty
                            ? Checkbox(
                                value: sel,
                                onChanged: (_) => _onItemTap(f, items, i),
                              )
                            : _thumbTile(
                                it.key,
                                radius: BorderRadius.circular(4),
                                tileLogicalSize: 30,
                              ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        flex: 5,
                        child: Text(it.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                      ),
                      Expanded(flex: 3, child: Text(xrayDateLabel(it.createdAt), style: _cell)),
                      if (desktop)
                        Expanded(flex: 3, child: Text(it.clinic.isEmpty ? '—' : it.clinic, style: _cell)),
                      Expanded(
                        flex: 2,
                        child: Text(it.bytes > 0 ? humanBytesAr(it.bytes) : 'تقديري', style: _cell),
                      ),
                      SizedBox(
                        width: 36,
                        child: _iconBtn(
                          key: Key('xe-item-delete-${it.key}'),
                          tooltip: 'حذف الصورة',
                          icon: Icon(Icons.delete_outline_rounded, size: 18, color: GlassColors.of(context).red),
                          onPressed: () => _deleteItems(f, [it.key]),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  static final _classicHdr = TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: BrandColors.mut);
  TextStyle get _hdr => GlassColors.active(context)
      ? _classicHdr.copyWith(color: GlassColors.of(context).mut)
      : _classicHdr;
  TextStyle get _cell => TextStyle(fontSize: 12, color: GlassColors.active(context) ? GlassColors.of(context).mut : const Color(0xFF3B4A45));
}
