/// م352 — **مستكشفُ صور الأشعة — كلُّ صور الحساب بضغطةٍ واحدة**
///
/// ## بلاغُ المالك (2026-09-04)
///
/// «الدخولُ على كامل صور الأشعة لهذا الحساب: عند الضغط تفتح شاشةٌ فيها مجلداتٌ
/// أنيقةٌ ومرتّبة (المجلد باسم ملف المريض) شبيهةٌ بويندوز 11 … قائمةٌ أو
/// مصغّرات (زرُّ تغيير العرض) + القائمةُ تعطي تفاصيلَ مثل الويندوز تماماً …
/// إمكانيةُ الحذف الحقيقيّ من داخل النافذة مع شريطٍ يوضّح المساحة المستخدمة
/// والمتبقية … حذفُ المجلد كاملاً أو مشاركتُه zip … على الكمبيوتر والهاتف».
///
/// ## التصميم
///
/// * **ودجةٌ واحدةٌ للمنصّتين**: الهاتفُ يفتحها شاشةً كاملة، والمكتبُ نافذةً
///   واسعة فوق الصدفة ([openXrayExplorer]). الفرقُ في الاستضافة والتفاصيل
///   (قائمةُ زرٍّ أيمن على المكتب، ورقةٌ سفلية على الهاتف)، لا في المنطق.
/// * الحقيقةُ من `appConfigProvider` (يُعاد البناءُ مع كلِّ نبضةِ إعدادات
///   أو أشعة) عبر [buildXrayFolders] — لا حالةَ مكرَّرة.
/// * الحذفُ بالدلالة الكاملة المشتركة ([applyXrayDeletes]) خلف تأكيدٍ صريحٍ
///   وبوابةِ صلاحية `records.delete` — لا نافذةَ تراجعٍ هنا: المستكشفُ مكانُ
///   الحذف المتعمَّد لا العرَضيّ.
/// * المشاركةُ zip: تُبنى في عزلةٍ (`compute`) ثم الهاتفُ يشارك والمكتبُ يحفظ
///   حيث يختار — نفسُ نمط تصدير البيانات.
library;

import 'dart:io' show File;
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart'
    show FileSaveLocation, XTypeGroup, getSaveLocation;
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

class XrayExplorerScreen extends ConsumerStatefulWidget {
  const XrayExplorerScreen({super.key, this.embedded = false});

  /// داخل نافذةِ المكتب (بلا Scaffold كامل، وزرُّ إغلاقٍ بدل الرجوع).
  final bool embedded;

  @override
  ConsumerState<XrayExplorerScreen> createState() => _XrayExplorerScreenState();
}

class _XrayExplorerScreenState extends ConsumerState<XrayExplorerScreen> {
  XrayView _view = XrayView.grid;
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

  // ── المشاركة zip ──────────────────────────────────────────────────────────

