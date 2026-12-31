import '../records/form_draft.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../core/money.dart';
import '../../core/utils/js_compat.dart';
import '../../core/utils/uid.dart';
import '../finance/extra_revenue.dart';
import '../staff/staff_session.dart';
import 'analyses3.dart';

class RevenueSettings extends ConsumerStatefulWidget {
  const RevenueSettings({
    super.key,
    this.analysisOptions,
    required this.onSave,
  });
  final ValueChanged<RevenueType> onSave;

  final Widget Function()? analysisOptions;
  @override
  ConsumerState<RevenueSettings> createState() => _SettingsState();
}

class _SettingsState extends ConsumerState<RevenueSettings> {
  static const groups = {
    'imaging': ('الصور والأشعة', Icons.image_search_rounded),
    'pharmacy': ('الصيدلية', Icons.medication_outlined),
    'analysis': ('التحاليل الثلاثية', Icons.science_outlined),
  };
  String? section;
  String query = '';
  int limit = 20;
  void open(String? next) => setState(() {
    section = next;
    query = '';
    limit = 20;
  });
  @override
  Widget build(BuildContext context) {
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
          analysis: section == "analysis",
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
        widget.onSave(result);
      });
    }

    void change(RevenueType type, RevenueType next) {
      if (!current() || !canWrite) return;
      final latest = revenueTypes(ref.read(appConfigProvider))[type.id];
      if (latest == null ||
          latest.name != type.name ||
          latest.price != type.price ||
          latest.enabled != type.enabled ||
          latest.group != type.group) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تغيّرت القائمة، راجع الصنف مجددًا')),
        );
        return;
      }
      widget.onSave(next);
    }

    Future<void> remove(RevenueType type) async {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('حذف «${type.name}»؟'),
          content: const Text(
            'سيختفي الصنف من الإدخال الجديد وتبقى الحركات السابقة وأسعارها كما هي.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('حذف'),
            ),
          ],
        ),
      );
      if (ok == true) change(type, type.status(false, remove: true));
    }

    final colors = Theme.of(context).colorScheme;
    final group = section;
    if (group == null)
      return Column(
        children: [
          for (final e in groups.entries)
            Builder(
              builder: (_) {
                final rows = types.values.where((t) => t.group == e.key);
                return Card(
                  clipBehavior: Clip.antiAlias,
                  margin: const EdgeInsets.only(bottom: 10),
                  child: ListTile(
                    key: Key('group-${e.key}'),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 6,
                    ),
                    leading: CircleAvatar(
                      backgroundColor: colors.primary.withValues(alpha: .09),
                      child: Icon(e.value.$2, color: colors.primary),
                    ),
                    title: Text(
                      e.value.$1,
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                    subtitle: Text(
                      '${rows.length} صنف  ·  ${rows.where((t) => t.enabled).length} نشط',
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => open(e.key),
                  ),
                );
              },
            ),
        ],
      );
    final rows = types.values
        .where((t) => t.group == group && typeNameKey(t.name).contains(query))
        .toList();
    final pharmacy = group == 'pharmacy';
    final cfg = ref.watch(appConfigProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              key: const Key('revenue-groups'),
              onPressed: () => open(null),
              icon: const Icon(Icons.arrow_back),
              tooltip: 'الأقسام',
            ),
            Expanded(
              child: Text(
                groups[group]!.$1,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            if (canWrite)
              FilledButton.icon(
                key: Key(pharmacy ? 'add-pharmacy-item' : 'add-revenue-type'),
                onPressed: () => edit(null, pharmacy),
                icon: const Icon(Icons.add),
                label: const Text('صنف جديد'),
              ),
          ],
        ),
        const SizedBox(height: 10),
        TextField(
          onChanged: (v) => setState(() {
            query = typeNameKey(v);
            limit = 20;
          }),
          decoration: const InputDecoration(
            hintText: 'بحث عن صنف',
            prefixIcon: Icon(Icons.search),
          ),
        ),
        if (group == 'imaging' && canWrite && query.isEmpty)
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
        if (group == 'analysis' && triArchived(cfg) && canWrite)
          TextButton.icon(
            onPressed: () {
              if (current())
                widget.onSave(
                  RevenueType(
                    triRevenueId,
                    kTriAnalysesName,
                    triAnalysesPrice(cfg),
                    false,
                  ),
                );
            },
            icon: const Icon(Icons.restore),
            label: const Text('إعادة صنف التحليل الأساسي'),
          ),
        if (rows.isEmpty)
          const Padding(
            padding: EdgeInsets.all(20),
            child: Center(child: Text('لا توجد أصناف مطابقة')),
          ),
        for (final type in rows.take(limit))
          Card(
            child: Column(
              children: [
                ListTile(
                  key: Key('revenue-type-${type.id}'),
                  contentPadding: const EdgeInsetsDirectional.only(start: 12),
                  title: Text(type.name),
                  subtitle: Text(
                    '${type.enabled ? "نشط" : "متوقف"} · ${type.price == 0 ? "السعر عند الإدخال" : "${formatEditableAmount(type.price)} $currency"}',
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Switch.adaptive(
                        value: type.enabled,
                        onChanged: !canWrite
                            ? null
                            : (v) => change(type, type.status(v)),
                      ),
                      PopupMenuButton<String>(
                        enabled: canWrite,
                        onSelected: (v) =>
                            v == 'delete' ? remove(type) : edit(type),
                        itemBuilder: (_) => [
                          if (type.id != triRevenueId)
                            const PopupMenuItem(
                              value: 'edit',
                              child: Text('تعديل'),
                            ),
                          const PopupMenuItem(
                            value: 'delete',
                            child: Text('حذف'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (type.id == triRevenueId && widget.analysisOptions != null)
                  ExpansionTile(
                    title: const Text('تعديل السعر وفترة التكرار'),
                    children: [widget.analysisOptions!()],
                  ),
              ],
            ),
          ),
        if (rows.length > limit)
          TextButton(
            onPressed: () => setState(() => limit += 20),
            child: const Text('عرض المزيد'),
          ),
      ],
    );
  }
}

class _RevenueTypeForm extends ConsumerStatefulWidget {
  final RevenueType? type;
  final bool pharmacy, analysis;
  final String? suggestion;
  final ValueChanged<FormDraft> bind;
  const _RevenueTypeForm({
    required this.bind,
    this.type,
    required this.pharmacy,
    required this.analysis,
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
      'type/${widget.analysis ? 'analysis' : widget.pharmacy}/${widget.type?.id ?? widget.suggestion ?? "new"}',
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
      analysis: widget.analysis,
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
