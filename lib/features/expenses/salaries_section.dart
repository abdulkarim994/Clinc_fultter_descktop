/// قسم «الرواتب» داخل شاشة المصروفات.
///
///  الموظفون برواتبهم الأساسية، وسحوبات مؤرّخة تُخصم من راتب الشهر، والمتبقّي
///  يُحسب ويُعرض شهرياً (يصفّر مطلع كل شهر). السحب فوق المتبقّي ممنوع
///  ([validateWithdrawal]). كل فعلٍ مالي يُسجَّل في سجلّ التدقيق.
///
///  البيانات غير تفاعلية (مستودعات خام)، فنعيد القراءة عند كل بناء ونحرّك
///  [expensesRefreshProvider] بعد كل تعديل ليُعاد بناء الشاشة ورأس الإجمالي.
library;

import '../../core/widgets/money_input.dart';
import '../../core/theme/phone_glass_theme.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
// م201 — StateProvider يسكن legacy.dart في هذه النسخة (كما في
// expenses_screen.dart المجاور).
import 'package:flutter_riverpod/legacy.dart';

import '../../app/providers.dart';
import '../../core/utils/exclusive_action.dart';
import '../../core/utils/js_compat.dart' show getCurrentDate, jsNumOr0;
import '../../core/utils/uid.dart' show genId;
import '../desktop/desktop_gate.dart' show isDesktopUi;
import '../desktop/widgets/desktop_dialogs.dart' show showDesktopSideSheet;
import '../records/day_close_store.dart' show confirmClosedDayWrite;
import '../staff/staff_gate.dart'
    show gateStaff, requestAdminSignature, staffAllowed;
// م201 — العمليات المالية الحسّاسة للإدارة وحدها (قرار المالك). والقاعدة
// المتبعة في التطبيق: `staffIsAdmin(u) || u == null` — والغياب هو الوضع
// الفردي أي المالك نفسه.
import '../staff/staff_session.dart' show kCurrentStaff, staffIsAdmin;
import '../staff/staff_store.dart' show StaffStore;
// م209 — الربطُ الصريح بين موظف الرواتب وحساب الدخول: منطقٌ واحد يقرؤه
// الهاتفُ والكمبيوتر، والمطابقةُ بالاسم نزلت إلى رتبة الاقتراح.
import '../staff/staff_employee_link.dart'
    show StaffEmployeeLink, StaffLinkStatus;
import '../../data/audit/audit_trail.dart' show recordAudit;
import '../../data/repositories/repositories.dart' show Repositories;
import 'expenses_screen.dart' show expensesRefreshProvider;
import 'payment_picker.dart';
import 'salaries_logic.dart';
import '../staff/staff_session.dart' show staffCreatedBy;
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../settings/readonly_notice.dart' show blockedByReadOnly;

String _money(num v) => v.toStringAsFixed(2);
double _numOf(Object? v) => jsNumOr0(v);

/// لقطةُ راتبٍ محسوبة وفق السياسة النشطة (تصفير شهري / ترحيل).
class _SalaryView {
  const _SalaryView({
    required this.base,
    required this.accrued,
    required this.withdrawnThisMonth,
    required this.shownWithdrawn,
    required this.remaining,
    required this.months,
    required this.startMonth,
  });

  final double base; // الراتب الشهري الأساسي
  final double accrued; // المستحقّ (base في التصفير، base×أشهر في الترحيل)
  final double withdrawnThisMonth; // مسحوب الشهر الحالي
  final double shownWithdrawn; // المعروض (شهري/تراكمي حسب السياسة)
  final double remaining; // المتبقّي وفق السياسة
  final int months; // أشهر الاستحقاق منذ الانضمام
  final String startMonth; // شهر انضمام الموظف (YYYY-MM)
}

/// يحسب لقطة راتب موظفٍ للشهر [month] وفق سياسة [carryover].
_SalaryView _salaryView(
    Repositories repos, bool carryover, String month, Map<String, Object?> e) {
  final base = _numOf(e['base_salary']);
  final id = '${e['id']}';
  final created = '${e['created_at'] ?? ''}';
  final startMonth = created.length >= 7 ? created.substring(0, 7) : month;
  final months = monthsInclusive(startMonth, month);
  final withdrawnThisMonth = repos.expenses.salaryWithdrawn(month, id);
  final cumulative = repos.expenses.salaryWithdrawnThrough(month, id);
  final remaining = salaryRemainingPolicy(
    carryover: carryover,
    baseSalary: base,
    withdrawnThisMonth: withdrawnThisMonth,
    monthsElapsed: months,
    cumulativeWithdrawn: cumulative,
  );
  return _SalaryView(
    base: base,
    accrued: carryover ? base * months : base,
    withdrawnThisMonth: withdrawnThisMonth,
    shownWithdrawn: carryover ? cumulative : withdrawnThisMonth,
    remaining: remaining,
    months: months,
    startMonth: startMonth,
  );
}

/// م201 — «إظهار الموقوفين» — حالةُ عرضٍ محلية للجلسة (لا تُخزَّن ولا
/// تُزامَن: قرارُ عرضٍ لحظي كنظير «إظهار المؤرشفين» في المرضى).
final showSuspendedEmployeesProvider = StateProvider<bool>((ref) => false);

