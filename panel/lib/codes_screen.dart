/// شاشة الأكواد (المرحلة ٤): توليد أكواد مشفّرة، عرض القائمة بحالاتها،
/// وإبطال غير المستخدَم. النص الظاهر للكود يظهر **مرةً واحدة** بعد التوليد
/// (تجزئته وحدها تُخزَّن على الخادم) — فيُعرض بحوارٍ ينسخه المدير فوراً.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import 'admin_api.dart';
import 'brand.dart';
import 'toast.dart';
import 'ui_kit.dart';
import 'code_models.dart';
import 'user_models.dart' show PlanRow;

class CodesScreen extends StatefulWidget {
  const CodesScreen({super.key, required this.api});
  final AdminApi api;

  @override
  State<CodesScreen> createState() => _CodesScreenState();
}

class _CodesScreenState extends State<CodesScreen> {
  CodesPage? _page;
  String _statusFilter = 'unused';
  String _error = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final p = await widget.api.listCodes(
        status: _statusFilter == 'all' ? null : _statusFilter,
      );
      setState(() {
        _page = p;
        _loading = false;
      });
    } on AdminApiException catch (e) {
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _error = 'خطأ غير متوقع: $e';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'الأكواد',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: [
          IconButton(
            key: const Key('codes-refresh'),
            tooltip: 'تحديث',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('codes-generate-fab'),
        // وسم فريد — زرّان عائمان يعيشان معاً داخل IndexedStack الصدفة.
        heroTag: 'codes-fab',
        onPressed: _openGenerate,
        icon: const Icon(Icons.add_rounded),
        label: const Text('توليد أكواد'),
        backgroundColor: Brand.brand,
        foregroundColor: Colors.white,
      ),
      body: Column(
        children: [
          SizedBox(
            height: 46,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              children: [
                for (final f in const [
                  ('unused', 'غير مستخدَم'),
                  ('used', 'مستخدَم'),
                  ('revoked', 'مُبطَل'),
                  ('all', 'الكل'),
                ])
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 6),
                    child: ChoiceChip(
                      key: Key('codes-filter-${f.$1}'),
                      label: Text(f.$2, style: const TextStyle(fontSize: 12)),
                      selected: _statusFilter == f.$1,
                      onSelected: (_) {
                        setState(() => _statusFilter = f.$1);
                        _load();
                      },
                    ),
                  ),
              ],
            ),
          ),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error.isNotEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.error_outline_rounded,
                size: 48,
                color: Brand.red,
              ),
              const SizedBox(height: 10),
              Text(_error, textAlign: TextAlign.center),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('إعادة المحاولة'),
              ),
            ],
          ),
        ),
      );
    }
    final rows = _page?.rows ?? const [];
    if (rows.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'لا أكواد في هذه الحالة — استعمل «توليد أكواد» لإنشاء دفعة.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Brand.mut),
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        key: const Key('codes-list'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 90),
        itemCount: rows.length,
        itemBuilder: (context, i) => _codeCard(rows[i]),
      ),
    );
  }

  Color _statusColor(String s) => switch (s) {
    'unused' => Brand.green,
    'used' => Brand.mut,
    'revoked' => Brand.red,
    _ => Brand.mut,
  };

  Widget _codeCard(CodeRow c) {
    final col = _statusColor(c.status);
    // م321 — شريطُ الحالةِ الجانبيُّ يُغني عن قراءةِ الشارةِ لفرزِ القائمة.
    return PanelCard(
      key: Key('code-card-${c.id}'),
      flagColor: col,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${c.prefix}-••••-••••',
                  textDirection: TextDirection.ltr,
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                    letterSpacing: 1.2,
                  ),
                ),
              ),
              SizedBox(width: Gap.item),
              Pill(c.statusLabel, color: col),
            ],
          ),
          SizedBox(height: Gap.group),
          Wrap(
            spacing: Gap.group,
            runSpacing: Gap.item,
            children: [
              _mini(
                Icons.workspace_premium_rounded,
                c.planCode.isEmpty ? 'بلا خطة' : c.planCode,
              ),
              _mini(Icons.timelapse_rounded, c.durationLabel),
              if (c.note.isNotEmpty) _mini(Icons.notes_rounded, c.note),
            ],
          ),
          // 🔴 البريدُ سطرٌ مستقلٌّ لا رقاقةٌ في الصفّ: طولُه يكسر أيَّ صفٍّ
          //    مختلط، وهو المفتاحُ الذي يبحث به المالكُ عن الحساب.
          if (c.boundEmail.isNotEmpty) ...[
            SizedBox(height: Gap.item),
            Row(
              children: [
                const Icon(Icons.link_rounded, size: 13, color: Brand.mut),
                SizedBox(width: Gap.tight),
                Expanded(child: EmailText(c.boundEmail)),
              ],
            ),
          ],
          if (c.isUnused) ...[
            SizedBox(height: Gap.item),
            const Divider(height: 1, color: Brand.line),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                key: Key('code-revoke-${c.id}'),
                onPressed: () => _revoke(c),
                icon: const Icon(
                  Icons.block_rounded,
                  size: 16,
                  color: Brand.red,
                ),
                label: const Text(
                  'إبطال',
                  style: TextStyle(color: Brand.red, fontSize: 12.5),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _mini(IconData icon, String text) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 13, color: Brand.mut),
      const SizedBox(width: 3),
      Flexible(
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 11.5, color: Brand.ink),
        ),
      ),
    ],
  );

  Future<void> _revoke(CodeRow c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('إبطال الكود؟', style: TextStyle(fontSize: 16)),
        content: Text(
          'لن يعود الكود ${c.prefix}-••••-•••• قابلاً للاستخدام.',
          style: const TextStyle(fontSize: 13.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Brand.red),
            onPressed: () => Navigator.pop(d, true),
            child: const Text('إبطال'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.api.revokeCode(c.id);
      if (!mounted) return;
      showToast(context, 'أُبطل الكود.');
      _load();
    } on AdminApiException catch (e) {
      if (!mounted) return;
      showToast(context, e.message, error: true);
    }
  }

  // ── توليد أكواد ───────────────────────────────────────────────────────────

  Future<void> _openGenerate() async {
    List<PlanRow> plans;
    try {
      plans = await widget.api.listPlans();
    } on AdminApiException catch (e) {
      if (!mounted) return;
      showToast(context, e.message, error: true);
      return;
    }
    if (!mounted) return;

    final countCtl = TextEditingController(text: '1');
    final daysCtl = TextEditingController(text: '365');
    final noteCtl = TextEditingController();
    String? planCode = plans.isNotEmpty ? plans.first.code : null;

    final req = await showModalBottomSheet<GenerateCodesRequest>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Brand.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 16,
          bottom: MediaQuery.of(sheetCtx).viewInsets.bottom + 16,
        ),
        child: StatefulBuilder(
          builder: (sheetCtx, setSheet) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'توليد أكواد تفعيل',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 14),
              TextField(
                key: const Key('gen-count'),
                controller: countCtl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'عدد الأكواد (1–1000)',
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                key: const Key('gen-plan'),
                initialValue: planCode,
                decoration: const InputDecoration(labelText: 'الخطة'),
                items: [
                  for (final p in plans)
                    DropdownMenuItem(
                      value: p.code,
                      child: Text('${p.name} (${p.code})'),
                    ),
                ],
                onChanged: (v) => setSheet(() => planCode = v),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('gen-days'),
                controller: daysCtl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'مدة الاشتراك بالأيام',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('gen-note'),
                controller: noteCtl,
                decoration: const InputDecoration(
                  labelText: 'ملاحظة (اختياري)',
                ),
              ),
              const SizedBox(height: 18),
              FilledButton(
                key: const Key('gen-submit'),
                onPressed: () {
                  final count = int.tryParse(countCtl.text.trim()) ?? 0;
                  if (count < 1 || count > 1000) {
                    showToast(sheetCtx, 'العدد بين 1 و1000.', error: true);
                    return;
                  }
                  Navigator.pop(
                    sheetCtx,
                    GenerateCodesRequest(
                      count: count,
                      planCode: planCode,
                      durationDays: int.tryParse(daysCtl.text.trim()),
                      note: noteCtl.text.trim(),
                    ),
                  );
                },
                child: const Text('توليد'),
              ),
            ],
          ),
        ),
      ),
    );

    if (req == null || !mounted) return;
    try {
      final codes = await widget.api.generateCodes(req);
      if (!mounted) return;
      await _showGeneratedCodes(codes);
      _load();
    } on AdminApiException catch (e) {
      if (!mounted) return;
      showToast(context, e.message, error: true);
    }
  }

  /// عرض النصوص الظاهرة مرةً واحدة — مع نسخ الكل (لا سبيل لاستعادتها لاحقاً).
  Future<void> _showGeneratedCodes(List<String> codes) async {
    final all = codes.join('\n');
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (d) => AlertDialog(
        key: const Key('generated-codes-dialog'),
        title: Text(
          '${codes.length} كود جاهز',
          style: const TextStyle(fontSize: 16),
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Brand.amber.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Brand.amber.withValues(alpha: .4)),
                ),
                child: const Text(
                  '⚠ انسخ الأكواد الآن — لن تظهر مرة أخرى (يُخزَّن على الخادم '
                  'تجزئتها فقط لأمانها).',
                  style: TextStyle(fontSize: 11.5, color: Brand.ink),
                ),
              ),
              const SizedBox(height: 10),
              Flexible(
                child: SingleChildScrollView(
                  child: SelectableText(
                    all,
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 13,
                      height: 1.7,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton.icon(
            key: const Key('copy-codes'),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: all));
              if (!mounted) return;
              showToast(context, 'نُسخت كل الأكواد.');
            },
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: const Text('نسخ الكل'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d),
            child: const Text('تم'),
          ),
        ],
      ),
    );
  }
}
