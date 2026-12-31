import '../records/form_draft.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/money.dart';
import '../../core/utils/js_compat.dart';
import '../records/day_close_store.dart';
import '../records/money_entry_form.dart';
import '../staff/staff_gate.dart';
import '../staff/staff_session.dart';
import 'expense_list_section.dart';
import 'withdrawal.dart';

class QuickExpense extends ConsumerStatefulWidget {
  const QuickExpense({
    super.key,
    this.initialDate,
    required this.onSaved,
    required this.onBusy,
  });
  final String? initialDate;
  final ValueChanged<bool> onSaved, onBusy;
  @override
  ConsumerState<QuickExpense> createState() => _QuickExpenseState();
}

class _QuickExpenseState extends ConsumerState<QuickExpense> {
  final title = TextEditingController();
  final amount = TextEditingController();
  final note = TextEditingController();
  late final int epoch;
  late final String? actor;
  late final Object? staff;
  late String day;
  String category = 'other', pay = 'كاش';
  String? error, employeeId;
  bool get salary => category == salaryCategory;
  bool busy = false;
  late final FormDraft draft;
  final meta = TextEditingController();
  void remember() {
    meta.text = '$day|$category|$pay|${employeeId ?? ''}';
  }

  @override
  void initState() {
    super.initState();
    day = widget.initialDate ?? getCurrentDate();
    epoch = ref.read(accountEpochProvider);
    actor = staffCreatedBy();
    staff = ref.read(currentStaffProvider)?['id'];
    remember();
    draft = FormDraft(
      ref,
      'expense/$day',
      {'title': title, 'amount': amount, 'note': note, 'options': meta},
      onError: () => fail('تعذّر حفظ المسودة. احفظ المصروف قبل المغادرة.'),
    )..attach();
    final saved = meta.text.split('|');
    if (saved.length >= 3 &&
        const {
          'other',
          'cleaning',
          'dental',
          salaryCategory,
        }.contains(saved[1])) {
      day = saved[0];
      category = saved[1];
      pay = saved[2];
      if (saved.length > 3) employeeId = saved[3];
    }
  }

  @override
  void dispose() {
    draft.dispose();
    meta.dispose();
    title.dispose();
    amount.dispose();
    note.dispose();
    super.dispose();
  }

  void fail(String message) {
    if (!mounted) return;
    widget.onBusy(false);
    setState(() {
      busy = false;
      error = message;
    });
  }

  Future<void> save(bool again) async {
    if (busy || !gateStaff(context, 'expenses.add')) return;
    if (salary && (employeeId ?? '').isEmpty) return fail('اختر الموظف');
    if (!salary && title.text.trim().isEmpty) return fail('أدخل وصف المصروف');
    if (!validMoneyInput(amount.text)) return fail(moneyInputError);
    final value = jsNumOr0(amount.text);
    if (value <= 0) return fail('أدخل مبلغًا أكبر من صفر');
    final repos = ref.read(reposProvider);
    bool current() =>
        mounted &&
        epoch == ref.read(accountEpochProvider) &&
        identical(repos, ref.read(reposProvider)) &&
        actor == staffCreatedBy() &&
        staff == ref.read(currentStaffProvider)?['id'] &&
        ref.read(clinicMutationAllowedProvider) &&
        staffAllowed('expenses.add');
    if (!current()) return fail('تغيّرت صلاحيات الحساب. أعد فتح النافذة');
    widget.onBusy(true);
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (!await confirmClosedDayWrite(context, repos.settings, day)) {
        return fail('لم يتم الحفظ في اليوم المغلق');
      }
      if (!current()) return fail('تغيّرت صلاحيات الحساب. أعد فتح النافذة');
      if (!mounted) return;
      final approval = salary
          ? await confirmSalaryLimit(context, repos, employeeId!, day, value)
          : WithdrawalLimit.below;
      if (!current()) return fail('تغيّرت صلاحيات الحساب. أعد فتح النافذة');
      if (approval == null) return fail('لم يتم تنفيذ السحب');
      repos.db.transaction(() {
        draft.consume();
        if (salary) {
          saveWithdrawal(
            approved: approval,
            repos,
            employeeId: employeeId!,
            date: day,
            amount: value,
            payment: pay,
            note: note.text,
          );
          return;
        }
        saveExpenseItem(
          repos,
          category: category,
          title: title.text,
          amt: value,
          date: day,
          payment: pay,
          note: note.text,
        );
      });
    } on WithdrawalDenied catch (e) {
      return fail(e.message);
    } catch (_) {
      return fail('تعذّر حفظ المصروف. راجع البيانات والصلاحيات');
    }
    if (mounted) widget.onSaved(again);
  }

  @override
  Widget build(BuildContext context) => MoneyEntryForm(
    busy: busy,
    error: error,
    label: 'حفظ المصروف',
    saveKey: const Key('entry-expense-save'),
    save: save,
    fields: EntryFields(
      compactPair: true,
      icon: Icons.receipt_long_outlined,
      title: 'تفاصيل المصروف',
      fields: [
        DropdownButtonFormField<String>(
          key: const Key('entry-expense-category'),
          initialValue: category,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'الفئة'),
          items: const [
            DropdownMenuItem(
              value: salaryCategory,
              child: Text('سحب من الراتب'),
            ),
            DropdownMenuItem(value: 'cleaning', child: Text('التنظيف')),
            DropdownMenuItem(value: 'dental', child: Text('المواد السنية')),
            DropdownMenuItem(value: 'other', child: Text('أخرى')),
          ],
          onChanged: (v) {
            if (v != null)
              setState(() {
                if (salary != (v == salaryCategory)) {
                  amount.clear();
                  employeeId = null;
                }
                category = v;
                error = null;
                remember();
              });
          },
        ),
        if (salary)
          Builder(
            builder: (context) {
              final employees = ref
                  .watch(reposProvider)
                  .employees
                  .getAllSorted();
              final id = employees.any((e) => e['id'] == employeeId)
                  ? employeeId
                  : null;
              return DropdownButtonFormField<String>(
                key: const Key('entry-expense-employee'),
                isExpanded: true,
                initialValue: id,
                decoration: const InputDecoration(labelText: 'الموظف'),
                hint: Text(
                  employees.isEmpty ? 'لا يوجد موظفون نشطون' : 'اختر الموظف',
                ),
                items: [
                  for (final e in employees)
                    DropdownMenuItem(
                      value: '${e['id']}',
                      child: Text(
                        '${e['name']}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (v) => setState(() {
                  employeeId = v;
                  error = null;
                  remember();
                }),
              );
            },
          )
        else
          TextField(
            key: const Key('entry-expense-title'),
            controller: title,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: 'وصف المصروف',
              hintText: 'مثال، شراء مواد تعقيم',
            ),
          ),
        TextField(
          key: const Key('entry-expense-amount'),
          controller: amount,
          enabled: !salary || (employeeId ?? "").isNotEmpty,
          textAlign: TextAlign.center,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: 'المبلغ',
            suffixText: ref.watch(currencyProvider),
          ),
        ),
        EntryDate(
          day: day,
          onChanged: (v) => setState(() {
            day = v;
            remember();
          }),
        ),
        EntryPayment(
          payment: pay,
          onChanged: (v) => setState(() {
            pay = v;
            remember();
          }),
        ),
      ],
      note: TextField(
        controller: note,
        maxLines: 2,
        maxLength: 240,
        decoration: const InputDecoration(
          labelText: 'معلومات إضافية (اختياري)',
          alignLabelWithHint: true,
        ),
      ),
    ),
  );
}
