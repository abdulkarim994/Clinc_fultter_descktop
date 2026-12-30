import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../core/utils/uid.dart';
import '../../core/widgets/app_toast.dart';
import '../../data/audit/recycle_bin.dart';
import '../../core/utils/js_compat.dart' show jsTruthy;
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
  bool _busy = false;
  int _limit = 20;

  String? _label(RecycledGroup item, Repositories repos) =>
      item.table == 'records' && jsTruthy(item.preview(repos)?['isAnalysis'])
      ? 'إيراد إضافي'
      : trashLabels[item.table];

  Future<void> _restore(RecycledGroup item, Repositories repos) async {
    if (_busy) return;
    final epoch = ref.read(accountEpochProvider);
    final staff = ref.read(currentStaffProvider);
    bool allowed() =>
        mounted &&
        epoch == ref.read(accountEpochProvider) &&
        identical(staff, ref.read(currentStaffProvider)) &&
        (staff == null || staffIsAdmin(staff)) &&
        !ref.read(initialDataPendingProvider) &&
        !ref.read(subscriptionReadOnlyProvider) &&
        !ref.read(membershipProvider).locked &&
        (ref.read(cloudConfigProvider) == null ||
            ref.read(membershipProvider).membership?.isOwner == true) &&
        identical(repos, ref.read(reposProvider));
    if (!allowed()) return;
    setState(() => _busy = true);
    bool committed = false;
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('استعادة ${_label(item, repos)}؟'),
          content: Text(
            'سيُعاد ${item.size} من القيود المرتبطة إلى مكانها الأصلي. ستتغيّر الأرصدة إذا تضمّنت مبالغ مالية.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('استعادة'),
            ),
          ],
        ),
      );
      if (ok != true || !allowed() || !mounted) return;
      for (final day in item.incomeDays(repos)) {
        if (!mounted ||
            !allowed() ||
            !await confirmClosedDayWrite(context, repos.settings, day))
          return;
      }
      if (!mounted || !allowed()) return;
      final signer = await requestAdminSignature(
        context,
        repos.settings,
        repos.db,
        reason: 'استعادة قيد محذوف',
      );
      if (signer == null || !allowed() || !mounted) return;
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
      committed = true;
      ref.read(configRevProvider.notifier).state++;
      if (item.hasImages) {
        ref.read(xrayVersionProvider.notifier).state++;
        ref.read(xrayUploadQueueProvider)?.drainNow();
      }
      ref.read(patientsRevProvider.notifier).state++;
      ref.read(financeRevProvider.notifier).state++;
      ref.read(apptRevProvider.notifier).state++;
      ref.read(expensesRefreshProvider.notifier).state++;
      showAppToast(context, 'تمت الاستعادة على الجهاز');
    } catch (_) {
      if (mounted)
        showAppToast(
          context,
          committed
              ? 'تمت الاستعادة. أعد فتح القسم لتحديث العرض.'
              : 'لم تكتمل الاستعادة. تحقق من الصلاحيات والقيود المرتبطة.',
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final staff = ref.watch(currentStaffProvider);
    if (staff != null && !staffIsAdmin(staff))
      return const Text('متاح للإدارة فقط');
    final repos = ref.watch(reposProvider);
    final locked =
        ref.watch(initialDataPendingProvider) ||
        ref.watch(subscriptionReadOnlyProvider);
    final items = RecycledGroup.page(repos.db, limit: _limit + 1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'تظهر هنا المحذوفات المسجّلة على هذا الجهاز منذ التحديث. تتطلب الاستعادة بقاء جميع القيود المرتبطة دون تغيير.',
        ),
        const SizedBox(height: 12),
        if (items.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Text('لا توجد عناصر في السلة'),
            ),
          ),
        for (final group in items.take(_limit))
          Builder(
            builder: (ctx) {
              final row = group.preview(repos);
              final title =
                  row?['patient_name'] ?? row?['name'] ?? row?['title'] ?? '';
              return Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        [
                          if (jsTruthy(row?['isAnalysis']))
                            'إيراد إضافي'
                          else
                            trashLabels[group.table],
                          if ('$title'.isNotEmpty) '$title',
                        ].join(' · '),
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text(
                        'حُذف يوم ${group.at.toString().substring(0, 16)}  ·  ${group.size} قيد',
                      ),
                      if (row == null)
                        const Text('تعذّر التحقق من القيود الأصلية')
                      else ...[
                        Text(
                          [
                                row['clinic'],
                                row['date'],
                                row['service'],
                                row['amount'],
                              ]
                              .where((v) => v != null && '$v'.isNotEmpty)
                              .join(' · '),
                        ),
                        OutlinedButton.icon(
                          onPressed: locked || _busy
                              ? null
                              : () => _restore(group, repos),
                          icon: const Icon(Icons.restore),
                          label: const Text('استعادة'),
                        ),
                      ],
                    ],
                  ),
                ),
              );
            },
          ),
        if (items.length > _limit)
          TextButton(
            onPressed: () => setState(() => _limit += 20),
            child: const Text('عرض المزيد'),
          ),
      ],
    );
  }
}