class SalariesSection extends ConsumerWidget {
  const SalariesSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(expensesRefreshProvider); // إعادة البناء بعد أي تعديل
    final month = ref.watch(selectedMonthProvider);
    final carryover = ref.watch(appConfigProvider)['salaryCarryover'] == true;
    final repos = ref.watch(reposProvider);
    // م201 — العملُ اليومي يرى النشطين وحدهم؛ والإدارةُ وحدها تُظهر
    // الموقوفين. وإيقافٌ بلا سبيلٍ للوصول إليه فخٌّ لا ميزة.
    final showSuspended =
        _isAdminUser && ref.watch(showSuspendedEmployeesProvider);
    final employees = repos.employees.getAllSorted(
      includeInactive: showSuspended,
    );
    final suspendedCount = repos.employees.getSuspended().length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
          child: Row(
            children: [
              Text('الموظفون (${employees.length})',
                  style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: GlassColors.of(context).brandText)),
              const Spacer(),
              // م201 — عدّادُ الموقوفين ومفتاحُ إظهارهم (للإدارة وحدها).
              if (_isAdminUser && suspendedCount > 0)
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: TextButton.icon(
                    key: const Key('emp-show-suspended'),
                    onPressed: () => ref
                        .read(showSuspendedEmployeesProvider.notifier)
                        .state = !showSuspended,
                    icon: Icon(
                        showSuspended
                            ? Icons.visibility_off_rounded
                            : Icons.visibility_rounded,
                        size: 16),
                    label: Text(
                      showSuspended
                          ? 'إخفاء الموقوفين'
                          : 'الموقوفون ($suspendedCount)',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
                ),
              // م201 — إضافةُ موظفٍ للإدارة فقط (كانت بمفتاح عرض الرواتب).
              if (_isAdminUser)
              FilledButton.icon(
                key: const Key('emp-add'),
                style: FilledButton.styleFrom(
                    backgroundColor: GlassColors.of(context).brand,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 8)),
                onPressed: () => _employeeDialog(context, ref),
                icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
                label: const Text('موظف'),
              ),
            ],
          ),
        ),
        Expanded(
          child: employees.isEmpty
              ? _empty(context, month)
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(14, 6, 14, 20),
                  itemCount: employees.length,
                  itemBuilder: (_, i) {
                    final e = employees[i];
                    final v = _salaryView(repos, carryover, month, e);
                    return _EmployeeCard(
                      suspended: repos.employees.isSuspended(e),
                      name: '${e['name'] ?? '—'}',
                      role: '${e['role'] ?? ''}',
                      base: v.base,
                      withdrawn: v.shownWithdrawn,
                      remaining: v.remaining,
                      carryover: carryover,
                      // م121 — بلا صلاحية الرواتب: المسحوب فقط.
                      showSalary: staffAllowed('salaries.view'),
                      onTap: () => _openEmployeeSheet(context, ref, e),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _empty(BuildContext context, String month) => Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.groups_rounded, size: 46, color: GlassColors.of(context).faint),
              const SizedBox(height: 12),
              Text('لا يوجد موظفون بعد',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                      color: GlassColors.of(context).brandText)),
              const SizedBox(height: 6),
              Text('أضف موظفاً براتبه الأساسي لتتمكّن من تسجيل سحوباته الشهرية.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 12.5, height: 1.6, color: GlassColors.of(context).mut)),
            ],
          ),
        ),
      );

  // ── تفصيل الموظف: سحوبات الشهر + إجراءات ───────────────────────────────
  void _openEmployeeSheet(BuildContext context, WidgetRef ref, Map<String, Object?> emp) {
    final id = '${emp['id']}';
    // نسخة الكمبيوتر: نفس المحتوى في درج جانبي (Side Sheet) بدل الورقة
    // السفلية القابلة للسحب — مسار الهاتف كما هو حرفياً.
    final desk = isDesktopUi(context);
    Widget sheetContent(BuildContext sheetCtx) => Consumer(
        builder: (ctx, ref2, _) {
          ref2.watch(expensesRefreshProvider);
          final month = ref2.watch(selectedMonthProvider);
          final repos = ref2.watch(reposProvider);
          final carryover =
              ref2.watch(appConfigProvider)['salaryCarryover'] == true;
          final v = _salaryView(repos, carryover, month, emp);
          final remaining = v.remaining;
          final draws = repos.expenses.salaryWithdrawals(month, id);
          Widget list(ScrollController? scroll) => ListView(
              controller: scroll,
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
              children: [
                if (!desk)
                  Center(
                    child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                            color: GlassColors.of(context).line,
                            borderRadius: BorderRadius.circular(2))),
                  ),
                if (!desk) const SizedBox(height: 12),
                Text('${emp['name'] ?? '—'}',
                    style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                        color: GlassColors.of(context).brandText)),
                if ('${emp['role'] ?? ''}'.trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text('${emp['role']}',
                        style:
                            TextStyle(fontSize: 12.5, color: GlassColors.of(context).mut)),
                  ),
                // م209 — سطرُ حساب الدخول المرتبط (ورقةٌ واحدة للمنصّتين).
                _loginLinkTile(ctx, ref2, emp),
                const SizedBox(height: 12),
                _StatRow(
                    base: v.accrued,
                    withdrawn: v.shownWithdrawn,
                    remaining: remaining,
                    showSalary: staffAllowed('salaries.view')),
                if (carryover)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                        'ترحيل مُفعَّل — المتبقّي تراكمي منذ ${v.startMonth} (${v.months} شهر).',
                        style:
                            TextStyle(fontSize: 11, color: GlassColors.of(context).mut)),
                  ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        key: const Key('emp-withdraw'),
                        style: FilledButton.styleFrom(
                            backgroundColor: GlassColors.of(context).brand,
                            foregroundColor: Colors.white),
                        onPressed: remaining > 0
                            ? () => _withdrawDialog(
                                ctx, ref2, emp, month, remaining)
                            : null,
                        icon: const Icon(Icons.payments_rounded, size: 18),
                        label: Text(remaining > 0 ? 'سحب من الراتب' : 'لا متبقٍّ'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    // م201 — تعديلُ الموظف (وراتبه) **للإدارة فقط** بقرار
                    // المالك: «لا تسمح للموظف العادي بتعديل رواتبهم».
                    // وكان محكوماً بمفتاح `salaries.view` — أي مفتاحِ
                    // **عرضٍ** يحرس كتابة.
                    if (_isAdminUser)
                      IconButton(
                        key: const Key('emp-edit'),
                        tooltip: 'تعديل الموظف',
                        onPressed: () =>
                            _employeeDialog(ctx, ref2, existing: emp),
                        icon: Icon(Icons.edit_rounded,
                            color: (GlassColors.active(context) ? GlassColors.of(context).brandIcon : GlassColors.of(context).brand)),
                      ),
                    // م201 — الإيقافُ هو الفعلُ الأساسي، والحذفُ مُبعَدٌ
                    // في قائمةٍ فرعية: «اجعل إيقاف الموظف هو الخيار
                    // المفضّل… ولا تستخدم الحذف إلا عندما يريد المدير
                    // فعلياً إزالة الموظف».
                    if (_isAdminUser)
                      ref2.watch(reposProvider).employees.isSuspended(emp)
                          ? IconButton(
                              key: const Key('emp-reactivate'),
                              tooltip: 'إعادة تفعيل',
                              onPressed: () => _reactivateEmployee(
                                  ctx, ref2, emp, sheetCtx),
                              icon: Icon(
                                  Icons.play_circle_outline_rounded,
                                  color: (GlassColors.active(context) ? GlassColors.of(context).brandIcon : GlassColors.of(context).brand)),
                            )
                          : IconButton(
                              key: const Key('emp-suspend'),
                              tooltip: 'إيقاف الموظف',
                              onPressed: () =>
                                  _suspendEmployee(ctx, ref2, emp, sheetCtx),
                              icon: Icon(Icons.pause_circle_outline,
                                  color: GlassColors.of(context).goldDark),
                            ),
                    if (_isAdminUser)
                      PopupMenuButton<String>(
                        key: const Key('emp-more'),
                        tooltip: 'المزيد',
                        icon: Icon(Icons.more_vert_rounded,
                            color: GlassColors.of(context).mut),
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: 'delete',
                            child: Text('حذف الموظف نهائياً',
                                style: TextStyle(
                                    fontSize: 12.5, color: GlassColors.of(context).red)),
                          ),
                        ],
                        onSelected: (v) {
                          if (v == 'delete') {
                            _deleteEmployee(ctx, ref2, emp, sheetCtx);
                          }
                        },
                      ),
                  ],
                ),
                const Divider(height: 28),
                Text('سحوبات $month (${draws.length})',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: GlassColors.of(context).brandText)),
                const SizedBox(height: 6),
                if (draws.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 18),
                    child: Text('لا سحوبات في هذا الشهر.',
                        textAlign: TextAlign.center,
                        style:
                            TextStyle(fontSize: 12.5, color: GlassColors.of(context).mut)),
                  )
                else
                  for (final w in draws)
                    _WithdrawalRow(
                      amount: _numOf(w['amount']),
                      // م115 — طريقة الدفع بجانب قيمة السحب (الفارغ = كاش).
                      pay: '${w['payment'] ?? ''}'.trim().isEmpty
                          ? 'كاش'
                          : '${w['payment']}'.trim(),
                      date: '${w['date'] ?? ''}',
                      note: '${w['note'] ?? ''}',
                      // م121 — الزر يختفي كلياً بلا صلاحية الحذف
                      // (والحذف نفسه يتطلب توقيع الإدارة).
                      onDelete: staffAllowed('expenses.delete')
                          ? () => _deleteWithdrawal(ctx, ref2, w)
                          : null,
                    ),
              ],
            );
          if (desk) return list(null);
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: .7,
            maxChildSize: .95,
            builder: (_, scroll) => list(scroll),
          );
        },
      );
    if (desk) {
      showDesktopSideSheet<void>(
        context,
        title: 'موظف الرواتب — ${emp['name'] ?? '—'}',
        width: 480,
        builder: sheetContent,
      );
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: GlassColors.of(context).surface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: sheetContent,
    );
  }

  // ── إضافة/تعديل موظف ───────────────────────────────────────────────────
  Future<void> _employeeDialog(BuildContext context, WidgetRef ref,
      {Map<String, Object?>? existing})=>
    runExclusive(context,'payroll',()=>_employeeDialogImpl(context,ref,existing:existing));

  Future<void> _employeeDialogImpl(BuildContext context, WidgetRef ref,
      {Map<String, Object?>? existing}) async {
    // م373 — وضعُ القراءة (اشتراكٌ منتهٍ) ⇒ إشعارٌ يشرح ويدلّ على التجديد،
    // بدل زرٍّ يُضغط فلا يحدث شيء.
    if (blockedByReadOnly(context, ref)) return;
    // م201 — إضافةُ الموظفين وتعديلُ رواتبهم **للإدارة فقط** (قرار المالك).
    // كانت محكومةً بـ`salaries.view` — مفتاحُ عرضٍ يحرس كتابة، فموظفٌ يملك
    // رؤيةَ الرواتب كان يملك تعديلَها.
    if (!_adminOnly(context)) return;
    final nameC = TextEditingController(text: '${existing?['name'] ?? ''}');
    final roleC = TextEditingController(text: '${existing?['role'] ?? ''}');
    final salaryC = TextEditingController(
        text: existing == null ? '' : _numOf(existing['base_salary']).toString());
    final editing = existing != null;

    final epoch=ref.read(accountEpochProvider);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: Text(editing ? 'تعديل موظف' : 'موظف جديد'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const Key('emp-name'),
              controller: nameC,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'الاسم'),
            ),
            TextField(
              controller: roleC,
              decoration:
                  const InputDecoration(labelText: 'الوظيفة (تمريض/إداري…)'),
            ),
            TextField(
              key: const Key('emp-salary'),
              controller: salaryC,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration:
                  const InputDecoration(labelText: 'الراتب الأساسي الشهري'),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dctx, false),
              child: const Text('إلغاء')),
          FilledButton(
              key: const Key('emp-save'),
              onPressed: () {
                if (!checkMoneyInput(dctx, [salaryC.text])) return;
                if(ModalRoute.of(dctx)?.isCurrent!=true) return;
                Navigator.pop(dctx, true);
              },
              child: const Text('حفظ')),
        ],
      ),
    );
    if (ok != true || !context.mounted || epoch!=ref.read(accountEpochProvider)) return;
    final name = nameC.text.trim();
    if (name.isEmpty) return;
    final salary = jsNumOr0(salaryC.text.trim());
    final repos = ref.read(reposProvider);
    final id = editing ? '${existing['id']}' : genId();
    repos.employees.upsertLocal({
      'id': id,
      'name': name,
      'role': roleC.text.trim(),
      'base_salary': salary,
      'active': 1,
      if (!editing) 'sort': DateTime.now().millisecondsSinceEpoch % 100000000,
    }, base: existing);
    recordAudit(repos.db,
        action: editing ? 'employee.edit' : 'employee.add',
        entity: 'employees',
        entityId: id,
        detail: {'base_salary': salary});
    ref.read(expensesRefreshProvider.notifier).state++;
  }

  /// م209 — سطرُ «حساب الدخول» في ورقة موظف الرواتب.
  ///
  ///  يظهر فقط حين يكون نظامُ الحسابات مُفعَّلاً (وإلا فالوضعُ فرديٌّ ولا
  ///  معنى للربط). ويقول الحقيقةَ كما هي: مرتبطٌ بمن، أو غيرُ مرتبط ومعه
  ///  عددُ الاقتراحات بالاسم إن وُجدت. والربطُ للإدارة وحدها.
  Widget _loginLinkTile(
      BuildContext context, WidgetRef ref, Map<String, Object?> emp) {
    final repos = ref.watch(reposProvider);
    final store = StaffStore(repos.settings);
    if (!store.hasAnyUser) return const SizedBox.shrink();
    final link = StaffEmployeeLink(store);
    final id = '${emp['id'] ?? ''}';
    final acc = link.staffForEmployee(id);
    final suggested =
        acc == null ? link.suggestForEmployee('${emp['name'] ?? ''}') : const [];

    final String label;
    if (acc != null) {
      final un = '${acc['username'] ?? ''}'.trim();
      final susp = acc['active'] == false ? ' — موقوف' : '';
      label = 'حساب الدخول: ${acc['name'] ?? ''}'
          '${un.isEmpty ? '' : ' ($un)'}$susp';
    } else if (suggested.isNotEmpty) {
      label = 'حساب الدخول: غير مرتبط — يوجد حسابٌ باسمٍ مطابق';
    } else {
      label = 'حساب الدخول: غير مرتبط';
    }

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        children: [
          Icon(
            acc != null
                ? Icons.link_rounded
                : Icons.link_off_rounded,
            size: 16,
            color: acc != null ? GlassColors.of(context).brand : GlassColors.of(context).mut,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              label,
              key: const Key('emp-login-link-label'),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: acc != null ? GlassColors.of(context).brandText : GlassColors.of(context).mut,
              ),
            ),
          ),
          if (_isAdminUser)
            TextButton(
              key: const Key('emp-login-link'),
              onPressed: () => _linkLoginDialog(context, ref, emp),
              child: Text(acc != null ? 'تغيير' : 'ربط',
                  style: const TextStyle(fontSize: 12)),
            ),
        ],
      ),
    );
  }

  /// م209 — اختيارُ حساب الدخول المرتبط (أو فكُّ الربط).
  ///
  ///  الاختيارُ صريحٌ من قائمة الحسابات غيرِ المحجوزة، ولا يُكتب إلا حقلُ
  ///  الربط: لا صلاحيةَ تتغير ولا كلمةَ مرورٍ تُمَس ولا حسابَ يُوقَف.
  Future<void> _linkLoginDialog(BuildContext context, WidgetRef ref,
      Map<String, Object?> emp)=>
    runExclusive(context,'payroll',()=>_linkLoginDialogImpl(context,ref,emp));

  Future<void> _linkLoginDialogImpl(BuildContext context, WidgetRef ref,
      Map<String, Object?> emp) async {
    // م373 — وضعُ القراءة (اشتراكٌ منتهٍ) ⇒ إشعارٌ يشرح ويدلّ على التجديد،
    // بدل زرٍّ يُضغط فلا يحدث شيء.
    if (blockedByReadOnly(context, ref)) return;
    if (!_adminOnly(context)) return;
    final repos = ref.read(reposProvider);
    final store = StaffStore(repos.settings);
    final link = StaffEmployeeLink(store);
    final id = '${emp['id'] ?? ''}';
    final options = link.selectableFor(id);
    final current = link.staffForEmployee(id);
    var chosen = current == null ? null : '${current['id']}';

    final epoch=ref.read(accountEpochProvider);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => StatefulBuilder(
        builder: (c, setLocal) => AlertDialog(
          key: const Key('emp-link-dialog'),
          title: const Text('ربط حساب الدخول', style: TextStyle(fontSize: 16)),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'اربط «${emp['name'] ?? ''}» بحساب دخوله ليتبعه الإيقافُ '
                  'وإعادةُ التفعيل بلا اعتمادٍ على تطابق الاسم.',
                  style: const TextStyle(fontSize: 12.5, height: 1.7),
                ),
                const SizedBox(height: 8),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      // اختيارٌ واحد بعلامةٍ ظاهرة — لا `Radio` (مهجورةٌ
                      // في هذه النسخة لصالح `RadioGroup`، ولا نظير لها
                      // في المشروع فلا نُدخل نمطاً جديداً لسطرين).
                      ListTile(
                        key: const Key('emp-link-none'),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        onTap: () => setLocal(() => chosen = null),
                        leading: Icon(
                          chosen == null
                              ? Icons.radio_button_checked
                              : Icons.radio_button_unchecked,
                          size: 18,
                          color: chosen == null
                              ? GlassColors.of(context).brand
                              : GlassColors.of(context).mut,
                        ),
                        title: const Text('بلا ربط',
                            style: TextStyle(fontSize: 12.5)),
                      ),
                      for (final u in options)
                        ListTile(
                          key: Key('emp-link-${u['id']}'),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          onTap: () => setLocal(() => chosen = '${u['id']}'),
                          leading: Icon(
                            chosen == '${u['id']}'
                                ? Icons.radio_button_checked
                                : Icons.radio_button_unchecked,
                            size: 18,
                            color: chosen == '${u['id']}'
                                ? GlassColors.of(context).brand
                                : GlassColors.of(context).mut,
                          ),
                          title: Text(
                            '${u['name'] ?? ''} (${u['username'] ?? ''})'
                            '${u['active'] == false ? ' — موقوف' : ''}',
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                      if (options.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Text(
                            'كلُّ الحسابات مرتبطةٌ بموظفين آخرين.',
                            style: TextStyle(
                                fontSize: 12, color: GlassColors.of(context).mut),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dctx, false),
                child: const Text('إلغاء')),
            FilledButton(
                key: const Key('emp-link-ok'),
                onPressed: () => Navigator.pop(dctx, true),
                child: const Text('حفظ')),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted || epoch!=ref.read(accountEpochProvider)) return;

    final before = current == null ? null : '${current['id']}';
    if (chosen == before) return;
    if (before != null) link.unlink(before);
    var failed = false;
    if (chosen != null) {
      final res = link.link(chosen!, id);
      failed = !res.ok;
      if (failed && res.status == StaffLinkStatus.employeeTaken) {
        // لا يقع عملياً (القائمةُ مُصفّاة) — لكن سباقَ مزامنةٍ قد يسبقنا.
        if (context.mounted) {
          showAppToast(context, 'هذا الحساب ارتبط بموظفٍ آخر قبل قليل');
        }
      }
    }
    if (!failed) {
      recordAudit(repos.db,
          action: chosen == null ? 'employee.unlink' : 'employee.link',
          entity: 'employees',
          entityId: id,
          detail: {'staff': chosen ?? '', 'was': before ?? ''});
    }
    ref.read(expensesRefreshProvider.notifier).state++;
  }

  /// م201 — **إيقافُ الموظف** (الخيار المفضَّل بقرار المالك).
  ///
  ///  «اجعل إيقاف الموظف هو الخيار المفضّل للحفاظ على السجل التاريخي».
  ///  والإيقاف يُخفيه من العمل اليومي ويُبقي كلَّ شيء: رواتبَه ومسحوباتِه
  ///  وسجلَّه المالي. وهو مُزامَنٌ فيسري على الأجهزة كلها.
  ///
  ///  م209 — ويتبعه حسابُ الدخول **المرتبطُ صراحةً** إن وُجد، فيُعلَّم
  ///  مربّعُه سلفاً لأن المالك قرّر الربطَ مرةً واحدة. وإن لم يكن مرتبطاً
  ///  فالمطابقةُ بالاسم (مُطبَّعةً عربياً) تُعرض **اقتراحاً غيرَ مُعلَّم**
  ///  يُصرَّح بأنه تخمين — لا رابطاً خفياً ولا فعلاً صامتاً.
  Future<void> _suspendEmployee(BuildContext context, WidgetRef ref,
      Map<String, Object?> emp, BuildContext sheetCtx)=>
    runExclusive(context,'payroll',()=>_suspendEmployeeImpl(context,ref,emp,sheetCtx));

  Future<void> _suspendEmployeeImpl(BuildContext context, WidgetRef ref,
      Map<String, Object?> emp, BuildContext sheetCtx) async {
    // م373 — وضعُ القراءة (اشتراكٌ منتهٍ) ⇒ إشعارٌ يشرح ويدلّ على التجديد،
    // بدل زرٍّ يُضغط فلا يحدث شيء.
    if (blockedByReadOnly(context, ref)) return;
    if (!_adminOnly(context)) return;
    final repos = ref.read(reposProvider);
    final id = '${emp['id']}';
    final w = repos.expenses.salaryWithdrawalsAll(id);
    final store = StaffStore(repos.settings);
    final follower = store.hasAnyUser
        ? StaffEmployeeLink(store).followerFor(emp, wantActive: true)
        : (account: null, explicit: false);
    final loginAcc = follower.account;
    var alsoLogin = loginAcc != null && follower.explicit;

    final epoch=ref.read(accountEpochProvider);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => StatefulBuilder(
        builder: (c, setLocal) => AlertDialog(
          key: const Key('emp-suspend-dialog'),
          title: const Text('إيقاف الموظف', style: TextStyle(fontSize: 16)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'يختفي «${emp['name'] ?? ''}» من قائمة الموظفين النشطة ومن '
                'العمل اليومي، وتبقى بياناته كلها: راتبه وسحوباته وسجله '
                'المالي. ويمكن إعادة تفعيله في أي وقت.',
                style: const TextStyle(fontSize: 12.5, height: 1.7),
              ),
              if (w.count > 0) ...[
                const SizedBox(height: 8),
                Text(
                  'له ${w.count} ${w.count == 1 ? 'سحب' : 'سحوبات'} '
                  'بمجموع ${_money(w.total)} — تبقى كما هي في السجل المالي.',
                  key: const Key('emp-suspend-draws'),
                  style: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w800),
                ),
              ],
              if (loginAcc != null) ...[
                const SizedBox(height: 6),
                CheckboxListTile(
                  key: const Key('emp-suspend-login'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: alsoLogin,
                  onChanged: (v) => setLocal(() => alsoLogin = v == true),
                  title: Text(
                    follower.explicit
                        ? 'إيقاف حساب الدخول المرتبط '
                            '«${loginAcc['name'] ?? ''}» أيضاً'
                        : 'إيقاف حساب الدخول «${loginAcc['name'] ?? ''}» أيضاً',
                    style: const TextStyle(fontSize: 12),
                  ),
                  subtitle: Text(
                    follower.explicit
                        ? 'فلا يظهر في نظام الصلاحيات ولا يستطيع الدخول.'
                        : 'تطابقٌ بالاسم لا ربطٌ صريح — تحقّق قبل التعليم.',
                    style: const TextStyle(fontSize: 10.5),
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dctx, false),
                child: const Text('إلغاء')),
            FilledButton(
                key: const Key('emp-suspend-ok'),
                onPressed: () => Navigator.pop(dctx, true),
                child: const Text('إيقاف')),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted || epoch!=ref.read(accountEpochProvider)) return;
    repos.employees.setActive(id, false);
    if (alsoLogin && loginAcc != null) {
      store.setActive('${loginAcc['id']}', false);
    }
    recordAudit(repos.db,
        action: 'employee.suspend',
        entity: 'employees',
        entityId: id,
        detail: {
          'withdrawals': w.count,
          'login': alsoLogin,
          'linked': follower.explicit,
        });
    ref.read(expensesRefreshProvider.notifier).state++;
    if (sheetCtx.mounted) Navigator.pop(sheetCtx);
  }

  /// م201 — إعادةُ تفعيل موظفٍ موقوف (ومعه حسابُ دخوله إن اختار المدير).
  ///
  ///  م209 — والحسابُ يُعرف بالربط الصريح أولاً كما في الإيقاف تماماً.
  Future<void> _reactivateEmployee(BuildContext context, WidgetRef ref,
      Map<String, Object?> emp, BuildContext sheetCtx)=>
    runExclusive(context,'payroll',()=>_reactivateEmployeeImpl(context,ref,emp,sheetCtx));

  Future<void> _reactivateEmployeeImpl(BuildContext context, WidgetRef ref,
      Map<String, Object?> emp, BuildContext sheetCtx) async {
    // م373 — وضعُ القراءة (اشتراكٌ منتهٍ) ⇒ إشعارٌ يشرح ويدلّ على التجديد،
    // بدل زرٍّ يُضغط فلا يحدث شيء.
    if (blockedByReadOnly(context, ref)) return;
    if (!_adminOnly(context)) return;
    final repos = ref.read(reposProvider);
    final id = '${emp['id']}';
    final name = '${emp['name'] ?? ''}'.trim();
    final store = StaffStore(repos.settings);
    final follower = store.hasAnyUser
        ? StaffEmployeeLink(store).followerFor(emp, wantActive: false)
        : (account: null, explicit: false);
    final loginAcc = follower.account;
    var alsoLogin = loginAcc != null && follower.explicit;
    final epoch=ref.read(accountEpochProvider);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => StatefulBuilder(
        builder: (c, setLocal) => AlertDialog(
          key: const Key('emp-reactivate-dialog'),
          title: const Text('إعادة تفعيل', style: TextStyle(fontSize: 16)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('يعود «$name» إلى قائمة الموظفين النشطة كما كان.',
                  style: const TextStyle(fontSize: 12.5, height: 1.7)),
              if (loginAcc != null)
                CheckboxListTile(
                  key: const Key('emp-reactivate-login'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: alsoLogin,
                  onChanged: (v) => setLocal(() => alsoLogin = v == true),
                  title: Text(
                      'إعادة تفعيل حساب الدخول '
                      '«${loginAcc['name'] ?? ''}» أيضاً',
                      style: const TextStyle(fontSize: 12)),
                  subtitle: follower.explicit
                      ? null
                      : const Text(
                          'تطابقٌ بالاسم لا ربطٌ صريح — تحقّق قبل التعليم.',
                          style: TextStyle(fontSize: 10.5)),
                ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dctx, false),
                child: const Text('إلغاء')),
            FilledButton(
                key: const Key('emp-reactivate-ok'),
                onPressed: () => Navigator.pop(dctx, true),
                child: const Text('تفعيل')),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted || epoch!=ref.read(accountEpochProvider)) return;
    repos.employees.setActive(id, true);
    if (alsoLogin && loginAcc != null) {
      store.setActive('${loginAcc['id']}', true);
    }
    recordAudit(repos.db,
        action: 'employee.reactivate',
        entity: 'employees',
        entityId: id,
        detail: {'login': alsoLogin, 'linked': follower.explicit});
    ref.read(expensesRefreshProvider.notifier).state++;
    if (sheetCtx.mounted) Navigator.pop(sheetCtx);
  }

  /// م201 — حذفٌ **محميّ**: تنبيهٌ يعرض المبالغ، وتخييرٌ صريح في مصيرها،
  /// وحمايةُ ثلاث ثوانٍ من الضغط الخاطئ، وتوقيعُ إدارة.
  ///
  ///  ما كان قبله: حوارٌ واحد يقول «تبقى سحوباته كسجلٍّ تاريخي» بلا عددٍ
  ///  ولا مبلغ، ولا فحصٍ لوجود مسحوبات أصلاً، ولا توقيعِ إدارة — فحذفُ
  ///  موظفٍ له عشرون سحباً كان بضغطةٍ واحدة، بينما حذفُ **سحبٍ واحد**
  ///  يطلب توقيع الإدارة. القوةُ كانت على الصغير وغائبةً عن الكبير.
  ///
  ///  وثغرةٌ أخطر سُدَّت: الحذف ثم إعادة الإضافة كان يمنح معرّفاً جديداً
  ///  فتُصفَّر حصةُ السحب الشهرية التي وُجد `validateWithdrawal` لفرضها.
  ///  الإيقافُ يحفظ المعرّف فلا تُصفَّر — ولذلك هو الخيار المفضَّل.
  Future<void> _deleteEmployee(BuildContext context, WidgetRef ref,
      Map<String, Object?> emp, BuildContext sheetCtx)=>
    runExclusive(context,'payroll',()=>_deleteEmployeeImpl(context,ref,emp,sheetCtx));

  Future<void> _deleteEmployeeImpl(BuildContext context, WidgetRef ref,
      Map<String, Object?> emp, BuildContext sheetCtx) async {
    // م373 — وضعُ القراءة (اشتراكٌ منتهٍ) ⇒ إشعارٌ يشرح ويدلّ على التجديد،
    // بدل زرٍّ يُضغط فلا يحدث شيء.
    if (blockedByReadOnly(context, ref)) return;
    if (!_adminOnly(context)) return;
    if (!gateStaff(context, 'expenses.delete')) return;
    final repos = ref.read(reposProvider);
    final id = '${emp['id']}';
    final name = '${emp['name'] ?? ''}'.trim();
    final w = repos.expenses.salaryWithdrawalsAll(id);

    final choice = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dctx) => _DeleteEmployeeDialog(
        name: name,
        drawCount: w.count,
        drawTotal: _money(w.total),
      ),
    );
    if (choice == null || choice == 'cancel') return;
    if (!context.mounted) return;

    // توقيعُ الإدارة — نفس ما يُطلب لحذف سحبٍ واحد، فمن الأولى للموظف كله.
    final signer = await requestAdminSignature(
      context,
      repos.settings,
      repos.db,
      reason: w.count > 0
          ? 'حذف الموظف «$name» و${w.count} سحباً بمجموع ${_money(w.total)}'
              '${choice == 'purge' ? ' (مع حذف السحوبات)' : ' (مع الإبقاء عليها)'}'
          : 'حذف الموظف «$name»',
    );
    if (signer == null) return;

    repos.db.transaction(() {
      var count = 0;
      if (choice == 'purge') {
        for (final wid in repos.expenses.salaryWithdrawalIds(id)) {
          repos.expenses.delete(wid);
          count++;
        }
      }
      repos.employees.delete(id);
      recordAudit(repos.db,
          action: 'employee.delete',
          entity: 'employees',
          entityId: id,
          detail: {
            'withdrawals': w.count,
            'withdrawals_deleted': count,
            'signer': signer,
          });
    });
    ref.read(expensesRefreshProvider.notifier).state++;
    if (sheetCtx.mounted) Navigator.pop(sheetCtx); // أغلق التفصيل
  }

  /// م201 — هل المستخدم الحالي إدارة (أو المالك في الوضع الفردي)؟
  bool get _isAdminUser => kCurrentStaff == null || staffIsAdmin(kCurrentStaff);

  /// م201 — حارسُ «للإدارة فقط» (حذفُ الموظفين · تعديلُ الرواتب · حذفُ
  /// المسحوبات والمصروفات). الوضعُ الفردي (بلا نظام موظفين) هو المالك
  /// نفسه فيُسمح له — وهي القاعدة المتبعة في التطبيق كله.
  bool _adminOnly(BuildContext context) {
    final u = kCurrentStaff;
    if (u == null || staffIsAdmin(u)) return true;
    showAppToast(context, 'هذه العملية للإدارة فقط');
    return false;
  }

  // ── سحب من الراتب ──────────────────────────────────────────────────────
  Future<void> _withdrawDialog(BuildContext context, WidgetRef ref, Map<String, Object?> emp,
      String month, double remaining)=>
    runExclusive(context,'payroll',()=>_withdrawDialogImpl(context,ref,emp,month,remaining));

  Future<void> _withdrawDialogImpl(BuildContext context, WidgetRef ref, Map<String, Object?> emp,
      String month, double remaining) async {
    // م373 — وضعُ القراءة (اشتراكٌ منتهٍ) ⇒ إشعارٌ يشرح ويدلّ على التجديد،
    // بدل زرٍّ يُضغط فلا يحدث شيء.
    if (blockedByReadOnly(context, ref)) return;
    // م119 — تسجيل السحب ضمن صلاحية إضافة المصروفات.
    if (!gateStaff(context, 'expenses.add')) return;
    final amountC = TextEditingController();
    final noteC = TextEditingController();
    // التاريخ ضمن الشهر المختار: اليوم إن كان ضمنه، وإلا أوّل الشهر.
    final today = getCurrentDate();
    var date = today.startsWith(month) ? today : '$month-01';
    String? error;
    var payment = 'كاش';

    final epoch=ref.read(accountEpochProvider);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => StatefulBuilder(
        builder: (dctx, setLocal) => AlertDialog(
          title: Text('سحب من راتب ${emp['name'] ?? ''}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text('المتبقّي المتاح: ${_money(remaining)}',
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: GlassColors.of(context).brandText)),
              ),
              const SizedBox(height: 6),
              TextField(
                key: const Key('wd-amount'),
                controller: amountC,
                autofocus: true,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                    labelText: 'المبلغ', errorText: error),
              ),
              const SizedBox(height: 6),
              InkWell(
                onTap: () async {
                  final parts = month.split('-');
                  final y = int.parse(parts[0]);
                  final m = int.parse(parts[1]);
                  final first = DateTime(y, m, 1);
                  final last = DateTime(y, m + 1, 0);
                  final init = DateTime.tryParse(date) ?? first;
                  final picked = await showDatePicker(
                    context: dctx,
                    initialDate: init.isBefore(first)
                        ? first
                        : (init.isAfter(last) ? last : init),
                    firstDate: first,
                    lastDate: last,
                    helpText: 'تاريخ السحب',
                  );
                  if (picked != null) {
                    date = '${picked.year.toString().padLeft(4, '0')}-'
                        '${picked.month.toString().padLeft(2, '0')}-'
                        '${picked.day.toString().padLeft(2, '0')}';
                    setLocal(() {});
                  }
                },
                child: InputDecorator(
                  decoration: const InputDecoration(labelText: 'التاريخ'),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(date),
                      const Icon(Icons.calendar_month_rounded, size: 18),
                    ],
                  ),
                ),
              ),
              TextField(
                controller: noteC,
                decoration: const InputDecoration(labelText: 'ملاحظة (اختياري)'),
              ),
              PaymentPicker(
                value: payment,
                onChanged: (v) => setLocal(() => payment = v),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dctx, false),
                child: const Text('إلغاء')),
            FilledButton(
              key: const Key('wd-save'),
              onPressed: () {
                if (!checkMoneyInput(dctx, [amountC.text])) return;
                final amt = jsNumOr0(amountC.text.trim());
                final check =
                    validateWithdrawal(amount: amt, remaining: remaining);
                if (!check.ok) {
                  setLocal(() => error = check.error);
                  return;
                }
                if(ModalRoute.of(dctx)?.isCurrent!=true) return;
                Navigator.pop(dctx, true);
              },
              child: const Text('سحب'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted || epoch!=ref.read(accountEpochProvider)) return;
    final amt = jsNumOr0(amountC.text.trim());
    final repos = ref.read(reposProvider);
    // م117 — سحبٌ بتاريخ يومٍ مقفول؟ تنبيه ومتابعة بالتأكيد فقط.
    if (context.mounted &&
        !await confirmClosedDayWrite(context, repos.settings, date)) {
      return;
    }
    final wid = genId();
    repos.expenses.upsertLocal({
      'id': wid,
      'createdBy': ?staffCreatedBy(), // م120 — هوية المُدخِل
      'category': 'salary_withdrawal',
      'employee_id': '${emp['id']}',
      'title': '${emp['name'] ?? ''}',
      'amount': amt,
      'date': date,
      'payment': payment,
      'note': noteC.text.trim(),
    });
    recordAudit(repos.db,
        action: 'salary.withdraw',
        entity: 'expenses',
        entityId: wid,
        detail: {'employee_id': '${emp['id']}', 'amount': amt, 'month': month});
    ref.read(expensesRefreshProvider.notifier).state++;
  }

  Future<void> _deleteWithdrawal(
      BuildContext context, WidgetRef ref, Map<String, Object?> w)=>
    runExclusive(context,'payroll',()=>_deleteWithdrawalImpl(context,ref,w));

  Future<void> _deleteWithdrawalImpl(
      BuildContext context, WidgetRef ref, Map<String, Object?> w) async {
    // م373 — القراءة: انظر `_employeeDialog`.
    if (blockedByReadOnly(context, ref)) return;
    // م119 — حذف السحب صلاحية مستقلة + توقيع الإدارة (منع التلاعب).
    // م201 — وللإدارة فقط بقرار المالك: «لا تسمح للموظف العادي بحذف
    // المسحوبات». التوقيعُ كان يكفي حين يكون الموقّع إدارةً، لكن الزرَّ
    // نفسه كان ظاهراً لكل من يملك `expenses.delete`.
    if (!_adminOnly(context)) return;
    if (!gateStaff(context, 'expenses.delete')) return;
    final epoch=ref.read(accountEpochProvider);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: const Text('حذف السحب'),
        content: Text('حذف سحب بمبلغ ${_money(_numOf(w['amount']))}؟'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dctx, false),
              child: const Text('إلغاء')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: (GlassColors.active(context) ? const Color(0xFFB42345) : GlassColors.of(context).red)),
              onPressed: () => Navigator.pop(dctx, true),
              child: const Text('حذف')),
        ],
      ),
    );
    if (ok != true || !context.mounted || epoch!=ref.read(accountEpochProvider)) return;
    final repos = ref.read(reposProvider);
    // م117 — حذف سحبٍ بتاريخ يومٍ مقفول؟ تنبيه ومتابعة بالتأكيد فقط.
    if (context.mounted &&
        !await confirmClosedDayWrite(
            context, repos.settings, '${w['date'] ?? ''}')) {
      return;
    }
    if (!context.mounted) return;
    final signer = await requestAdminSignature(context, repos.settings,
        repos.db,
        reason: 'حذف سحب راتب بمبلغ ${_money(_numOf(w['amount']))}');
    if (signer == null) return;
    repos.expenses.delete('${w['id']}');
    recordAudit(repos.db,
        action: 'salary.withdraw.delete',
        entity: 'expenses',
        entityId: '${w['id']}',
        detail: {'admin': signer});
    ref.read(expensesRefreshProvider.notifier).state++;
  }
}

