import '../records/form_draft.dart';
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

    Future<void> edit([
      RevenueType? type,
      bool pharmacy = false,
      String? suggestion,
    ]) async {
      FormDraft? draft;
      final result = await showDialog<RevenueType>(
        context: context,
        builder: (_) => _RevenueTypeForm(
          bind: (d) => draft = d,
          type: type,
          pharmacy: type?.pharmacy ?? pharmacy,
          suggestion: suggestion,
        ),
      );
      if (result == null || !context.mounted || !current()) return;
      final cfg = ref.read(appConfigProvider);
      final latest = revenueTypes(cfg)[result.id];
      if (latest?.name != type?.name ||
          latest?.price != type?.price ||
          latest?.enabled != type?.enabled ||
          latest?.pharmacy != type?.pharmacy ||
          revenueTypeError(cfg, result) != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('تغيّرت الأنواع. راجع القائمة وأعد المحاولة'),
          ),
        );
        return;
      }
      ref.read(reposProvider).db.transaction(() {
        draft?.consume();
        onSave(result);
      });
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final pharmacy in [false, true]) ...[
          if (pharmacy) const Divider(height: 32),
          Text(
            pharmacy ? 'الصيدلية' : 'أنواع الإيرادات',
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
          ),
          const SizedBox(height: 4),
          Text(
            pharmacy
                ? 'أضف أصناف البيع وسعر الوحدة. تظهر المبيعات في إيرادات المركز.'
                : 'يظهر كل نوع في السجلات. إيقافه يمنع الإضافة الجديدة ويحفظ الحركات السابقة وأسعارها.',
            style: TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 12),
          if (!pharmacy && canWrite)
            Wrap(
              spacing: 8,
              children: [
                for (final template in ['صور OPG', 'صور CBCT'])
                  if (!types.values.any(
                    (t) => typeNameKey(t.name) == typeNameKey(template),
                  ))
                    ActionChip(
                      avatar: const Icon(Icons.add, size: 16),
                      label: Text(template),
                      onPressed: () => edit(null, false, template),
                    ),
              ],
            ),
          for (final type in types.values.where(
            (e) => e.id != triRevenueId && e.pharmacy == pharmacy,
          ))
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
                          onSave(
                            RevenueType(
                              type.id,
                              type.name,
                              type.price,
                              v,
                              pharmacy: type.pharmacy,
                            ),
                          );
                        }
                      }
                    : null,
              ),
            ),
          FilledButton.icon(
            key: Key(pharmacy ? 'add-pharmacy-item' : 'add-revenue-type'),
            onPressed: canWrite ? () => edit(null, pharmacy) : null,
            icon: const Icon(Icons.add_rounded),
            label: Text(pharmacy ? 'إضافة صنف للصيدلية' : 'إضافة نوع إيراد'),
          ),
        ],
      ],
    );
  }
}

class _RevenueTypeForm extends ConsumerStatefulWidget {
  final RevenueType? type;
  final bool pharmacy;
  final String? suggestion;
  final ValueChanged<FormDraft> bind;
  const _RevenueTypeForm({
    required this.bind,
    this.type,
    required this.pharmacy,
    this.suggestion,
  });
  @override
  ConsumerState<_RevenueTypeForm> createState() => _TypeFormState();
}

class _TypeFormState extends ConsumerState<_RevenueTypeForm> {
  late final name = TextEditingController(
    text: widget.type?.name ?? widget.suggestion,
  );
  late final price = TextEditingController(
    text: widget.type == null ? '' : formatEditableAmount(widget.type!.price),
  );
  late final id = widget.type?.id ?? genId();
  String? error;
  bool done = false;
  late final FormDraft draft;
  @override
  void initState() {
    super.initState();
    draft = FormDraft(
      ref,
      'type/${widget.pharmacy}/${widget.type?.id ?? widget.suggestion ?? "new"}',
      {'name': name, 'price': price},
      onError: () => setState(() => error = 'تعذّر حفظ المسودة تلقائيًا'),
    )..attach();
    widget.bind(draft);
  }

  @override
  void dispose() {
    draft.dispose();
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
      pharmacy: widget.pharmacy,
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
    title: Text(
      widget.pharmacy
          ? (widget.type == null ? 'صنف جديد للصيدلية' : 'تعديل الصنف')
          : widget.type == null
          ? 'نوع إيراد جديد'
          : 'تعديل النوع',
    ),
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
            decoration: InputDecoration(
              labelText: widget.pharmacy ? 'اسم الصنف' : 'اسم النوع',
              hintText: widget.pharmacy
                  ? 'مثل معجون أسنان'
                  : 'مثل صور OPG أو CBCT',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('revenue-type-price'),
            controller: price,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: widget.pharmacy
                  ? 'سعر بيع الوحدة'
                  : 'السعر الافتراضي (اختياري)',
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
