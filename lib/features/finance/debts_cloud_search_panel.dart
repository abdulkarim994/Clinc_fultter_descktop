/// ف4/الديون — **لوحةُ البحث السحابيّ في الديون** (هاتف + مكتب).
///
/// لوحةٌ واحدةٌ تفتحها شاشتا الديون: ورقةٌ سفليّةٌ على الهاتف
/// (`debts_section.dart`) ونافذةٌ على المكتب (`debts_desktop.dart`) — فلا
/// نسختان تتباعدان (درسُ م205).
///
///  * بحثٌ بالاسم (احتواء) و/أو **مدى تاريخ** + مرشِّحُ حالة، على الخادم.
///  * الصفوفُ **للعرض فقط** — لا تُدمَج في القاعدة المحلية (لا `mergePage`).
///  * 20 ثم «المزيد» 20 · مهلةُ كتابة ~300مث · الردودُ القديمةُ تُسقط.
///  * «تعذّر الوصول إلى الخادم» مختلفةٌ عن «لا نتائج».
///  * النقرُ على صفٍّ: تُهيّأ هويةُ سجلّ المريض من بحثٍ باردٍ في registry
///    فقط، ثم يُفتح بالمسار نفسِه الذي تستعمله الشاشتان.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart'
    show reposProvider, syncContextProvider, syncEngineProvider;
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../../data/cloud/debts_cloud_transport.dart';
import '../../widgets/app_skeleton.dart'
    show AppSkeleton, AppSkeletonGate, AppSkeletonVariant;
import '../print/treatment_tables.dart' show formatNumber;
import '../staff/staff_gate.dart' show gateStaff;
import 'debts_cloud_search.dart';
import '../patients/patient_registry_open.dart'
    show PatientRegistryOpenResult, ensurePatientRegistryIdentity;

/// تسمياتُ الحالة كما يقرؤها المالك.
const kDebtStatusLabels = {
  'unpaid': 'غير مسدد',
  'partial': 'مسدد جزئياً',
  'paid': 'مسدد',
};

/// يفتح اللوحة: ورقةً سفليّةً ([desktop] = false) أو نافذةً (true).
/// [onOpenPatient] يُنادى **بعد** إغلاق اللوحة وبعد جلب الملف — بسياق
/// الشاشة المستدعية (فتفتح الملفَّ بمسارها المعتاد `_goPatient`).
Future<void> showDebtsCloudSearch(
  BuildContext context, {
  required bool desktop,
  required void Function(DebtCloudRow row) onOpenPatient,
  String clinic = '',
}) {
  Widget panel(BuildContext ctx) => DebtsCloudSearchPanel(
    clinic: clinic,
    onOpenPatient: (row) {
      Navigator.of(ctx).pop();
      onOpenPatient(row);
    },
  );
  if (desktop) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        key: const Key('debts-cloud-dialog'),
        child: SizedBox(width: 640, height: 620, child: panel(ctx)),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (ctx) => SafeArea(
      child: SizedBox(
        key: const Key('debts-cloud-sheet'),
        height: MediaQuery.of(ctx).size.height * .86,
        child: panel(ctx),
      ),
    ),
  );
}

class DebtsCloudSearchPanel extends ConsumerStatefulWidget {
  const DebtsCloudSearchPanel({
    super.key,
    required this.onOpenPatient,
    this.clinic = '',
    this.transport,
  });

  final void Function(DebtCloudRow row) onOpenPatient;

  /// عيادةُ مرشِّح الشاشة الحاليّ (فارغة = كلُّ العيادات).
  final String clinic;

  /// منفذُ اختبار — وإلا يُحلّ من ناقل المزامنة.
  final DebtsCloudSearchTransport? transport;

  @override
  ConsumerState<DebtsCloudSearchPanel> createState() =>
      _DebtsCloudSearchPanelState();
}

class _DebtsCloudSearchPanelState extends ConsumerState<DebtsCloudSearchPanel> {
  late final DebtsCloudSearchSession _session;
  final _nameCtl = TextEditingController();
  Timer? _debounce;
  DateTimeRange? _range;
  String? _status;
  String? _opening;

  static const _debounceMs = 300;

  @override
  void initState() {
    super.initState();
    _session = DebtsCloudSearchSession(widget.transport ?? _resolve());
  }