class _EmployeeCard extends StatelessWidget {
  const _EmployeeCard({
    required this.name,
    required this.role,
    required this.base,
    required this.withdrawn,
    required this.remaining,
    required this.carryover,
    required this.onTap,
    this.showSalary = true,
    this.suspended = false,
  });

  /// م201 — موقوف: شارةٌ صريحة وبطاقةٌ باهتة، على غرار «موقوف» في حسابات
  /// الدخول و«مؤرشف» في المرضى — مفردةٌ واحدة في التطبيق كله.
  final bool suspended;

  final String name;
  final String role;
  final double base;
  final double withdrawn;
  final double remaining;
  final bool carryover;
  final VoidCallback onTap;

  /// م121 — بلا صلاحية الرواتب يُعرض المسحوب فقط (الراتب/المتبقي تُحجب).
  final bool showSalary;

  @override
  Widget build(BuildContext context) {
    final none = remaining <= 0.0001;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: GlassColors.of(context).surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: GlassColors.of(context).line),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Flexible(
                        child: Text(name,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w800,
                                color: suspended
                                    ? GlassColors.of(context).mut
                                    : GlassColors.of(context).brandText)),
                      ),
                      if (suspended) ...[
                        const SizedBox(width: 6),
                        Container(
                          key: const Key('emp-suspended-badge'),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 1),
                          decoration: BoxDecoration(
                            color: (GlassColors.active(context) ? GlassColors.of(context).red.withValues(alpha: .1) : const Color.fromRGBO(239, 68, 68, .1)),
                            border: Border.all(
                                color: (GlassColors.active(context) ? GlassColors.of(context).red.withValues(alpha: .25) : const Color.fromRGBO(239, 68, 68, .25))),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text('موقوف',
                              style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                  color: GlassColors.of(context).red)),
                        ),
                      ],
                    ]),
                    const SizedBox(height: 2),
                    Text(
                      '${role.trim().isEmpty ? '' : '$role • '}'
                      '${showSalary ? 'الراتب ${_money(base)} • ' : ''}'
                      'مسحوب ${_money(withdrawn)}',
                      style: TextStyle(fontSize: 11.5, color: GlassColors.of(context).mut),
                    ),
                  ],
                ),
              ),
              if (showSalary)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(carryover ? 'المتبقّي (ترحيل)' : 'المتبقّي',
                        style:
                            TextStyle(fontSize: 10, color: GlassColors.of(context).mut)),
                    Text(_money(remaining),
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w900,
                            color:
                                none ? GlassColors.of(context).red : GlassColors.of(context).green)),
                  ],
                ),
              const SizedBox(width: 4),
               Icon(Icons.chevron_right_rounded, color: GlassColors.of(context).gold),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatRow extends StatelessWidget {
  const _StatRow(
      {required this.base,
      required this.withdrawn,
      required this.remaining,
      this.showSalary = true});
  final double base;
  final double withdrawn;
  final double remaining;

  /// م121 — بلا صلاحية الرواتب تُعرض خانة المسحوب وحدها.
  final bool showSalary;

  @override
  Widget build(BuildContext context) {
    Widget cell(String label, double v, Color c) => Expanded(
          child: Column(
            children: [
              Text(label,
                  style: TextStyle(fontSize: 10.5, color: GlassColors.of(context).mut)),
              const SizedBox(height: 2),
              Text(_money(v),
                  style: TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w900, color: c)),
            ],
          ),
        );
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
      decoration: BoxDecoration(
        color: GlassColors.of(context).surface2,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: GlassColors.of(context).line),
      ),
      child: Row(
        children: [
          if (showSalary) cell('الراتب', base, GlassColors.of(context).brandText),
          cell('المسحوب', withdrawn, GlassColors.of(context).goldDark),
          if (showSalary)
            cell('المتبقّي', remaining,
                remaining <= 0.0001 ? GlassColors.of(context).red : GlassColors.of(context).green),
        ],
      ),
    );
  }
}

