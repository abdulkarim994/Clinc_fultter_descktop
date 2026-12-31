import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/theme/app_theme.dart';
import '../expenses/expenses_screen.dart' show expensesRefreshProvider;
import '../expenses/quick_expense.dart';
import '../finance/finance_screen.dart' show financeRevProvider;
import '../finance/revenue_editor.dart';
import '../finance/revenue_history.dart' show revenueAccessProvider;
import '../patients/patients_tab.dart' show patientsRevProvider;
import '../staff/staff_clinics.dart' show staffClinicsOf;
import '../staff/staff_gate.dart' show staffAllowed;
import '../staff/staff_session.dart' show currentStaffProvider;

enum _Entry {
  visit('زيارة جديدة', Icons.post_add_rounded, LogicalKeyboardKey.digit1),
  expense('مصروف جديد', Icons.receipt_long_outlined, LogicalKeyboardKey.digit2),
  revenue('إيراد إضافي', Icons.add_card_rounded, LogicalKeyboardKey.digit3);

  const _Entry(this.title, this.icon, this.shortcut);
  final String title;
  final IconData icon;
  final LogicalKeyboardKey shortcut;
}

/// One sheet/dock. Keep the controllers and scroll position of every opened
/// form, without running the other forms' autofocus or shortcuts offstage.
class EntryWorkspace extends ConsumerStatefulWidget {
  const EntryWorkspace({
    super.key,
    required this.visit,
    required this.onClose,
    this.initialDate,
    this.desktop = false,
    this.allowModes = true,
    this.editing = false,
    this.onDrag,
    this.onDragEnd,
  });
  final Widget visit;
  final String? initialDate;
  final bool desktop, allowModes, editing;
  final VoidCallback onClose;
  final ValueChanged<Offset>? onDrag;
  final VoidCallback? onDragEnd;

  static void savingVisit(BuildContext context, bool busy) {
    context.findAncestorStateOfType<_EntryWorkspaceState>()?.busy = busy;
  }

  @override
  ConsumerState<EntryWorkspace> createState() => _EntryWorkspaceState();
}

class _EntryWorkspaceState extends ConsumerState<EntryWorkspace> {
  _Entry mode = _Entry.visit;
  final opened = {_Entry.visit};
  final versions = <_Entry, int>{};
  final focus = FocusNode(debugLabel: 'entry workspace');
  bool busy = false;
  String lastType = '';

  @override
  void dispose() {
    focus.dispose();
    super.dispose();
  }

  void select(_Entry next) {
    if (busy || mode == next) return;
    focus.requestFocus();
    setState(() {
      mode = next;
      opened.add(next);
    });
  }

  void saved(_Entry item, bool again) {
    busy = false;
    ref.read(financeRevProvider.notifier).state++;
    if (item == _Entry.expense) {
      ref.read(expensesRefreshProvider.notifier).state++;
    } else {
      ref.read(patientsRevProvider.notifier).state++;
    }
    if (!again) return widget.onClose();
    setState(() => versions[item] = (versions[item] ?? 0) + 1);
  }

  Widget form(_Entry item) => switch (item) {
    _Entry.visit => widget.visit,
    _Entry.expense => QuickExpense(
      key: ValueKey(versions[item]),
      initialDate: widget.initialDate,
      onBusy: (v) => busy = v,
      onSaved: (again) => saved(item, again),
    ),
    _Entry.revenue => RevenueEditor(
      key: ValueKey(versions[item]),
      initialDate: widget.initialDate,
      onBusy: (v) => busy = v,
      typeId: lastType,
      onSaved: (again, typeId) {
        lastType = typeId;
        saved(item, again);
      },
    ),
  };

