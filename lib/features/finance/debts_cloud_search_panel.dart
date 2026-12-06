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
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart'
    show
        accountEpochProvider,
        authProvider,
        cloudConfigProvider,
        configRevProvider,
        localDbProvider,
        membershipClockProvider,
        membershipProvider,
        reposProvider,
        syncContextProvider,
        syncEngineProvider;
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../../data/cloud/debts_cloud_transport.dart';
import '../../widgets/app_skeleton.dart'
    show AppSkeleton, AppSkeletonGate, AppSkeletonVariant;
import '../print/treatment_tables.dart' show formatNumber;
import '../staff/staff_gate.dart' show gateStaff, staffAllowed;
import '../staff/staff_clinics.dart' show staffClinicsOf;
import '../staff/staff_session.dart' show currentStaffProvider;
import '../patients/patient_search_scope.dart';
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
  Timer? _leaseTimer;
  DateTime? _leaseExpiry;
  final _subscriptions = <ProviderSubscription<dynamic>>[];
  Object? _lastScope;
  Object? _transportSource;
  DebtsCloudSearchTransport? _resolvedTransport;
  bool _alive = true;
  bool _scopeRefreshQueued = false;
  int _openIntent = 0;
  DateTimeRange? _range;
  String? _status;
  String? _opening;

  static const _debounceMs = 300;

  @override
  void initState() {
    super.initState();
    _session = DebtsCloudSearchSession(
      null,
      transport: _resolve,
      scopeKey: _scopeKey,
      scopeValid: () => _readScope()?.isValid ?? false,
    );
    _lastScope = _scopeKey();
    _subscriptions.addAll([
      ref.listenManual(reposProvider, (_, _) => _queueScopeRefresh()),
      ref.listenManual(localDbProvider, (_, _) => _queueScopeRefresh()),
      ref.listenManual(syncContextProvider, (_, _) => _queueScopeRefresh()),
      ref.listenManual(accountEpochProvider, (_, _) => _queueScopeRefresh()),
      ref.listenManual(authProvider, (_, _) => _queueScopeRefresh()),
      ref.listenManual(membershipProvider, (_, _) => _queueScopeRefresh()),
      ref.listenManual(currentStaffProvider, (_, _) => _queueScopeRefresh()),
      ref.listenManual(cloudConfigProvider, (_, _) => _queueScopeRefresh()),
      ref.listenManual(configRevProvider, (_, _) => _queueScopeRefresh()),
    ]);
  }

  DebtsCloudSearchTransport? _resolve() {
    if (!_alive || !mounted) return null;
    if (widget.transport != null) return widget.transport;
    try {
      final transport = ref.read(syncContextProvider).transport;
      if (!identical(transport, _transportSource) ||
          _resolvedTransport == null) {
        _transportSource = transport;
        _resolvedTransport = debtsCloudSearchFor(transport);
      }
      return _resolvedTransport;
    } catch (_) {
      return null; // لا قناة ⇒ كلُّ بحثٍ «تعذّر الوصول» لا «لا نتائج»
    }
  }

  PatientSearchScopeSnapshot? _readScope() {
    if (!_alive || !mounted) return null;
    final repos = ref.read(reposProvider);
    final sync = ref.read(syncContextProvider);
    final membership = ref.read(membershipProvider);
    final staff = ref.read(currentStaffProvider);
    final now = ref.read(membershipClockProvider)();
    final scope = readPatientSearchScope(
      repos,
      contextIdentity: sync,
      accountEpoch: ref.read(accountEpochProvider),
      authIdentity: ref.read(authProvider),
      staffIdentity: staff == null
          ? null
          : (
              staff['id'],
              staff['username'],
              staff['role'],
              jsonEncode(staff['perms']),
            ),
      staffClinics: staffClinicsOf(staff),
      membership: membership.membership,
      membershipRevoked: membership.revoked || membership.leaseExpired,
      lastRenewedAt: membership.lastRenewedAt,
      now: now,
      selectedClinic: widget.clinic,
      transportIdentity: widget.transport ?? sync.transport,
      contextValid:
          !sync.isStaleEpoch &&
          identical(sync.repos, repos) &&
          identical(sync.db, repos.db),
    );
    final expiry = scope.isValid ? scope.leaseExpiresAt : null;
    if (expiry != _leaseExpiry) {
      _leaseTimer?.cancel();
      _leaseExpiry = expiry;
      if (expiry != null) {
        final delay = expiry
            .add(const Duration(milliseconds: 1))
            .difference(now);
        _leaseTimer = Timer(
          delay.isNegative ? Duration.zero : delay,
          _queueScopeRefresh,
        );
      }
    }
    return scope;
  }

  Object? _scopeKey() {
    final scope = _readScope();
    if (scope == null) return null;
    final clinics = scope.allowedClinics?.toList()?..sort();
    // Remote display-only debt pages are not invalidated by ordinary registry
    // revision writes (including this panel's own identity hydration). All
    // account, repository, permit, lease and presentation provenance remains.
    return (
      scope.databaseIdentity,
      scope.repositoriesIdentity,
      scope.contextIdentity,
      scope.accountEpoch,
      scope.ownerUid,
      scope.authIdentity,
      scope.staffIdentity,
      scope.transportIdentity,
      scope.isValid,
      scope.leaseExpiresAt,
      clinics == null ? null : jsonEncode(clinics),
      scope.selectedClinic,
    );
  }

  void _queueScopeRefresh() {
    if (!_alive || !mounted || _scopeRefreshQueued) return;
    _scopeRefreshQueued = true;
    scheduleMicrotask(() {
      _scopeRefreshQueued = false;
      if (!_alive || !mounted) return;
      final key = _scopeKey();
      if (key == _lastScope) return;
      _lastScope = key;
      _invalidateIntent();
      setState(() {});
      if (_readScope()?.isValid ?? false) unawaited(_run());
    });
  }

  void _invalidateIntent() {
    _debounce?.cancel();
    ++_openIntent;
    _opening = null;
    _session.invalidate();
  }

  @override
  void didUpdateWidget(covariant DebtsCloudSearchPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clinic != widget.clinic ||
        !identical(oldWidget.transport, widget.transport)) {
      _invalidateIntent();
      _queueScopeRefresh();
    }
  }

  @override
  void dispose() {
    _alive = false;
    ++_openIntent;
    _debounce?.cancel();
    _leaseTimer?.cancel();
    for (final subscription in _subscriptions) {
      subscription.close();
    }
    _session.dispose();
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
    if (!_alive || !mounted) return;
    _invalidateIntent();
    final f = _session.search(_criteria());
    if (mounted) setState(() {});
    await f;
    if (mounted) setState(() {});
  }

  void _onNameChanged(String _) {
    _invalidateIntent();
    setState(() {});
    _debounce = Timer(const Duration(milliseconds: _debounceMs), _run);
  }

  Future<void> _retry() async {
    final f = _session.retry();
    if (mounted) setState(() {});
    await f;
    if (mounted) setState(() {});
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
    final scope = _readScope();
    if (scope == null ||
        !scope.permitsClinic(row.clinic) ||
        !_session.rows.any((r) => identical(r, row))) {
      return;
    }
    if (!gateStaff(context, 'patients.view')) return;
    final repos = ref.read(reposProvider);
    final contextAtStart = ref.read(syncContextProvider);
    final intent = _openIntent;
    final scopeAtStart = _scopeKey();
    bool intentCurrent() => _alive && mounted && intent == _openIntent;
    bool isCurrent() =>
        intentCurrent() &&
        scopeAtStart == _scopeKey() &&
        staffAllowed('patients.view');
    var networkFailure = !contextAtStart.isOnline();
    final needsColdSearch = repos.patients.getById(row.patientId) == null;
    // Lock local and cold opens alike before the async identity check yields.
    _opening = row.id;
    if (needsColdSearch) setState(() {});
    final result = await ensurePatientRegistryIdentity(
      repos: repos,
      contextAtStart: contextAtStart,
      currentContext: () => ref.read(syncContextProvider),
      currentRepos: () => ref.read(reposProvider),
      isCurrent: intentCurrent,
      patientId: row.patientId,
      patientName: row.patientName,
      searchCold: (name) async {
        if (!isCurrent()) return;
        final engine = ref.read(syncEngineProvider);
        try {
          await engine.searchColdPatientsNow(name);
        } catch (_) {
          networkFailure = true;
          rethrow;
        }
      },
    );
    if (!mounted || !isCurrent()) return;
    setState(() => _opening = null);
    if (result == PatientRegistryOpenResult.staleContext) return;
    if (result != PatientRegistryOpenResult.ready) {
      showAppToast(
        context,
        !networkFailure &&
                (result == PatientRegistryOpenResult.missing ||
                    result == PatientRegistryOpenResult.nameMismatch)
            ? 'سجل المريض المحدد غير متاح أو لم تعد هويته مطابقة — لا يمكن فتح ملف آخر بالاسم نفسه'
            : 'تعذّر تأكيد سجل المريض نفسه من الخادم — تحقّق من الاتصال وأعد المحاولة',
      );
      return;
    }
    widget.onOpenPatient(row);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final s = _session;
    final scope = _readScope();
    final rows = s.rows
        .where((row) => scope?.permitsClinic(row.clinic) ?? false)
        .toList(growable: false);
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
            onPressed: _retry,
            child: const Text('إعادة المحاولة'),
          ),
        ),
      );
    } else if (s.searched && !s.loading && !s.hasMore && rows.isEmpty) {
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
              isLoading: s.loading && rows.isEmpty,
              hasData: rows.isNotEmpty,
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
                itemCount: rows.length + 1,
                itemBuilder: (ctx, i) {
                  if (i < rows.length) {
                    return _row(ctx, rows[i], n);
                  }
                  if (s.loading && rows.isNotEmpty) {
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