class _WithdrawalRow extends StatelessWidget {
  const _WithdrawalRow(
      {required this.amount,
      required this.pay,
      required this.date,
      required this.note,
      this.onDelete});
  final double amount;

  /// م115 — طريقة الدفع تُعرض تحت قيمة السحب مباشرة.
  final String pay;
  final String date;
  final String note;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 3),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: GlassColors.of(context).surface2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: GlassColors.of(context).line),
      ),
      child: Row(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(_money(amount),
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w900,
                      color: GlassColors.of(context).goldDark)),
              Text(pay,
                  style: TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                      color: GlassColors.of(context).mut2)),
            ],
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(date,
                    style:
                        TextStyle(fontSize: 11.5, color: GlassColors.of(context).brandText)),
                if (note.trim().isNotEmpty)
                  Text(note,
                      style: TextStyle(fontSize: 11, color: GlassColors.of(context).mut)),
              ],
            ),
          ),
          // م121 — بلا صلاحية الحذف لا يظهر الزر أصلاً (لا معطلاً).
          if (onDelete != null)
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'حذف',
              onPressed: onDelete,
              icon: Icon(Icons.close_rounded,
                  size: 18, color: GlassColors.of(context).red),
            ),
        ],
      ),
    );
  }
}

/// م201 — حوارُ حذف الموظف: يعرض المبالغ، ويخيّر في مصيرها، ويحمي من
/// الضغط الخاطئ بثلاث ثوانٍ (قرار المالك: «تأكيد مؤقت/حماية من الضغط
/// الخاطئ لمدة قصيرة (مثلاً 3 ثوانٍ) قبل تنفيذ الحذف النهائي، مع التأكد
/// أن الحذف لا يتم تلقائياً بمجرد الضغط»).
///
///  يعيد: `purge` (حذفٌ مع المسحوبات) · `keep` (حذفٌ والإبقاء عليها) ·
///  `cancel`. ولا يُغلق باللمس خارجه — القرار مالي.
class _DeleteEmployeeDialog extends StatefulWidget {
  const _DeleteEmployeeDialog({
    required this.name,
    required this.drawCount,
    required this.drawTotal,
  });
  final String name;
  final int drawCount;
  final String drawTotal;

