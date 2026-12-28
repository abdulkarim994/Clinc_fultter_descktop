/// «إعادة فتح الشهر» — owner / reopen_month+finance only (the server enforces
/// it; this screen only hides the entry for non-owners and surfaces rejections).
/// Closed months are read from the server index (get_money_year); nothing is
/// deleted. After editing, «إنهاء وإعادة الإقفال» queues the automatic
/// verified re-close; every step is written to the server audit log.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../staff/staff_session.dart' show currentStaffProvider, staffIsAdmin, staffCan;
import 'clinic_close_zones.dart';
import '../../data/cloud/money_close_transport.dart';

// Use the same permission at entry, after confirmation, and at dispatch.
final canReopenMonthProvider = Provider<bool>((ref) {
  final state = ref.watch(membershipProvider);
  if (state.locked || state.membership?.isClinicScoped == true ||
      ref.watch(subscriptionReadOnlyProvider)) {
    return false;
  }
  final staff = ref.watch(currentStaffProvider);
  if (staff == null) return state.membership?.isOwner ?? true;
  return staffCan(staff, 'reopen_month') && staffCan(staff, 'finance.view');
});

class MonthReopenScreen extends ConsumerStatefulWidget {
  const MonthReopenScreen({super.key, this.initialYear});
  final String? initialYear;

  @override
  ConsumerState<MonthReopenScreen> createState() => _MonthReopenScreenState();
}

class _MonthReopenScreenState extends ConsumerState<MonthReopenScreen> {
  late String _year = widget.initialYear ?? '${DateTime.now().year}';
  List<ClosedMonthRow> _months = const [];
  List<MoneyAuditRow> _audit = const [];
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  /// reopen ids that were opened and not yet finished.
  Map<String, String> get _openReopens {
    final finished = {
      for (final a in _audit)
        if (a.action == 'finish_reopen') a.reopenId,
    };
    return {
      for (final a in _audit)
        if (a.action == 'reopen' &&
            a.reopenId.isNotEmpty &&
            !finished.contains(a.reopenId))
          a.month: a.reopenId,
    };
  }

  Future<void> _load() async {
    final t = ref.read(moneyCloseTransportProvider);
    if (t == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final months = await t.getYear(_year);
      final audit = await t.audit(limit: 100);
      if (!mounted) return;
      setState(() {
        _months = months;
        _audit = audit;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _act(Future<void> Function(MoneyCloseTransport t) run) async {
    if (!mounted || !ref.read(canReopenMonthProvider)) return;
    final t = ref.read(moneyCloseTransportProvider);
    if (t == null) return;
    try {
      await run(t);
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  Future<void> _reopen(String month) async {
    final c = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('إعادة فتح شهر $month'),
        content: TextField(
          controller: c,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'سبب إعادة الفتح (إلزامي)'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, c.text.trim()),
            child: const Text('إعادة الفتح'),
          ),
        ],
      ),
    );
    if (reason == null || reason.length < 3) return;
    await _act((t) => t.reopen(month, reason));
  }

  @override
  Widget build(BuildContext context) {
    final open = _openReopens;
    final readOnly = !ref.watch(canReopenMonthProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('إعادة فتح الشهر'),
        actions: [
          if (!readOnly && ref.watch(clinicAccountsVisibleProvider) &&
              (ref.watch(currentStaffProvider) == null || staffIsAdmin(ref.watch(currentStaffProvider))))
            IconButton(
              tooltip: 'توقيت إغلاق العيادات',
              icon: const Icon(Icons.schedule),
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => const ClinicCloseZones(),
              ),
            ),
          DropdownButton<String>(
            value: _year,
            underline: const SizedBox.shrink(),
            items: [
              for (var y = DateTime.now().year; y >= DateTime.now().year - 5; y--)
                DropdownMenuItem(value: '$y', child: Text('$y')),
            ],
            onChanged: (v) {
              if (v == null) return;
              setState(() => _year = v);
              _load();
            },
          ),
          IconButton(onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh_rounded)),
        ],
      ),
      body: _loading && _months.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ),
                const Text(
                  'الأشهر المقفلة لا تُعدَّل إلا بعد إعادة الفتح. بعد التعديل اضغط «إنهاء وإعادة الإقفال» '
                  'فيُعاد الإقفال والتحقق تلقائياً ويُسجَّل كل شيء في سجل التدقيق.',
                ),
                const SizedBox(height: 8),
                for (final m in _months)
                  if (m.source == 'closed' || open.containsKey(m.month) || m.pendingReclose)
                    ListTile(
                      key: Key('reopen-${m.month}-${m.clinicKey}'),
                      title: Text('${m.month}${m.clinicKey.isEmpty ? '' : ' · ${m.clinicKey}'}'),
                      subtitle: Text(open.containsKey(m.month)
                          ? 'مفتوح للتعديل'
                          : m.pendingReclose
                          ? 'بانتظار إعادة الإقفال'
                          : 'مقفل · نسخة ${m.revision}'),
                      trailing: open.containsKey(m.month)
                          ? FilledButton(
                              onPressed: readOnly ? null : () => _act((t) => t.finishReopen(open[m.month]!)),
                              child: const Text('إنهاء وإعادة الإقفال'),
                            )
                          : OutlinedButton(
                              onPressed: readOnly || m.pendingReclose ? null : () => _reopen(m.month),
                              child: const Text('إعادة فتح'),
                            ),
                    ),
                const Divider(height: 24),
                const Text('سجل التدقيق', style: TextStyle(fontWeight: FontWeight.w800)),
                for (final a in _audit)
                  ListTile(
                    dense: true,
                    title: Text('${a.month} · ${a.action}${a.entity.isEmpty ? '' : ' · ${a.entity}'}'),
                    subtitle: Text('${a.at.toLocal()} · بواسطة ${a.actor}'),
                  ),
              ],
            ),
    );
  }
}
