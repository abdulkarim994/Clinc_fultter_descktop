/// م352/م353 — **مستكشفُ صور الأشعة — كلُّ صور الحساب بضغطةٍ واحدة**
///
/// ## بلاغُ المالك (2026-09-04)
///
/// «الدخولُ على كامل صور الأشعة لهذا الحساب: عند الضغط تفتح شاشةٌ فيها مجلداتٌ
/// أنيقةٌ ومرتّبة (المجلد باسم ملف المريض) شبيهةٌ بويندوز 11 … قائمةٌ أو
/// مصغّرات (زرُّ تغيير العرض) + القائمةُ تعطي تفاصيلَ مثل الويندوز تماماً …
/// إمكانيةُ الحذف الحقيقيّ من داخل النافذة مع شريطٍ يوضّح المساحة المستخدمة
/// والمتبقية … حذفُ المجلد كاملاً أو مشاركتُه zip … على الكمبيوتر والهاتف».
///
/// وبعد أوّل تجربةٍ حيّة (م353): «السهمُ لازم يتّجه لليمين · الأزرارُ والخطُّ
/// أصغر كي لا يُقطع الاسم · الصورُ تتحمّل بمجرد دخول المجلد (كانت مكسورةً حتى
/// يُفتح قسمُ أشعة المريض) · مشاركةٌ متعددة كالمعرض لا zip فقط · زرُّ الرجوع
/// يعود مستوىً واحداً».
///
/// ## التصميم
///
/// * **ودجةٌ واحدةٌ للمنصّتين**: الهاتفُ يفتحها شاشةً كاملة، والمكتبُ نافذةً
///   واسعة فوق الصدفة ([openXrayExplorer]). الفرقُ في الاستضافة والتفاصيل
///   (قائمةُ زرٍّ أيمن على المكتب، ورقةٌ سفلية على الهاتف)، لا في المنطق.
/// * الحقيقةُ من `appConfigProvider` (يُعاد البناءُ مع كلِّ نبضةِ إعدادات
///   أو أشعة) عبر [buildXrayFolders] — لا حالةَ مكرَّرة.
/// * **المصغّراتُ الغائبةُ محلياً تُسترجع من R2** بنفس آلية قسم الأشعة
///   (`XrayThumbRestorer`): سبينرٌ ← صورةٌ، وتُطلب كلُّها فورَ دخول المجلد.
/// * الحذفُ بالدلالة الكاملة المشتركة ([applyXrayDeletes]) خلف تأكيدٍ صريحٍ
///   وبوابةِ صلاحية `records.delete` — لا نافذةَ تراجعٍ هنا: المستكشفُ مكانُ
///   الحذف المتعمَّد لا العرَضيّ.
/// * المشاركةُ بخيارَين: **zip واحد** أو **صورٌ متعددة** (كالمعرض) — الهاتفُ
///   يشارك، والمكتبُ يحفظ حيث يختار (zip أو مجلد). النسخُ الكاملةُ الغائبةُ
///   تُجلب من R2 قبل المشاركة، ولا تُستبدل بالمصغّرة إلا حين يتعذّر الجلب.
/// * زرُّ الرجوع (النظام) يعود مستوىً واحداً: تحديدٌ ← مجلدٌ ← الجذر ← خروج.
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
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../desktop/desktop_gate.dart' show isDesktopUi;
import '../staff/staff_gate.dart' show gateStaff;
import 'storage_meter.dart' show StorageLevel, humanBytesAr;
import 'xray_delete.dart' show applyXrayDeletes;
import 'xray_explorer_model.dart';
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
  String? _openBucket; // null = جذرُ المجلدات
  final Set<String> _selected = {};
  bool _busy = false;
  bool _searching = false;
  final _searchCtl = TextEditingController();

  @override
  void dispose() {
    _searchCtl.dispose();
    super.dispose();
  }

  // ── البيانات ─────────────────────────────────────────────────────────────

  List<XrayFolder> _folders() {
    final cfg = ref.watch(appConfigProvider);
    ref.watch(xrayVersionProvider);
    final meter = ref.read(storageMeterProvider);
    return sortFolders(
      searchFolders(buildXrayFolders(cfg, meter.sizeOf), _query),
      _sort,
    );
  }

  XrayFolder? _current(List<XrayFolder> all) {
    final b = _openBucket;
    if (b == null) return null;
    for (final f in all) {
      if (f.bucket == b) return f;
    }
    return null;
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

  /// م353 — فتحُ مجلدٍ يطلب فوراً استرجاعَ كلِّ مصغّراته الغائبة (لا انتظارَ
  /// بناءِ كلِّ بلاطةٍ على حدة، ولا الذهابَ إلى ملف المريض أوّلاً).
  void _openFolder(XrayFolder f) {
    setState(() {
      _openBucket = f.bucket;
      _selected.clear();
    });
    _prefetchThumbs(f);
  }

  void _prefetchThumbs(XrayFolder f) {
    final store = ref.read(xrayStoreProvider);
    final restorer = ref.read(xrayThumbRestorerProvider);
    if (restorer == null) return;
    final online = ref.read(syncContextProvider).isOnline();
    for (final it in f.items) {
      if (store.thumbnailBytes(it.key) == null) {
        restorer.request(it.key, online: online);
      }
    }
  }

  /// زرُّ الرجوع (النظام/الإيماءة) يعود **مستوىً واحداً**: تحديدٌ ← مجلدٌ ←
  /// الجذر ← خروجٌ من الشاشة (كان يُغلق المستكشفَ كلَّه من داخل المجلد).
  void _backOneLevel() {
    setState(() {
      if (_selected.isNotEmpty) {
        _selected.clear();
      } else {
        _openBucket = null;
      }
    });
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
            style: FilledButton.styleFrom(backgroundColor: BrandColors.red),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('حذف نهائي'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _deleteItems(XrayFolder f, List<String> keys) async {
    if (keys.isEmpty) return;
    if (!gateStaff(context, 'records.delete')) return;
    final n = keys.length;
    if (!await _confirm(
      n == 1 ? 'حذف الصورة نهائياً؟' : 'حذف $n صور نهائياً؟',
      'تُحذف من هذا الجهاز ومن السحابة ومن كل الأجهزة، ولا يمكن التراجع.\n'
      'المجلد: ${f.title}',
    )) {
      return;
    }
    if (!mounted) return;
    _applyDelete(f, keys);
    setState(() => _selected.clear());
    _toast(n == 1 ? 'حُذفت الصورة' : 'حُذفت $n صور');
  }

  Future<void> _deleteFolder(XrayFolder f) async {
    if (!gateStaff(context, 'records.delete')) return;
    if (!await _confirm(
      'حذف مجلد «${f.title}» كاملاً؟',
      'تُحذف ${f.count} صورة نهائياً من هذا الجهاز ومن السحابة ومن كل '
      'الأجهزة — ولا يمكن التراجع. ملفُّ المريض نفسُه لا يُمسّ.',
    )) {
      return;
    }
    if (!mounted) return;
    _applyDelete(f, [for (final i in f.items) i.key]);
    setState(() {
      _selected.clear();
      if (_openBucket == f.bucket) _openBucket = null;
    });
    _toast('حُذف المجلد «${f.title}» (${f.count} صورة)');
  }

  void _applyDelete(XrayFolder f, List<String> keys) {
    applyXrayDeletes(
      repos: ref.read(reposProvider),
      store: ref.read(xrayStoreProvider),
      db: ref.read(localDbProvider),
      meter: ref.read(storageMeterProvider),
      syncCtx: ref.read(syncContextProvider),
      queue: ref.read(xrayUploadQueueProvider),
      targets: [
        for (final k in keys)
          (key: k, patient: f.name, phone: f.phone.isEmpty ? null : f.phone),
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
          if (b != null && b.isNotEmpty) store.writeFileBytes(it.key, b);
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

  Future<void> _share(XrayFolder f, {List<String>? only}) async {
    if (_busy) return;
    if (!gateStaff(context, 'xrays.manage')) return;
    final items = only == null
        ? f.items
        : [for (final i in f.items) if (only.contains(i.key)) i];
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
        final name = xrayZipFileName(f);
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
      _toast('تعذّرت المشاركة: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ── العارض ───────────────────────────────────────────────────────────────

  void _openViewer(XrayFolder f, int index) {
    final store = ref.read(xrayStoreProvider);
    final cfg = ref.read(appConfigProvider);
    final keys = [for (final i in f.items) i.key];
    XrayItem? itemOf(String k) {
      for (final i in f.items) {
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

  Future<void> _folderMenu(XrayFolder f, {Offset? at}) async {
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
        items: const [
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
            child: Text('حذف المجلد', style: TextStyle(color: BrandColors.red)),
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
                leading: const Icon(Icons.delete_forever_rounded,
                    color: BrandColors.red),
                title: const Text('حذف المجلد',
                    style: TextStyle(color: BrandColors.red)),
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

  String _countLabel(XrayFolder f) =>
      '${f.count} صورة${f.bytes > 0 ? ' · ${humanBytesAr(f.bytes)}' : ''}';

  // ── البناء ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final all = _folders();
    final cur = _current(all);
    final desktop = isDesktopUi(context);
    if (_view == XrayView.grid && desktop && !_viewTouched) {
      // المكتبُ يبدأ بقائمة التفاصيل (كما في ويندوز)، والهاتفُ بالمصغّرات.
      _view = XrayView.list;
      _viewTouched = true;
    }
    final body = Column(
      children: [
        _topBar(cur, desktop),
        _storageBar(),
        if (cur == null) ...[
          if (all.isEmpty)
            _empty(
              _query.isEmpty
                  ? 'لا صورَ أشعةٍ في هذا الحساب بعد.'
                  : 'لا نتائجَ لـ«$_query».',
            )
          else
            Expanded(
              child: _view == XrayView.grid
                  ? _folderGrid(all, desktop)
                  : _folderList(all, desktop),
            ),
        ] else ...[
          if (cur.items.isEmpty)
            _empty('المجلد فارغ.')
          else
            Expanded(
              child: _view == XrayView.grid
                  ? _itemGrid(cur, desktop)
                  : _itemList(cur, desktop),
            ),
        ],
      ],
    );
    // م353 — الرجوعُ مستوىً واحداً: يُلتقط زرُّ النظام ما دام هناك مستوىً أعلى.
    final scoped = PopScope(
      canPop: _openBucket == null && _selected.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _backOneLevel();
      },
      child: body,
    );
    if (widget.embedded) {
      return Material(color: BrandColors.surface, child: scoped);
    }
    return Scaffold(
      backgroundColor: BrandColors.surface,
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

  Widget _topBar(XrayFolder? cur, bool desktop) {
    final inFolder = cur != null;
    return Container(
      key: const Key('xe-topbar'),
      padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(bottom: BorderSide(color: BrandColors.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              // م353 — `arrow_back` تنعكس في RTL فتشير إلى اليمين (اتجاهُ
              // الرجوع في العربية) — كانت `arrow_forward` تشير إلى اليسار.
              _iconBtn(
                key: const Key('xe-back'),
                tooltip: inFolder ? 'المجلدات' : (widget.embedded ? 'إغلاق' : 'رجوع'),
                icon: Icon(
                  !inFolder && widget.embedded
                      ? Icons.close_rounded
                      : Icons.arrow_back_rounded,
                ),
                onPressed: () {
                  if (inFolder) {
                    _backOneLevel();
                  } else {
                    Navigator.of(context).maybePop();
                  }
                },
              ),
              Expanded(
                child: _searching && !inFolder
                    ? TextField(
                        key: const Key('xe-search'),
                        controller: _searchCtl,
                        autofocus: true,
                        decoration: const InputDecoration(
                          hintText: 'ابحث باسم المريض أو هاتفه…',
                          isDense: true,
                          border: InputBorder.none,
                        ),
                        style: const TextStyle(fontSize: 13.5),
                        onChanged: (v) => setState(() => _query = v),
                      )
                    : Row(
                        children: [
                          if (inFolder) ...[
                            Text('صور الأشعة',
                                style: TextStyle(fontSize: 11, color: BrandColors.mut)),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 2),
                              child: Icon(Icons.chevron_left_rounded,
                                  size: 14, color: BrandColors.mut),
                            ),
                          ],
                          Flexible(
                            child: Text(
                              inFolder ? cur.title : 'صور الأشعة',
                              key: const Key('xe-title'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: inFolder ? 14 : 15.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
              if (!inFolder)
                _iconBtn(
                  key: const Key('xe-search-toggle'),
                  tooltip: 'بحث',
                  icon: Icon(_searching ? Icons.search_off_rounded : Icons.search_rounded),
                  onPressed: () => setState(() {
                    _searching = !_searching;
                    if (!_searching) {
                      _searchCtl.clear();
                      _query = '';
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
                onSelected: (s) => setState(() => _sort = s),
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
                  onPressed: _busy ? null : () => _share(cur),
                ),
                _iconBtn(
                  key: const Key('xe-delete-folder'),
                  tooltip: 'حذف المجلد كاملاً',
                  icon: const Icon(Icons.delete_forever_rounded, color: BrandColors.red),
                  onPressed: () => _deleteFolder(cur),
                ),
              ],
            ],
          ),
          // م353 — عدُّ الصور وحجمُها سطرٌ ثانٍ صغير، لا يزاحم الاسمَ في السطر
          // الأوّل (كان يُقصّ الاسمُ إلى «عما…»).
          if (inFolder)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 40, bottom: 2),
              child: Text(
                _countLabel(cur),
                key: const Key('xe-subtitle'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: BrandColors.mut),
              ),
            ),
          if (inFolder && _selected.isNotEmpty)
            Container(
              key: const Key('xe-selection-bar'),
              margin: const EdgeInsets.only(top: 4),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: BrandColors.red.withValues(alpha: .08),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Flexible(
                    child: Text('${_selected.length} محددة',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 12.5, fontWeight: FontWeight.w800, color: BrandColors.red)),
                  ),
                  const SizedBox(width: 4),
                  TextButton(
                    key: const Key('xe-select-all'),
                    style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact, textStyle: const TextStyle(fontSize: 12)),
                    onPressed: () => setState(() {
                      _selected
                        ..clear()
                        ..addAll(cur.items.map((i) => i.key));
                    }),
                    child: const Text('الكل'),
                  ),
                  _iconBtn(
                    key: const Key('xe-share-selected'),
                    tooltip: 'مشاركة المحدد',
                    icon: const Icon(Icons.ios_share_rounded),
                    onPressed: _busy ? null : () => _share(cur, only: _selected.toList()),
                  ),
                  _iconBtn(
                    key: const Key('xe-delete-selected'),
                    tooltip: 'حذف المحدد',
                    icon: const Icon(Icons.delete_outline_rounded, color: BrandColors.red),
                    onPressed: () => _deleteItems(cur, _selected.toList()),
                  ),
                  _iconBtn(
                    key: const Key('xe-selection-clear'),
                    tooltip: 'إلغاء التحديد',
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: () => setState(_selected.clear),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// شريطُ المساحة: المستخدم من الحصة والمتبقّي — يتحدّث مع كلِّ حذف.
  Widget _storageBar() {
    final meter = ref.read(storageMeterProvider);
    final used = meter.usedBytes;
    final quota = meter.quotaBytes;
    final ratio = meter.ratio;
    final color = switch (meter.level) {
      StorageLevel.full || StorageLevel.warn90 => BrandColors.red,
      StorageLevel.warn80 => const Color(0xFFD97706),
      StorageLevel.ok => BrandColors.brand600,
    };
    return Container(
      key: const Key('xe-storage-bar'),
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.sd_storage_rounded, size: 15, color: BrandColors.mut),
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
              backgroundColor: BrandColors.line,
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
              Icon(Icons.folder_off_rounded, size: 56, color: BrandColors.line),
              const SizedBox(height: 10),
              Text(msg, key: const Key('xe-empty'), style: TextStyle(color: BrandColors.mut)),
            ],
          ),
        ),
      );

  // ── المصغّرات بثلاث حالات (كما في قسم الأشعة): صورة / سبينر / فشل ──────

  /// بايتاتُ المصغّرة إن كانت محليةً؛ وإلا تُطلب من R2 (خلفياً) وتعود `null`.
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
  Widget _thumbTile(String key, {BorderRadius? radius}) {
    final bytes = _thumbOrRequest(key);
    if (bytes != null) {
      return ClipRRect(
        borderRadius: radius ?? BorderRadius.zero,
        child: Image.memory(
          bytes,
          key: Key('xe-thumb-$key'),
          fit: BoxFit.cover,
          gaplessPlayback: true,
        ),
      );
    }
    final restorer = ref.read(xrayThumbRestorerProvider);
    final failed = restorer == null || restorer.isFailed(key);
    return Container(
      key: Key(failed ? 'xe-thumb-failed-$key' : 'xe-thumb-loading-$key'),
      decoration: BoxDecoration(
        color: failed
            ? const Color.fromRGBO(239, 68, 68, .08)
            : const Color.fromRGBO(27, 94, 71, .06),
        borderRadius: radius,
      ),
      alignment: Alignment.center,
      child: failed
          ? const Icon(Icons.broken_image_outlined,
              size: 22, color: Color.fromRGBO(239, 68, 68, .55))
          : const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
    );
  }

  // ── المجلدات ─────────────────────────────────────────────────────────────

  Widget _folderIcon(XrayFolder f, double size) {
    final first = f.items.isEmpty ? null : f.items.first.key;
    final thumb = first == null ? null : _thumbOrRequest(first);
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(Icons.folder_rounded, size: size, color: BrandColors.goldDark.withValues(alpha: .9)),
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
                  gaplessPlayback: true,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _folderTap({
    required XrayFolder f,
    required Widget child,
    required bool desktop,
  }) {
    return GestureDetector(
      onSecondaryTapDown: desktop ? (d) => _folderMenu(f, at: d.globalPosition) : null,
      child: InkWell(
        key: Key('xe-folder-${f.bucket}'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => _openFolder(f),
        onLongPress: () => _folderMenu(f),
        child: child,
      ),
    );
  }

  Widget _folderGrid(List<XrayFolder> all, bool desktop) {
    return GridView.builder(
      key: const Key('xe-grid'),
      padding: const EdgeInsets.all(12),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: desktop ? 170 : 130,
        mainAxisExtent: desktop ? 168 : 150,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: all.length,
      itemBuilder: (_, i) {
        final f = all[i];
        return _folderTap(
          f: f,
          desktop: desktop,
          child: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: BrandColors.line),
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
                  style: TextStyle(fontSize: 10.5, color: BrandColors.mut),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _folderList(List<XrayFolder> all, bool desktop) {
    Widget header() => Container(
          key: const Key('xe-list-header'),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          color: BrandColors.surface2,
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
            itemCount: all.length,
            separatorBuilder: (_, _) => Divider(height: 1, color: BrandColors.line),
            itemBuilder: (_, i) {
              final f = all[i];
              return _folderTap(
                f: f,
                desktop: desktop,
                child: Container(
                  color: Colors.white,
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
                                      style: TextStyle(fontSize: 10.5, color: BrandColors.mut)),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(flex: 2, child: Text('${f.count}', style: _cell)),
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
                          key: Key('xe-folder-menu-${f.bucket}'),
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

  // ── الصور داخل مجلد ──────────────────────────────────────────────────────

  void _onItemTap(XrayFolder f, int index) {
    final k = f.items[index].key;
    if (_selected.isNotEmpty) {
      setState(() {
        if (!_selected.remove(k)) _selected.add(k);
      });
    } else {
      _openViewer(f, index);
    }
  }

  String _itemCaption(XrayItem it) {
    final d = xrayDateLabel(it.createdAt).split(' ').first;
    return it.bytes > 0 ? '$d · ${humanBytesAr(it.bytes)}' : d;
  }

  Widget _itemGrid(XrayFolder f, bool desktop) {
    return GridView.builder(
      key: const Key('xe-items-grid'),
      padding: const EdgeInsets.all(12),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: desktop ? 180 : 130,
        mainAxisExtent: desktop ? 186 : 160,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: f.items.length,
      itemBuilder: (_, i) {
        final it = f.items[i];
        final sel = _selected.contains(it.key);
        return InkWell(
          key: Key('xe-item-${it.key}'),
          borderRadius: BorderRadius.circular(12),
          onTap: () => _onItemTap(f, i),
          onLongPress: () => setState(() => _selected.add(it.key)),
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: sel ? BrandColors.red : BrandColors.line, width: sel ? 2 : 1),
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
                      ),
                      if (_selected.isNotEmpty)
                        Positioned(
                          top: 6,
                          right: 6,
                          child: Icon(
                            sel ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                            color: sel ? BrandColors.red : Colors.white,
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
                        style: TextStyle(fontSize: 10.5, color: BrandColors.mut),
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

  Widget _itemList(XrayFolder f, bool desktop) {
    return Column(
      children: [
        Container(
          key: const Key('xe-items-header'),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          color: BrandColors.surface2,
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
            itemCount: f.items.length,
            separatorBuilder: (_, _) => Divider(height: 1, color: BrandColors.line),
            itemBuilder: (_, i) {
              final it = f.items[i];
              final sel = _selected.contains(it.key);
              return InkWell(
                key: Key('xe-item-${it.key}'),
                onTap: () => _onItemTap(f, i),
                onLongPress: () => setState(() => _selected.add(it.key)),
                child: Container(
                  color: sel ? BrandColors.red.withValues(alpha: .06) : Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 30,
                        height: 30,
                        child: _selected.isNotEmpty
                            ? Checkbox(
                                value: sel,
                                onChanged: (_) => _onItemTap(f, i),
                              )
                            : _thumbTile(it.key, radius: BorderRadius.circular(4)),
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
                          icon: const Icon(Icons.delete_outline_rounded, size: 18, color: BrandColors.red),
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

  static final _hdr = TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: BrandColors.mut);
  static const _cell = TextStyle(fontSize: 12, color: Color(0xFF3B4A45));
}