  @override
  Widget build(BuildContext context) {
    final staff = ref.watch(currentStaffProvider);
    final writable =
        widget.allowModes && ref.watch(clinicMutationAllowedProvider);
    final modes = [
      _Entry.visit,
      if (writable && staffAllowed('expenses.add')) _Entry.expense,
      if (writable &&
          staffAllowed('records.add') &&
          staffClinicsOf(staff).isEmpty &&
          ref.watch(revenueAccessProvider))
        _Entry.revenue,
    ];
    final active = modes.contains(mode) ? mode : _Entry.visit;
    final base = Theme.of(context);
    final red = base.colorScheme.error;
    return Theme(
      data: active != _Entry.expense
          ? base
          : base.copyWith(
              colorScheme: base.colorScheme.copyWith(
                primary: red,
                secondary: red,
                secondaryContainer: base.colorScheme.errorContainer,
                onSecondaryContainer: base.colorScheme.onErrorContainer,
              ),
              filledButtonTheme: FilledButtonThemeData(
                style: FilledButton.styleFrom(
                  backgroundColor: red,
                  foregroundColor: base.colorScheme.onError,
                ),
              ),
              outlinedButtonTheme: OutlinedButtonThemeData(
                style: OutlinedButton.styleFrom(foregroundColor: red),
              ),
              segmentedButtonTheme: const SegmentedButtonThemeData(),
            ),
      child: CallbackShortcuts(
        bindings: {
          for (final item in modes)
            SingleActivator(item.shortcut, alt: true): () => select(item),
        },
        child: Focus(
          focusNode: focus,
          autofocus: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header(context, active, modes),
              Expanded(
                child: IndexedStack(
                  index: active.index,
                  sizing: StackFit.expand,
                  children: [
                    for (final item in _Entry.values)
                      ExcludeFocus(
                        excluding: active != item,
                        child: TickerMode(
                          enabled: active == item,
                          child: opened.contains(item) && modes.contains(item)
                              ? form(item)
                              : const SizedBox.shrink(),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget header(BuildContext context, _Entry active, List<_Entry> modes) {
    final desktop = widget.desktop;
    final green = active == _Entry.expense
        ? Theme.of(context).colorScheme.error
        : Theme.of(context).colorScheme.primary;
    final title = widget.editing ? 'تعديل السجل' : active.title;
    final bar = Container(
      key: desktop ? null : const Key('mobile-visit-header'),
      height: desktop ? 58 : 62,
      color: desktop
          ? (active == _Entry.expense ? green : BrandColors.brand700)
          : active == _Entry.expense
          ? green.withValues(alpha: .06)
          : null,
      padding: EdgeInsetsDirectional.only(start: desktop ? 18 : 14, end: 6),
      child: LayoutBuilder(
        builder: (context, box) {
          final wide = desktop && box.maxWidth >= 720;
          final full = box.maxWidth >= 370 || modes.length == 1;
          return Row(
            children: [
              if (desktop)
                const Padding(
                  padding: EdgeInsetsDirectional.only(end: 10),
                  child: Icon(
                    Icons.drag_indicator_rounded,
                    color: Colors.white54,
                    size: 17,
                  ),
                ),
              if (full) ...[
                Icon(
                  active.icon,
                  color: desktop ? BrandColors.goldLight : green,
                  size: 23,
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      title,
                      key: desktop ? const Key('dock-title') : null,
                      maxLines: 1,
                      style: TextStyle(
                        color: desktop ? Colors.white : green,
                        fontWeight: FontWeight.w800,
                        fontSize: 18,
                      ),
                    ),
                  ),
                ),
              ),
              if (modes.length > 1) ...[
                const SizedBox(width: 6),
                switcher(active, modes, wide, green),
                SizedBox(width: wide ? 20 : 4),
              ],
              if (wide)
                const Text(
                  'Esc',
                  style: TextStyle(color: Colors.white70, fontSize: 12),
                ),
              IconButton(
                key: Key(desktop ? 'dock-close' : 'mobile-visit-close'),
                tooltip: desktop ? 'إغلاق (Esc)' : 'إغلاق',
                onPressed: () {
                  if (!busy) widget.onClose();
                },
                icon: Icon(
                  Icons.close_rounded,
                  color: desktop
                      ? Colors.white
                      : Theme.of(context).colorScheme.onSurfaceVariant,
                  size: 22,
                ),
              ),
            ],
          );
        },
      ),
    );
    if (!desktop) return bar;
    return MouseRegion(
      cursor: SystemMouseCursors.grab,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanUpdate: (e) => widget.onDrag?.call(e.delta),
        onPanEnd: (_) => widget.onDragEnd?.call(),
        child: bar,
      ),
    );
  }

  Widget switcher(_Entry active, List<_Entry> modes, bool wide, Color green) {
    final desktop = widget.desktop;
    final width = wide ? 132.0 : 44.0;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: desktop
            ? Colors.white.withValues(alpha: .13)
            : green.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(15),
      ),
      child: SizedBox(
        height: 40,
        width: width * modes.length,
        child: Stack(
          children: [
            AnimatedAlign(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              alignment: AlignmentDirectional(
                -1 + 2 * modes.indexOf(active) / (modes.length - 1),
                0,
              ),
              child: Container(
                width: width,
                decoration: BoxDecoration(
                  color: desktop ? Colors.white : green,
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x2212382B),
                      blurRadius: 5,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
              ),
            ),
            Row(
              children: [
                for (final item in modes)
                  Expanded(
                    child: Semantics(
                      selected: active == item,
                      button: true,
                      label: item.title,
                      child: Tooltip(
                        message: '${item.title}  Alt+${item.index + 1}',
                        child: Material(
                          type: MaterialType.transparency,
                          child: InkWell(
                            key: Key('entry-${item.name}'),
                            borderRadius: BorderRadius.circular(12),
                            onTap: () => select(item),
                            child: Center(
                              child: Builder(
                                builder: (context) {
                                  final color = desktop
                                      ? (active == item ? green : Colors.white)
                                      : (active == item ? Colors.white : green);
                                  return Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(item.icon, size: 21, color: color),
                                      if (wide) ...[
                                        const SizedBox(width: 6),
                                        Flexible(
                                          child: FittedBox(
                                            fit: BoxFit.scaleDown,
                                            child: Text(
                                              item.title,
                                              style: TextStyle(
                                                color: color,
                                                fontSize: 13,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