  DebtsCloudSearchTransport? _resolve() {
    try {
      final engine = ref.read(syncEngineProvider);
      return debtsCloudSearchFor(engine.ctx.transport);
    } catch (_) {
      return null; // لا قناة ⇒ كلُّ بحثٍ «تعذّر الوصول» لا «لا نتائج»
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _nameCtl.dispose();
    super.dispose();
  }

  static String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  DebtsCloudCriteria _criteria() => DebtsCloudCriteria(
    q: _nameCtl.text.trim(),
    from: _range == null ? null : _ymd(_range!.start),
    to: _range == null ? null : _ymd(_range!.end),
    status: _status,
    clinic: widget.clinic.trim().isEmpty ? null : widget.clinic.trim(),
  );

  Future<void> _run() async {
    _debounce?.cancel();
    final f = _session.search(_criteria());
    if (mounted) setState(() {});
    await f;
    if (mounted) setState(() {});
  }

  void _onNameChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: _debounceMs), _run);
  }

  Future<void> _more() async {
    final f = _session.more();
    if (mounted) setState(() {});
    await f;
    if (mounted) setState(() {});
  }

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final r = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime(now.year + 1, 12, 31),
      initialDateRange: _range,
    );
    if (!mounted || r == null) return;
    setState(() => _range = r);
    unawaited(_run());
  }

  Future<void> _open(DebtCloudRow row) async {
    if (_opening != null) return;
    if (!gateStaff(context, 'patients.view')) return;
    final repos = ref.read(reposProvider);
    final contextAtStart = ref.read(syncContextProvider);
    final needsColdSearch = repos.patients.getById(row.patientId) == null;
    // Lock local and cold opens alike before the async identity check yields.
    _opening = row.id;
    if (needsColdSearch) setState(() {});
    final result = await ensurePatientRegistryIdentity(
      repos: repos,
      contextAtStart: contextAtStart,
      currentContext: () => ref.read(syncContextProvider),
      currentRepos: () => ref.read(reposProvider),
      patientId: row.patientId,
      patientName: row.patientName,
      searchCold: (name) =>
          ref.read(syncEngineProvider).searchColdPatientsNow(name),
    );
    if (!mounted) return;
    setState(() => _opening = null);
    if (result == PatientRegistryOpenResult.staleContext) return;
    if (result != PatientRegistryOpenResult.ready) {
      showAppToast(
        context,
        'تعذّر تأكيد سجل المريض نفسه من الخادم — تحقّق من الاتصال وأعد المحاولة',
      );
      return;
    }
    widget.onOpenPatient(row);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final s = _session;
    final n = formatNumber;

    final children = <Widget>[];
    if (s.error) {
      children.add(
        _Message(
          key: const Key('debts-cloud-error'),
          icon: Icons.cloud_off_rounded,
          text: 'تعذّر الوصول إلى الخادم — تحقّق من الاتصال ثم أعد المحاولة',
          color: scheme.error,
          action: TextButton(
            key: const Key('debts-cloud-retry'),
            onPressed: _run,
            child: const Text('إعادة المحاولة'),
          ),
        ),
      );
    } else if (s.noResults) {
      children.add(
        const _Message(
          key: Key('debts-cloud-empty'),
          icon: Icons.search_off_rounded,
          text: 'لا توجد ديون مطابقة على الخادم',
        ),
      );
    } else if (!s.searched && !s.loading) {
      children.add(
        const _Message(
          key: Key('debts-cloud-idle'),
          icon: Icons.cloud_queue_rounded,
          text: 'اكتب اسماً (حرفان فأكثر) أو اختر مدى تاريخ',
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'بحث الديون في السحابة',
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 2),
          Text(
            'نتائج للعرض فقط — لا تُضاف إلى هذا الجهاز'
            '${widget.clinic.trim().isEmpty ? '' : ' · العيادة: ${widget.clinic}'}',
            style: TextStyle(fontSize: 11, color: scheme.outline),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const Key('debts-cloud-name'),
            controller: _nameCtl,
            autofocus: true,
            style: const TextStyle(fontSize: 12.5),
            decoration: const InputDecoration(
              isDense: true,
              hintText: 'اسم المريض (أي جزء منه)...',
              prefixIcon: Icon(Icons.search_rounded, size: 18),
              border: OutlineInputBorder(),
            ),
            onChanged: _onNameChanged,
            onSubmitted: (_) => _run(),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                key: const Key('debts-cloud-range'),
                onPressed: _pickRange,
                icon: const Icon(Icons.date_range_rounded, size: 16),
                label: Text(
                  _range == null
                      ? 'مدى التاريخ'
                      : '${_ymd(_range!.start)} ← ${_ymd(_range!.end)}',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
              if (_range != null)
                IconButton(
                  key: const Key('debts-cloud-range-clear'),
                  tooltip: 'مسح التاريخ',
                  icon: const Icon(Icons.close_rounded, size: 16),
                  onPressed: () {
                    setState(() => _range = null);
                    unawaited(_run());
                  },
                ),
              DropdownButton<String?>(
                key: const Key('debts-cloud-status'),
                value: _status,
                isDense: true,
                style: TextStyle(fontSize: 12, color: scheme.onSurface),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('كل الحالات'),
                  ),
                  const DropdownMenuItem<String?>(
                    value: kDebtStatusOpen,
                    child: Text('نشطة (غير مسددة)'),
                  ),
                  for (final st in kDebtStatuses)
                    DropdownMenuItem<String?>(
                      value: st,
                      child: Text(kDebtStatusLabels[st] ?? st),
                    ),
                ],
                onChanged: (v) {
                  setState(() => _status = v);
                  unawaited(_run());
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          ...children,
          Expanded(
            child: AppSkeletonGate(
              isLoading: s.loading && s.rows.isEmpty,
              hasData: s.rows.isNotEmpty,
              hasError: s.error,
              delay: const Duration(milliseconds: 180),
              skeletonBuilder: (_) => const SingleChildScrollView(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 4),
                  child: AppSkeleton(
                    variant: AppSkeletonVariant.searchRow,
                    itemCount: 5,
                  ),
                ),
              ),
              builder: (_) => ListView.builder(
                key: const Key('debts-cloud-list'),
                itemCount: s.rows.length + 1,
                itemBuilder: (ctx, i) {
                  if (i < s.rows.length) {
                    return _row(ctx, s.rows[i], n);
                  }
                  if (s.loading && s.rows.isNotEmpty) {
                    return const Padding(
                      padding: EdgeInsets.all(12),
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  if (s.hasMore) {
                    return Center(
                      child: TextButton.icon(
                        key: const Key('debts-cloud-more'),
                        onPressed: _more,
                        icon: const Icon(Icons.expand_more_rounded),
                        label: const Text('المزيد'),
                      ),
                    );
                  }
                  return const SizedBox(height: 8);
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(
    BuildContext context,
    DebtCloudRow r,
    String Function(Object?) n,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (r.status) {
      'paid' => Colors.green.shade700,
      'partial' => Colors.orange.shade800,
      _ => scheme.error,
    };
    final sub = [
      if (r.date.isNotEmpty) r.date,
      if (r.clinic.isNotEmpty) r.clinic,
      if (r.fileCode != null) 'ملف ${r.fileCode}',
      if (r.type == 'prosthetic') 'تركيبات',
    ].join(' · ');
    return InkWell(
      key: ValueKey('debts-cloud-row-${r.id}'),
      onTap: () => _open(r),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: scheme.outlineVariant, width: .5),
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    r.patientName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (sub.isNotEmpty)
                    Text(
                      sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10.5, color: scheme.outline),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  'الإجمالي ${n(r.total)}',
                  style: const TextStyle(fontSize: 11),
                ),
                Text(
                  'المتبقي ${n(r.remaining)}',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: r.remaining > 0 ? scheme.error : scheme.outline,
                  ),
                ),
              ],
            ),
            const SizedBox(width: 8),
            Container(
              key: ValueKey('debts-cloud-status-${r.id}'),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: color.withValues(alpha: .10),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: color.withValues(alpha: .35)),
              ),
              child: Text(
                kDebtStatusLabels[r.status] ?? r.status,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ),
            if (_opening == r.id) ...[
              const SizedBox(width: 6),
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({
    super.key,
    required this.icon,
    required this.text,
    this.color,
    this.action,
  });

  final IconData icon;
  final String text;
  final Color? color;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.outline;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        children: [
          Icon(icon, size: 30, color: c),
          const SizedBox(height: 6),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: c),
          ),
          ?action,
        ],
      ),
    );
  }
}
