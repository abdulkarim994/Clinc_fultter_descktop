import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../core/utils/uid.dart';
import '../../core/widgets/app_toast.dart';
import '../../data/audit/recycle_bin.dart';
import '../../data/repositories/repositories.dart';
import '../appointments/appointments_tab.dart' show apptRevProvider;
import '../expenses/expenses_screen.dart' show expensesRefreshProvider;
import '../finance/finance_screen.dart' show financeRevProvider;
import '../patients/patients_tab.dart' show patientsRevProvider;
import '../records/day_close_store.dart';
import '../staff/staff_gate.dart' show requestAdminSignature;
import '../staff/staff_session.dart' show currentStaffProvider, staffIsAdmin;

class RecycleSection extends ConsumerStatefulWidget {
  const RecycleSection({super.key});
  @override
  ConsumerState<RecycleSection> createState() => _RecycleState();
}

class _RecycleState extends ConsumerState<RecycleSection> {
  int _policyRevision = 0;
  bool busy = false, refreshing = false;
  String? group, message;
  int limit = 20;
  final selected = <String>{};
  static const categories = {
    'patients': ('ملفات المرضى', Icons.folder_shared_outlined),
    'records': ('الزيارات والجلسات', Icons.medical_services_outlined),
    'prosthetics': ('التركيبات', Icons.health_and_safety_outlined),
    'xrays': ('صور الأشعة', Icons.image_outlined),
    'appointments': ('الحجوزات', Icons.calendar_today_outlined),
    'debts': ('الديون والدفعات', Icons.account_balance_wallet_outlined),
    'employees': ('الموظفون', Icons.badge_outlined),
    'expenses': ('المصروفات والسحوبات', Icons.receipt_long_outlined),
    'income': ('الإيرادات الإضافية', Icons.payments_outlined),
  };
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) refresh();
    });
  }

  void open(String? next) => setState(() {
    selected.clear();
    limit = 20;
    group = next;
  });
  bool get permitted {
    final staff = ref.read(currentStaffProvider);
    return (staff == null || staffIsAdmin(staff)) &&
        !ref.read(membershipProvider).locked &&
        (ref.read(cloudConfigProvider) == null ||
            ref.read(membershipProvider).membership?.isOwner == true);
  }

  Future<void> refresh() async {
    if (!permitted || busy || refreshing) return;
    setState(() {
      refreshing = true;
      message = null;
    });
    try {
      if (ref.read(cloudConfigProvider) == null) {
        expireLocalTrash(ref.read(reposProvider));
      } else {
        await ref.read(recycleCloudProvider)?.sync();
      }
    } catch (_) {
      message = 'نعرض آخر نسخة محفوظة. سنحدّث السلة عند عودة الاتصال.';
    } finally {
      if (mounted) setState(() => refreshing = false);
    }
  }

  Future<void> act(
    List<RecycledGroup> items, {
    bool restore = false,
    bool empty = false,
    int? retention,
  }) async {
    if (busy || refreshing || !permitted) return;
    final repos = ref.read(reposProvider);
    final epoch = ref.read(accountEpochProvider);
    final staff = ref.read(currentStaffProvider);
    bool allowed() =>
        mounted &&
        permitted &&
        identical(repos, ref.read(reposProvider)) &&
        epoch == ref.read(accountEpochProvider) &&
        identical(staff, ref.read(currentStaffProvider)) &&
        !ref.read(initialDataPendingProvider) &&
        ref.read(clinicMutationAllowedProvider) &&
        !ref.read(subscriptionReadOnlyProvider);
    if (!allowed()) return;
    setState(() => busy = true);
    final policy = retention != null;
    final title = policy
        ? 'تغيير مدة الاحتفاظ'
        : restore
        ? 'استعادة'
        : empty
        ? 'إفراغ سلة المحذوفات'
        : 'حذف نهائي';
    var success = 0;
    final cloud = ref.read(cloudConfigProvider) != null;
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text('$title؟'),
          content: Text(
            policy
                ? retention == 0
                      ? 'ستبقى العناصر حتى حذفها يدويًا.'
                      : 'ستُحذف العناصر الأقدم من $retention يومًا نهائيًا عند الصيانة التالية، بما فيها المحذوفات السابقة.'
                : restore
                ? 'ستُستعاد ${items.length} مجموعة مع القيود المرتبطة بها وتتحدث الأرصدة المالية.'
                : 'ستُزال ${items.length} مجموعة من السلة على جميع الأجهزة، بما فيها الصور المرتبطة. لا يمكن التراجع عن هذا الإجراء.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              style: restore || policy
                  ? null
                  : FilledButton.styleFrom(
                      backgroundColor: Theme.of(d).colorScheme.error,
                    ),
              onPressed: () => Navigator.pop(d, true),
              child: Text(title),
            ),
          ],
        ),
      );
      if (ok != true || !allowed()) return;
      if (restore) {
        final days = items.expand((it) => it.incomeDays(repos)).toSet();
        for (final day in days) {
          if (!mounted ||
              !allowed() ||
              !await confirmClosedDayWrite(context, repos.settings, day))
            return;
        }
      }
      if (!mounted || !allowed()) return;
      final signer = await requestAdminSignature(
        context,
        repos.settings,
        repos.db,
        reason: title,
      );
      if (signer == null || !allowed()) return;
      if (policy) {
        final cfg = ref.read(appConfigProvider);
        repos.settings.set('app.config', {
          ...cfg,
          'trashRetentionDays': retention,
        }, configBase: cfg);
        ref.read(configRevProvider.notifier).state++;
        if (!cloud) expireLocalTrash(repos);
        return;
      }
      for (final item in items) {
        if (!allowed()) return;
        if (cloud) {
          final api = ref.read(recycleCloudProvider);
          if (api == null || !ref.read(onlineProvider))
            throw StateError('offline');
          if (restore) {
            await api.restore(
              item,
              allowed: allowed,
              remote: ref.read(r2ClientProvider),
            );
          } else {
            await api.purge(item);
          }
        } else if (restore) {
          localRestore(item, repos);
        } else {
          item.purge(repos);
        }
        selected.remove(item.key);
        success++;
      }
      if (mounted && allowed())
        showAppToast(context, restore ? 'تمت الاستعادة' : 'تم الحذف النهائي');
    } catch (_) {
      if (mounted && allowed())
        showAppToast(
          context,
          'اكتمل $success من ${items.length}. لم يكتمل الباقي، تحقّق من الاتصال وتزامن القيود ثم حدّث السلة.',
        );
    } finally {
      if (allowed() && restore) {
        ref.read(configRevProvider.notifier).state++;
        ref.read(xrayVersionProvider.notifier).state++;
        ref.read(patientsRevProvider.notifier).state++;
        ref.read(financeRevProvider.notifier).state++;
        ref.read(apptRevProvider.notifier).state++;
        ref.read(expensesRefreshProvider.notifier).state++;
      }
      if (mounted) setState(() => busy = false);
    }
  }

  void localRestore(RecycledGroup item, Repositories repos) {
    final store = ref.read(xrayStoreProvider);
    final written = <String>[];
    try {
      item.restore(
        repos,
        writeImage: (row, bytes, thumb) {
          final key =
              'xray/${store.uid}/${row['patient_name']}/${genId()}_restored.jpg';
          written.add(key);
          store.writeFileBytes(key, bytes);
          if (thumb != null) store.writeThumbBytes(key, thumb);
          return key;
        },
      );
    } catch (_) {
      for (final key in written) {
        store.deleteFile(key);
        store.deleteThumbFile(key);
        store.evictThumbCache(key);
      }
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(currentStaffProvider);
    ref.watch(membershipProvider);
    if (!permitted) return const Text('متاح للإدارة فقط');
    final repos = ref.watch(reposProvider);
    final locked =
        busy ||
        refreshing ||
        ref.watch(initialDataPendingProvider) ||
        ref.watch(subscriptionReadOnlyProvider) ||
        !ref.watch(clinicMutationAllowedProvider);
    final counts = RecycledGroup.counts(repos.db);
    final total = counts.values.fold<int>(0, (n, count) => n + count);
    final inCategory = counts[group] ?? 0;
    final days = trashDays(ref.watch(appConfigProvider));
    final rows = group == null
        ? const <RecycledGroup>[]
        : RecycledGroup.page(repos.db, category: group, limit: limit);
    final picks = rows.where((e) => selected.contains(e.key)).toList();
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (group != null)
              IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: busy ? null : () => open(null),
              ),
            Expanded(
              child: Text(
                group == null
                    ? 'المحذوفات · $total'
                    : '${categories[group]!.$1} · $inCategory',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            IconButton(
              onPressed: busy || refreshing ? null : refresh,
              tooltip: 'تحديث السلة',
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        if (busy || refreshing) const LinearProgressIndicator(),
        if (message != null) Text(message!),
        if (group == null) ...[
          DropdownButtonFormField<int>(
            key: ValueKey((days, _policyRevision)),
            initialValue: days,
            decoration: const InputDecoration(
              labelText: 'مدة الاحتفاظ بالمحذوفات',
            ),
            items: [
              for (final d in {0, 7, 30, 60, 90, 180, 365, days})
                DropdownMenuItem(
                  value: d,
                  child: Text(
                    d == 0 ? 'حتى الحذف اليدوي' : 'حذف تلقائي بعد $d يومًا',
                  ),
                ),
            ],
            onChanged: locked
                ? null
                : (v) async {
                    if (v != null && v != days) {
                      await act([], retention: v);
                      if (mounted) setState(() => _policyRevision++);
                    }
                  },
          ),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (ctx, box) {
              final count = box.maxWidth >= 800
                  ? 4
                  : box.maxWidth >= 560
                  ? 3
                  : box.maxWidth >= 265
                  ? 2
                  : 1;
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final e in categories.entries)
                    SizedBox(
                      width: (box.maxWidth - (count - 1) * 8) / count,
                      child: Card(
                        margin: EdgeInsets.zero,
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: busy ? null : () => open(e.key),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(e.value.$2, color: colors.primary),
                                    const Spacer(),
                                    Text(
                                      '${counts[e.key] ?? 0}',
                                      style: Theme.of(
                                        context,
                                      ).textTheme.titleLarge,
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    e.value.$1,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text(
              'تُحسب القيود المرتبطة كمجموعة واحدة. تعود معًا عند الاستعادة.',
            ),
          ),
          OutlinedButton.icon(
            onPressed: locked || total == 0
                ? null
                : () =>
                      act(RecycledGroup.page(repos.db, limit: -1), empty: true),
            icon: const Icon(Icons.delete_sweep_outlined),
            label: const Text('إفراغ سلة المحذوفات'),
            style: OutlinedButton.styleFrom(foregroundColor: colors.error),
          ),
        ] else if (rows.isEmpty)
          const Center(child: Text('لا توجد محذوفات في هذا القسم'))
        else ...[
          if (picks.isNotEmpty)
            Wrap(
              children: [
                TextButton.icon(
                  onPressed: locked ? null : () => act(picks, restore: true),
                  icon: const Icon(Icons.restore),
                  label: Text('استعادة (${picks.length})'),
                ),
                TextButton.icon(
                  onPressed: locked ? null : () => act(picks),
                  icon: const Icon(Icons.delete_forever),
                  label: const Text('حذف نهائي'),
                ),
              ],
            ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              horizontalMargin: 6,
              columnSpacing: 14,
              dataRowMaxHeight: 78,
              columns: const [
                DataColumn(label: Text('العنصر')),
                DataColumn(label: Text('الإجراء')),
                DataColumn(label: Text('تاريخ الحذف')),
                DataColumn(label: Text('التفاصيل')),
              ],
              rows: [
                for (final item in rows.take(limit))
                  buildRow(item, repos, locked),
              ],
            ),
          ),
          if (inCategory > limit)
            TextButton(
              onPressed: () => setState(() => limit += 20),
              child: const Text('عرض المزيد'),
            ),
        ],
      ],
    );
  }

  DataRow buildRow(RecycledGroup item, Repositories repos, bool locked) {
    final r = item.preview(repos);
    final name =
        r?['patient_name'] ??
        r?['name'] ??
        r?['title'] ??
        r?['extraRevenuePatientName'] ??
        trashLabels[item.table];
    return DataRow(
      key: ValueKey(item.key),
      selected: selected.contains(item.key),
      onSelectChanged: locked
          ? null
          : (v) => setState(() {
              if (v == true) {
                selected.add(item.key);
              } else {
                selected.remove(item.key);
              }
            }),
      cells: [
        DataCell(
          SizedBox(
            width: 122,
            child: Text(
              '$name\n${item.size} قيد',
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        DataCell(
          Row(
            children: [
              IconButton(
                tooltip: 'استعادة',
                onPressed: locked || r == null
                    ? null
                    : () => act([item], restore: true),
                icon: const Icon(Icons.restore),
              ),
              IconButton(
                tooltip: 'حذف نهائي',
                onPressed: locked ? null : () => act([item]),
                color: Theme.of(context).colorScheme.error,
                icon: const Icon(Icons.delete_forever_outlined),
              ),
            ],
          ),
        ),
        DataCell(Text(item.at.toString().substring(0, 16))),
        DataCell(
          Text(
            r == null
                ? 'تغيّر سجل مرتبط'
                : [
                    r['clinic'],
                    r['date'],
                    r['service'],
                    r['amount'],
                  ].where((v) => v != null && '$v'.isNotEmpty).join(' · '),
          ),
        ),
      ],
    );
  }
}