  Future<void> _shareFolder(XrayFolder f) async {
    if (_busy) return;
    if (!gateStaff(context, 'xrays.manage')) return;
    setState(() => _busy = true);
    try {
      final store = ref.read(xrayStoreProvider);
      final files = <(String, Uint8List)>[];
      for (final (i, it) in f.items.indexed) {
        final b = store.fullImageBytes(it.key);
        if (b != null) files.add((xrayZipEntryName(it, i), b));
      }
      if (files.isEmpty) {
        _toast('لا صورَ متاحةً محلياً في هذا المجلد للمشاركة.');
        return;
      }
      final zip = await compute(buildXrayZip, files);
      final name = xrayZipFileName(f);
      if (!mounted) return;
      if (isDesktopUi(context)) {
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
        _toast('حُفظ ${files.length} صورة في $path');
      } else {
        final dir = await getTemporaryDirectory();
        final path = p.join(dir.path, name);
        await File(path).writeAsBytes(zip, flush: true);
        await Share.shareXFiles(
          [XFile(path, mimeType: 'application/zip')],
          subject: 'صور أشعة — ${f.title}',
        );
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
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute(
        builder: (_) => XrayViewerScreen(
          keys_: keys,
          startIndex: index,
          bytesOf: store.fullImageBytes,
          nameOf: (k) {
            for (final i in f.items) {
              if (i.key == k) return i.displayName;
            }
            return 'أشعة';
          },
          dateOf: (k) {
            for (final i in f.items) {
              if (i.key == k) return xrayDateLabel(i.createdAt);
            }
            return '';
          },
          tsOf: (k) {
            for (final i in f.items) {
              if (i.key == k) return i.createdAt;
            }
            return 0;
          },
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
            child: Text('مشاركة المجلد (zip)'),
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
                subtitle: Text('${f.count} صورة · ${humanBytesAr(f.bytes)}'),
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
                title: const Text('مشاركة المجلد (zip)'),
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
        setState(() {
          _openBucket = f.bucket;
          _selected.clear();
        });
      case 'share':
        await _shareFolder(f);
      case 'delete':
        await _deleteFolder(f);
    }
  }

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
    if (widget.embedded) {
      return Material(color: BrandColors.surface, child: body);
    }
    return Scaffold(backgroundColor: BrandColors.surface, body: SafeArea(child: body));
  }

  bool _viewTouched = false;

  Widget _topBar(XrayFolder? cur, bool desktop) {
    final inFolder = cur != null;
    final title = inFolder ? cur.title : 'صور الأشعة';
    return Container(
      key: const Key('xe-topbar'),
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(bottom: BorderSide(color: BrandColors.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconButton(
                key: const Key('xe-back'),
                tooltip: inFolder ? 'المجلدات' : (widget.embedded ? 'إغلاق' : 'رجوع'),
                icon: Icon(inFolder
                    ? Icons.arrow_forward_rounded
                    : (widget.embedded ? Icons.close_rounded : Icons.arrow_forward_rounded)),
                onPressed: () {
                  if (inFolder) {
                    setState(() {
                      _openBucket = null;
                      _selected.clear();
                    });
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
                        onChanged: (v) => setState(() => _query = v),
                      )
                    : Row(
                        children: [
                          if (inFolder) ...[
                            Text('صور الأشعة',
                                style: TextStyle(fontSize: 12.5, color: BrandColors.mut)),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 4),
                              child: Icon(Icons.chevron_left_rounded, size: 16, color: BrandColors.mut),
                            ),
                          ],
                          Flexible(
                            child: Text(
                              title,
                              key: const Key('xe-title'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                            ),
                          ),
                          if (inFolder)
                            Flexible(
                              child: Padding(
                                padding: const EdgeInsetsDirectional.only(start: 8),
                                child: Text(
                                  '${cur.count} صورة · ${humanBytesAr(cur.bytes)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 11.5, color: BrandColors.mut),
                                ),
                              ),
                            ),
                        ],
                      ),
              ),
              if (!inFolder)
                IconButton(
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
                icon: const Icon(Icons.sort_rounded),
                initialValue: _sort,
                onSelected: (s) => setState(() => _sort = s),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: XraySort.newest, child: Text('الأحدث')),
                  PopupMenuItem(value: XraySort.name, child: Text('الاسم')),
                  PopupMenuItem(value: XraySort.size, child: Text('الحجم')),
                  PopupMenuItem(value: XraySort.count, child: Text('عدد الصور')),
                ],
              ),
              IconButton(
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
                IconButton(
                  key: const Key('xe-share-zip'),
                  tooltip: 'مشاركة المجلد (zip)',
                  icon: _busy
                      ? const SizedBox(
                          width: 18, height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.ios_share_rounded),
                  onPressed: _busy ? null : () => _shareFolder(cur),
                ),
                IconButton(
                  key: const Key('xe-delete-folder'),
                  tooltip: 'حذف المجلد كاملاً',
                  icon: const Icon(Icons.delete_forever_rounded, color: BrandColors.red),
                  onPressed: () => _deleteFolder(cur),
                ),
              ],
            ],
          ),
          if (inFolder && _selected.isNotEmpty)
            Container(
              key: const Key('xe-selection-bar'),
              margin: const EdgeInsets.only(top: 4),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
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
                        style: const TextStyle(fontWeight: FontWeight.w800, color: BrandColors.red)),
                  ),
                  const SizedBox(width: 4),
                  TextButton(
                    key: const Key('xe-select-all'),
                    onPressed: () => setState(() {
                      _selected
                        ..clear()
                        ..addAll(cur.items.map((i) => i.key));
                    }),
                    child: const Text('تحديد الكل'),
                  ),
                  TextButton(
                    key: const Key('xe-delete-selected'),
                    onPressed: () => _deleteItems(cur, _selected.toList()),
                    child: const Text('حذف المحدد', style: TextStyle(color: BrandColors.red)),
                  ),
                  IconButton(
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
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.sd_storage_rounded, size: 16, color: BrandColors.mut),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'المستخدم ${humanBytesAr(used)} من ${humanBytesAr(quota)}',
                  key: const Key('xe-storage-used'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  'المتبقّي ${humanBytesAr((quota - used).clamp(0, quota))}',
                  key: const Key('xe-storage-remaining'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: color, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: ratio,
              minHeight: 8,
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

  // ── المجلدات ─────────────────────────────────────────────────────────────

  Widget _folderIcon(XrayFolder f, double size) {
    final store = ref.read(xrayStoreProvider);
    final thumb = f.items.isEmpty ? null : store.thumbnailBytes(f.items.first.key);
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
        onTap: () => setState(() {
          _openBucket = f.bucket;
          _selected.clear();
        }),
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
                  '${f.count} صورة · ${humanBytesAr(f.bytes)}',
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
              Expanded(flex:5, child: Text('الاسم', style: _hdr)),
              Expanded(flex:2, child: Text('الصور', style: _hdr)),
              Expanded(flex:2, child: Text('الحجم', style: _hdr)),
              if (desktop) Expanded(flex:3, child: Text('آخر تعديل', style: _hdr)),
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
                          f.unsized > 0 && f.bytes == 0 ? 'تقديري' : humanBytesAr(f.bytes),
                          style: _cell,
                        ),
                      ),
                      if (desktop)
                        Expanded(flex: 3, child: Text(xrayDateLabel(f.latestTs), style: _cell)),
                      SizedBox(
                        width: 40,
                        child: IconButton(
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

  Widget _itemGrid(XrayFolder f, bool desktop) {
    final store = ref.read(xrayStoreProvider);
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
        final thumb = store.thumbnailBytes(it.key);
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
                      ClipRRect(
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(11)),
                        child: thumb == null
                            ? ColoredBox(
                                color: const Color(0xFFEDEFEE),
                                child: Icon(Icons.image_not_supported_outlined, color: BrandColors.mut),
                              )
                            : Image.memory(thumb, fit: BoxFit.cover, gaplessPlayback: true),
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
                        '${xrayDateLabel(it.createdAt).split(' ').first} · '
                        '${it.bytes > 0 ? humanBytesAr(it.bytes) : 'تقديري'}',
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
    final store = ref.read(xrayStoreProvider);
    return Column(
      children: [
        Container(
          key: const Key('xe-items-header'),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          color: BrandColors.surface2,
          child: Row(
            children: [
              const SizedBox(width: 30),
              Expanded(flex:5, child: Text('الاسم', style: _hdr)),
              Expanded(flex:3, child: Text('التاريخ', style: _hdr)),
              if (desktop) Expanded(flex:3, child: Text('العيادة', style: _hdr)),
              Expanded(flex:2, child: Text('الحجم', style: _hdr)),
              const SizedBox(width: 40),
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
              final thumb = store.thumbnailBytes(it.key);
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
                        child: _selected.isNotEmpty
                            ? Checkbox(
                                value: sel,
                                onChanged: (_) => _onItemTap(f, i),
                              )
                            : ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: thumb == null
                                    ? const Icon(Icons.image_outlined, size: 20)
                                    : Image.memory(thumb, width: 26, height: 26, fit: BoxFit.cover),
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
                        width: 40,
                        child: IconButton(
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
