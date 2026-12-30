import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../core/money.dart';
import '../../core/utils/js_compat.dart';
import '../../core/utils/uid.dart';
import '../finance/extra_revenue.dart';
import '../staff/staff_session.dart';

class RevenueSettings extends ConsumerWidget {
  const RevenueSettings({super.key, required this.onSave});
  final ValueChanged<RevenueType> onSave;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final types = revenueTypes(ref.watch(appConfigProvider));
    final currency = ref.watch(currencyProvider);
    final epoch = ref.watch(accountEpochProvider);
    final staff = ref.watch(currentStaffProvider);
    final canWrite =
        ref.watch(clinicMutationAllowedProvider) &&
        (staff == null || staffIsAdmin(staff));
    bool current() =>
        context.mounted &&
        ref.read(accountEpochProvider) == epoch &&
        ref.read(clinicMutationAllowedProvider) &&
        ref.read(currentStaffProvider) == staff;

    Future<void> edit([RevenueType? type]) async {
      final result = await showDialog<RevenueType>(
        context: context,
        builder: (_) => _RevenueTypeForm(type: type),
      );
      if (result == null || !context.mounted || !current()) return;
      final cfg = ref.read(appConfigProvider);
      final latest = revenueTypes(cfg)[result.id];
      if (latest?.name != type?.name ||
          latest?.price != type?.price ||
          latest?.enabled != type?.enabled ||
          revenueTypeError(cfg, result) != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('تغيّرت الأنواع. راجع القائمة وأعد المحاولة'),
          ),
        );
        return;
      }
      onSave(result);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'أنواع الإيرادات',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
        ),
        const SizedBox(height: 4),
        const Text(
          'يظهر كل نوع في السجلات. إيقافه يمنع الإضافة الجديدة ويحفظ الحركات السابقة وأسعارها.',
          style: TextStyle(fontSize: 13),
        ),
        const SizedBox(height: 12),
        for (final type in types.values.where((e) => e.id != triRevenueId))
          ListTile(
            contentPadding: EdgeInsets.zero,
            key: ValueKey('revenue-type-${type.id}'),
            title: Text(type.name),
            subtitle: Text(
              !type.enabled
                  ? 'متوقف'
                  : type.price == 0
                  ? 'السعر عند الإدخال'
                  : '${formatEditableAmount(type.price)} $currency',
            ),
            leading: IconButton(
              tooltip: 'تعديل النوع',
              icon: const Icon(Icons.edit_outlined),
              onPressed: canWrite ? () => edit(type) : null,
            ),
            trailing: Switch.adaptive(
              value: type.enabled,
              onChanged: canWrite
                  ? (v) {
                      if (current()) {
                        onSave(RevenueType(type.id, type.name, type.price, v));
                      }
                    }
                  : null,
            ),
          ),
        FilledButton.icon(
          key: const Key('add-revenue-type'),
          onPressed: canWrite ? () => edit() : null,
          icon: const Icon(Icons.add_rounded),
          label: const Text('إضافة نوع إيراد'),
        ),
      ],
    );
  }
}

class _RevenueTypeForm extends ConsumerStatefulWidget {
  final RevenueType? type;
  const _RevenueTypeForm({this.type});
  @override
  ConsumerState<_RevenueTypeForm> createState() => _TypeFormState();
}

class _TypeFormState extends ConsumerState<_RevenueTypeForm> {
  late final name = TextEditingController(text: widget.type?.name);
  late final price = TextEditingController(
    text: widget.type == null ? '' : formatEditableAmount(widget.type!.price),
  );
  late final id = widget.type?.id ?? genId();
  String? error;
  bool done = false;
  @override
  void dispose() {
    name.dispose();
    price.dispose();
    super.dispose();
  }

  void save() {
    if (done) return;
    final type = RevenueType(
      id,
      name.text.trim(),
      jsNumOr0(price.text),
      widget.type?.enabled ?? true,
    );
    final e = !validMoneyInput(price.text)
        ? moneyInputError
        : revenueTypeError(ref.read(appConfigProvider), type);
    if (e != null) {
      setState(() => error = e);
      return;
    }
    done = true;
    Navigator.pop(context, type);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.type == null ? 'نوع إيراد جديد' : 'تعديل النوع'),
    content: SizedBox(
      width: 370,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const Key('revenue-type-name'),
            controller: name,
            autofocus: true,
            maxLength: 60,
            decoration: const InputDecoration(
              labelText: 'اسم النوع',
              hintText: 'مثل صور OPG أو CBCT',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('revenue-type-price'),
            controller: price,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'السعر الافتراضي (اختياري)',
            ),
            onSubmitted: (_) => save(),
          ),
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('إلغاء'),
      ),
      FilledButton(
        key: const Key('save-revenue-type'),
        onPressed: save,
        child: const Text('حفظ'),
      ),
    ],
  );
}
