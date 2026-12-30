import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Shared by the two cash-book modes. The scroll area resizes with the
/// keyboard, while the action bar stays at the same edge as the visit form.
class MoneyEntryForm extends StatelessWidget {
  const MoneyEntryForm({
    super.key,
    required this.fields,
    required this.save,
    required this.label,
    required this.saveKey,
    required this.busy,
    this.error,
  });
  final Widget fields;
  final void Function(bool again)? save;
  final String label;
  final Key saveKey;
  final String? error;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final submit = busy ? null : save;
    final actions = SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: colors.outlineVariant)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  error!,
                  style: TextStyle(color: colors.error),
                  semanticsLabel: error,
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: FilledButton(
                    key: saveKey,
                    onPressed: submit == null ? null : () => submit(false),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: busy
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(label),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton(
                    key: const Key('entry-save-another'),
                    onPressed: submit == null ? null : () => submit(true),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: const Text('حفظ وإضافة أخرى'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    return CallbackShortcuts(
      bindings: {
        for (final key in [
          LogicalKeyboardKey.enter,
          LogicalKeyboardKey.numpadEnter,
        ]) ...{
          SingleActivator(key, control: true): () => submit?.call(false),
          SingleActivator(key, control: true, shift: true): () =>
              submit?.call(true),
        },
      },
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(
          builder: (context, box) {
            final short = box.maxHeight < 210;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: box.maxWidth > 650 ? 26 : 16,
                            vertical: 20,
                          ),
                          child: AbsorbPointer(absorbing: busy, child: fields),
                        ),
                        if (short) actions,
                      ],
                    ),
                  ),
                ),
                if (!short) actions,
              ],
            );
          },
        ),
      ),
    );
  }
}

class EntryFields extends StatelessWidget {
  const EntryFields({
    super.key,
    required this.title,
    required this.icon,
    required this.fields,
    required this.note,
    this.compact = false,
    this.top,
    this.compactPair = false,
    this.bottom,
  });
  final String title;
  final IconData icon;
  final List<Widget> fields;
  final Widget note;
  final bool compact, compactPair;
  final Widget? top, bottom;
  @override
  Widget build(BuildContext context) => compact
      ? content(context, false, false)
      : LayoutBuilder(
          builder: (context, box) => content(
            context,
            box.maxWidth >= 540,
            box.maxWidth >= 316 &&
                MediaQuery.textScalerOf(context).scale(16) < 19,
          ),
        );
  Widget content(BuildContext context, bool pair, bool smallPair) {
    final primary = Theme.of(context).colorScheme.primary;
    final colors = Theme.of(context).colorScheme;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: colors.outlineVariant),
    );
    final items = [...fields, ?bottom, note];
    bool joined(int i) => pair || (smallPair && compactPair && i == 2);
    return Theme(
      data: Theme.of(context).copyWith(
        inputDecorationTheme: Theme.of(context).inputDecorationTheme.copyWith(
          floatingLabelBehavior: FloatingLabelBehavior.always,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 13,
          ),
          border: border,
          enabledBorder: border,
          focusedBorder: border.copyWith(
            borderSide: BorderSide(width: 1.6, color: primary),
          ),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!pair && top != null) ...[top!, const SizedBox(height: 16)],
          Row(
            children: [
              Icon(icon, size: 20, color: primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: primary,
                    fontSize: 16,
                  ),
                ),
              ),
              if (pair && top != null) ...[
                const SizedBox(width: 16),
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 360),
                      child: top!,
                    ),
                  ),
                ),
              ],
            ],
          ),
          for (int i = 0; i < items.length; i += joined(i) ? 2 : 1) ...[
            const SizedBox(height: 18),
            if (joined(i) && i + 1 < items.length)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: items[i]),
                  const SizedBox(width: 16),
                  Expanded(child: items[i + 1]),
                ],
              )
            else
              items[i],
          ],
        ],
      ),
    );
  }
}

class EntryDate extends StatelessWidget {
  const EntryDate({super.key, required this.day, required this.onChanged});
  final String day;
  final ValueChanged<String>? onChanged;
  @override
  Widget build(BuildContext context) => InkWell(
    key: const Key('entry-date'),
    onTap: onChanged == null
        ? null
        : () async {
            final selected = await showDatePicker(
              context: context,
              firstDate: DateTime(1900),
              lastDate: DateTime(2200),
              initialDate: DateTime.tryParse(day) ?? DateTime.now(),
            );
            if (context.mounted && selected != null) {
              onChanged!(selected.toIso8601String().substring(0, 10));
            }
          },
    child: InputDecorator(
      decoration: const InputDecoration(
        labelText: 'التاريخ',
        prefixIcon: Icon(Icons.calendar_today_outlined, size: 17),
        prefixIconConstraints: BoxConstraints(minWidth: 30),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          day,
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.center,
        ),
      ),
    ),
  );
}

class EntryPayment extends StatelessWidget {
  const EntryPayment({
    super.key,
    required this.payment,
    required this.onChanged,
  });
  final String payment;
  final ValueChanged<String> onChanged;
  @override
  Widget build(BuildContext context) => SizedBox(
    height: 52,
    child: SegmentedButton<String>(
      showSelectedIcon: false,
      style: SegmentedButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        padding: const EdgeInsets.symmetric(horizontal: 4),
      ),
      segments: const [
        ButtonSegment(
          value: 'كاش',
          icon: Icon(Icons.payments_outlined, size: 19),
          label: Text('كاش'),
        ),
        ButtonSegment(
          value: 'تحويل',
          icon: Icon(Icons.swap_horiz_rounded, size: 19),
          label: Text('تحويل'),
        ),
      ],
      selected: {payment},
      onSelectionChanged: (v) => onChanged(v.single),
    ),
  );
}
