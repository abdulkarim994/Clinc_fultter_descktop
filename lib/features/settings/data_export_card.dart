/// ============================================================================
///  م272/و-2 — تصديرُ البيانات: حقُّ نقلِ البيانات
/// ============================================================================
///
///  ## لماذا عاد بعد أن حُذف
///
///  بطاقةُ النسخ الاحتياطي أُلغيت في م179 بقرار المالك، **ومنطقُها بقي
///  كاملاً** (`buildBackupXlsx` · `buildBackupJson`). وعادت الآن ببندٍ
///  صريحٍ في خطة الـSaaS (و-2): **حقُّ نقلِ البيانات شرطُ بيعٍ للعيادات**
///  — عيادةٌ لا تستطيع إخراجَ بياناتها لا تشتري نظاماً تودِع فيه عمرَها.
///
///  ## ولماذا **تصديرٌ بلا استعادة**
///
///  «حقُّ نقل البيانات» هو الإخراجُ وحدَه. أمّا الاستعادةُ من ملفٍّ
///  (`restoreBackupJson`) فزرٌّ **يكتب على كلِّ شيء**: يستبدل الإعدادات
///  ويكتب كلَّ صفٍّ في الملف. وضعُه بجانب زرِّ تصديرٍ بريءٍ في شاشةٍ واحدة
///  خطأٌ في التصميم لا في الكود — نقرةٌ خاطئةٌ تدهس عيادةً كاملة. فالمنطقُ
///  باقٍ في مكانه، والواجهةُ لا تعرضه. ومتى لزم فبمسارٍ مستقلٍّ بتأكيدٍ
///  مزدوجٍ ونسخةٍ قبله.
///
///  ## والقياسُ الذي فرض التدفّق
///
///  | الصفوف | JSON | XLSX |
///  |---|---|---|
///  | 2,500 | 2.1 م.ب · 122 مث | 0.08 م.ب · 115 مث |
///  | 25,000 | **20.9 م.ب** · 646 مث | 0.81 م.ب · 537 مث |
///
///  ~0.85 ك.ب للصف بنموٍّ خطّيّ ⇒ **~84 م.ب عند 100 ألف**. وبناؤها نصّاً
///  واحداً ثم ترميزُها بايتاتٍ يعني ~170 م.ب لحظةَ الحفظ — يُسقط هاتفاً
///  متوسّطاً بلا رسالة. فالتصديرُ **يُكتب متدفّقاً إلى الملف مباشرةً**
///  (`writeBackupJson`)، والذروةُ صفٌّ واحد.
///
///  ## والمنصّتان بمسارٍ يناسب كلاًّ منهما (قاعدةُ م240)
///
///  • **المكتب**: `getSaveLocation` — المستخدمُ يختار المجلد.
///    🔴 ولا يُكتب في مجلد التطبيق: `sweepEphemeral` يمسح `exports` عند
///    `hidden`، و**تصغيرُ النافذة** على ويندوز يُطلقها — فيختفي الملفُّ
///    بلا سبب مفهوم (درسٌ مدفوعٌ في شاشة الطباعة).
///  • **الهاتف**: ملفٌّ مؤقّتٌ ثم ورقةُ المشاركة — فيختار المستخدمُ
///    واتساب أو درايف أو «الملفات».
library;

import 'dart:io';

import 'package:file_selector/file_selector.dart'
    show FileSaveLocation, XTypeGroup, getSaveLocation;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../app/providers.dart';
import '../../core/theme/phone_glass_theme.dart';
import '../../core/widgets/app_toast.dart';
import '../../data/repositories/repositories.dart';
import '../desktop/desktop_gate.dart' show isDesktopUi;
import 'settings_actions.dart' show buildBackupXlsx, writeBackupJson;

/// اسمُ ملفٍّ يحمل تاريخَه — فلا تتراكم نسخٌ متطابقةُ الاسم عند المستخدم.
String backupFileName(String ext, {DateTime? now}) {
  final d = now ?? DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  return 'DENTSHINE-${d.year}-${two(d.month)}-${two(d.day)}'
      '-${two(d.hour)}${two(d.minute)}.$ext';
}

/// يكتب النسخةَ إلى [path]. مفصولٌ عن الواجهة كي يُختبَر بلا شاشة.
Future<void> writeBackupTo(Repositories repos, String path,
    {required bool asJson}) async {
  final f = File(path);
  if (asJson) {
    final sink = f.openWrite();
    try {
      await writeBackupJson(repos, sink);
    } finally {
      await sink.close();
    }
  } else {
    await f.writeAsBytes(buildBackupXlsx(repos), flush: true);
  }
}

class DataExportCard extends ConsumerStatefulWidget {
  const DataExportCard({super.key});

  @override
  ConsumerState<DataExportCard> createState() => _DataExportCardState();
}

class _DataExportCardState extends ConsumerState<DataExportCard> {
  bool _busy = false;

  Future<void> _run({required bool asJson}) async {
    if (_busy) return;
    setState(() => _busy = true);
    final repos = ref.read(reposProvider);
    final name = backupFileName(asJson ? 'json' : 'xlsx');
    try {
      if (isDesktopUi(context)) {
        final FileSaveLocation? loc = await getSaveLocation(
          suggestedName: name,
          acceptedTypeGroups: [
            asJson
                ? const XTypeGroup(
                    label: 'JSON', extensions: ['json'],
                    mimeTypes: ['application/json'])
                : const XTypeGroup(label: 'Excel', extensions: ['xlsx']),
          ],
        );
        if (loc == null) return; // ألغى المستخدم — لا رسالةَ خطأ
        var path = loc.path;
        final ext = asJson ? '.json' : '.xlsx';
        if (!path.toLowerCase().endsWith(ext)) path = '$path$ext';
        await writeBackupTo(repos, path, asJson: asJson);
        if (!mounted) return;
        showAppToast(context, 'حُفظ في $path');
      } else {
        final dir = await getTemporaryDirectory();
        final path = p.join(dir.path, name);
        await writeBackupTo(repos, path, asJson: asJson);
        await Share.shareXFiles([XFile(path)], subject: name);
      }
    } catch (e) {
      if (!mounted) return;
      showAppToast(context,
          // م377 — بلا `$e` (قاعدةُ م94).
          'تعذّر التصدير — تأكّد من وجود مساحةٍ كافيةٍ وأعد المحاولة.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'تصدير بياناتك',
          style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: GlassColors.of(context).ink),
        ),
        const SizedBox(height: 4),
        Text(
          'نسخةٌ من سجلاتك وتركيباتك وديونك ومواعيدك. '
          'الملفُّ يُحفظ حيث تختار — بياناتك ملكُك.',
          style: TextStyle(fontSize: 11.5, color: GlassColors.of(context).mut2),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                key: const Key('export-xlsx'),
                onPressed: _busy ? null : () => _run(asJson: false),
                icon: const Icon(Icons.table_view_rounded, size: 18),
                label: const Text('جدول Excel'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                key: const Key('export-json'),
                onPressed: _busy ? null : () => _run(asJson: true),
                icon: const Icon(Icons.data_object_rounded, size: 18),
                label: const Text('نسخة كاملة'),
              ),
            ),
          ],
        ),
        if (_busy) ...[
          const SizedBox(height: 10),
          const LinearProgressIndicator(minHeight: 2),
          const SizedBox(height: 4),
          Text(
            'جاري التجهيز… قد يستغرق ثوانيَ على قاعدةٍ كبيرة',
            style: TextStyle(fontSize: 11, color: GlassColors.of(context).mut2),
          ),
        ],
      ],
    );
  }
}