  @override
  State<_DeleteEmployeeDialog> createState() => _DeleteEmployeeDialogState();
}

class _DeleteEmployeeDialogState extends State<_DeleteEmployeeDialog> {
  static const int _armSeconds = 3;
  int _left = _armSeconds;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      setState(() => _left = _left > 0 ? _left - 1 : 0);
      if (_left == 0) t.cancel();
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final armed = _left == 0;
    final has = widget.drawCount > 0;
    return AlertDialog(
      key: const Key('emp-delete-dialog'),
      title: const Text('حذف الموظف', style: TextStyle(fontSize: 16)),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (has) ...[
              Text(
                'هذا الموظف لديه مبالغ مسحوبة من الراتب.\n'
                'كيف تريد التعامل معها؟',
                key: const Key('emp-delete-warn'),
                style: const TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w900, height: 1.7),
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: (GlassColors.active(context) ? GlassColors.of(context).red.withValues(alpha: .06) : const Color.fromRGBO(239, 68, 68, .06)),
                  border:
                      Border.all(color: (GlassColors.active(context) ? GlassColors.of(context).red.withValues(alpha: .2) : const Color.fromRGBO(239, 68, 68, .2))),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '«${widget.name}» — ${widget.drawCount} '
                  '${widget.drawCount == 1 ? 'سحب' : 'سحوبات'} '
                  'بمجموع ${widget.drawTotal}',
                  key: const Key('emp-delete-amount'),
                  style: const TextStyle(
                      fontSize: 12.5, fontWeight: FontWeight.w800),
                ),
              ),
            ] else
              Text(
                'حذف «${widget.name}»؟ لا مسحوبات مسجَّلة له.',
                key: const Key('emp-delete-warn'),
                style: const TextStyle(fontSize: 12.5, height: 1.7),
              ),
            const SizedBox(height: 10),
            Text(
              'الإيقاف أفضل من الحذف: يحفظ السجل التاريخي كاملاً ويمكن '
              'إعادة التفعيل لاحقاً.',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.6,
                color: GlassColors.of(context).ink.withValues(alpha: .7),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('emp-delete-cancel'),
          onPressed: () => Navigator.pop(context, 'cancel'),
          child: const Text('إلغاء'),
        ),
        if (has)
          TextButton(
            key: const Key('emp-delete-keep'),
            onPressed: armed ? () => Navigator.pop(context, 'keep') : null,
            child: Text(armed
                ? 'حذف الموظف + الإبقاء على المسحوبات'
                : 'انتظر $_left'),
          ),
        FilledButton(
          key: const Key('emp-delete-purge'),
          style: FilledButton.styleFrom(backgroundColor: (GlassColors.active(context) ? const Color(0xFFB42345) : GlassColors.of(context).red)),
          onPressed:
              armed ? () => Navigator.pop(context, has ? 'purge' : 'keep') : null,
          child: Text(armed
              ? (has ? 'حذف الموظف + حذف المسحوبات' : 'حذف الموظف')
              : 'انتظر $_left'),
        ),
      ],
    );
  }
}
