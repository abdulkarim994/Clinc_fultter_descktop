import 'dart:async';
import 'package:flutter/material.dart';
import '../records/visit_draft.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../core/finance/cash_payment.dart';
import '../../core/money.dart';
import '../../core/utils/js_compat.dart';
import '../records/money_entry_form.dart';
import '../records/day_close_store.dart';
import '../staff/staff_clinics.dart';
import '../staff/staff_gate.dart';
import '../staff/staff_session.dart';
import 'extra_revenue.dart';
import 'revenue_history.dart' show revenueAccessProvider;

bool revenueUnchanged(RevenueRow? current, RevenueRow original) =>
    current != null &&
    const [
      'id',
      '_mod',
      '_hlc',
      'server_seq',
      'amount',
      'analysisOf',
      'extraRevenueTypeId',
      'payment',
      'extraRevenueNote',
      'extraRevenuePatientName',
      'extraRevenueScope',
      'extraRevenueKind',
      'extraRevenueUnitPrice',
      'extraRevenueQuantity',
      'clinic',
      'incomeDate',
      'date',
    ].every((k) => current[k] == original[k]);

class RevenueEditor extends ConsumerStatefulWidget {
  const RevenueEditor({
    super.key,
    this.original,
    this.typeId = '',
    this.initialDate,
    this.onSaved,
    this.onBusy,
  });
  final RevenueRow? original;
  final String typeId;
  final String? initialDate;
  final void Function(bool again, String typeId)? onSaved;
  final ValueChanged<bool>? onBusy;
  @override
  ConsumerState<RevenueEditor> createState() => _RevenueEditorState();
}

class _RevenueEditorState extends ConsumerState<RevenueEditor>
    with WidgetsBindingObserver {
  final amount = TextEditingController();
  final quantity = TextEditingController(text: '1');
  int get units {
    final digits = foldArabicDigits(quantity.text.trim());
    return RegExp(r'^[0-9]+$').hasMatch(digits) ? int.tryParse(digits) ?? 0 : 0;
  }

  final note = TextEditingController();
  late final int epoch;
  late final String? staff;
  late String typeId, pay, day;
  final patient = TextEditingController();
  bool get center => row == null || centerReceipt(row!);
  bool get scopeAllowed => center
      ? staffClinicsOf(ref.read(currentStaffProvider)).isEmpty
      : ref.read(writableClinicsProvider).contains(revenueClinic(row!));
  bool busy = false;
  VisitDraft? draft;
  Timer? timer;
  bool changed = false;
  late final String staffKey;
  String _staffKey() {
    final u = ref.read(currentStaffProvider);
    return '${u?['id'] ?? ''}/${u?['username'] ?? ''}';
  }

  bool get sameSession =>
      mounted &&
      epoch == ref.read(accountEpochProvider) &&
      staffKey == _staffKey() &&
      ref.read(revenueAccessProvider);
  void _startDraft() {
    final auth = ref.read(authProvider);
    if (auth is! SignedIn && ref.read(cloudConfigProvider) != null) return;
    final db = ref.read(localDbProvider);
    if (ref.read(dbEncryptionKeyProvider) == null &&
        db.db.select('pragma database_list').first['file'] != '') {
      return;
    }
    final store = VisitDraft.revenue(
      db,
      auth is SignedIn ? auth.user.uid : 'local',
      staffKey,
      row?['id'] as String?,
    );
    try {
      final previous = store.load();
      if (previous != null) {
        if (!scopeAllowed ||
            (!center && previous['clinic'] != revenueClinic(row!))) {
          return;
        }
        if (previous['base'] != row?['_hlc'] ||
            previous['baseMod'] != row?['_mod'] ||
            !choices(
              ref.read(appConfigProvider),
            ).containsKey(previous['type'])) {
          error =
              'تغيّر السجل أو النوع. افتُتحت البيانات الحالية دون إدخال المسودة القديمة.';
          return;
        }
        day = previous['day'] as String;
        typeId = previous['type'] as String;
        pay = previous['payment'] as String;
        amount.text = previous['amount'] as String;
        quantity.text = '${previous['quantity'] ?? 1}';
        note.text = previous['note'] as String;
        if (center) patient.text = '${previous['name'] ?? ''}';
        error = 'استعدنا مسودة غير محفوظة. راجعها قبل الحفظ أو ألغِها.';
      }
      draft = store;
    } catch (_) {
      error = 'تعذّر فتح المسودة المحفوظة على هذا الجهاز';
    }
  }

  void _queueDraft() {
    if (draft == null || busy) return;
    changed = true;
    timer?.cancel();
    timer = Timer(const Duration(milliseconds: 220), _flushDraft);
  }

  void _flushDraft() {
    timer?.cancel();
    if (!changed ||
        draft == null ||
        !sameSession ||
        !ref.read(clinicMutationAllowedProvider) ||
        !scopeAllowed) {
      return;
    }
    try {
      draft!.write({
        'base': row?['_hlc'],
        'baseMod': row?['_mod'],
        'day': day,
        'clinic': center ? '' : revenueClinic(row!),
        'type': typeId,
        'payment': pay,
        'amount': amount.text,
        'quantity': quantity.text,
        'note': note.text,
        'name': patient.text,
      });
      changed = false;
    } catch (_) {
      if (mounted) setState(() => error = 'تعذّر حفظ المسودة تلقائيًا');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _flushDraft();
  }

  void _discard() {
    timer?.cancel();
    if (sameSession) draft?.clearIfUnchanged();
    Navigator.pop(context);
  }

  String? error;
  RevenueRow? get row => widget.original;
  bool get linked => row != null && jsTruthy(row!['analysisOf']);
  Map<String, RevenueType> choices(RevenueRow config) {
    final types = revenueTypes(config)..removeWhere((_, t) => !t.enabled);
    final old = row;
    if (old != null) {
      types.putIfAbsent(
        revenueId(old),
        () => RevenueType(
          revenueId(old),
          revenueLabel(old),
          jsNumOr0(old['extraRevenueUnitPrice'] ?? old['amount']),
          false,
          pharmacy: pharmacyReceipt(old),
        ),
      );
    }
    return types;
  }

  @override
  void initState() {
    super.initState();
    epoch = ref.read(accountEpochProvider);
    staff = staffCreatedBy();
    staffKey = _staffKey();
    final types = choices(ref.read(appConfigProvider));
    final old = row;
    typeId = old == null
        ? (types.containsKey(widget.typeId)
              ? widget.typeId
              : types.keys.firstOrNull ?? '')
        : revenueId(old);
    if (old == null && widget.typeId == pharmacyGroup) {
      typeId = types.values.where((t) => t.pharmacy).firstOrNull?.id ?? typeId;
    }
    patient.text = old == null ? '' : revenuePatient(old);
    final price = old == null
        ? types[typeId]?.price ?? 0
        : jsNumOr0(old['extraRevenueUnitPrice'] ?? old['amount']);
    quantity.text = '${old?['extraRevenueQuantity'] ?? 1}';
    amount.text = price > 0 ? formatEditableAmount(price) : '';
    note.text = '${old?['extraRevenueNote'] ?? ''}';
    day = old == null
        ? widget.initialDate ?? getCurrentDate()
        : revenueDay(old);
    pay = old == null || isCashPayment(old['payment']) ? 'كاش' : 'تحويل';
    _startDraft();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    quantity.dispose();
    patient.dispose();
    amount.dispose();
    note.dispose();
    super.dispose();
  }

  void fail(String message) {
    if (mounted) {
      widget.onBusy?.call(false);
      setState(() {
        error = message;
        busy = false;
      });
    }
  }

  Future<void> save([bool again = false]) async {
    if (busy) return;
    final old = row;
    final action = old == null ? 'records.add' : 'records.edit';
    if (!sameSession || !gateStaff(context, action)) return;
    if (!validMoneyInput(amount.text)) return fail(moneyInputError);
    final value = jsNumOr0(amount.text);
    if (value <= 0) return fail('أدخل مبلغًا أكبر من صفر');
    final selected = choices(ref.read(appConfigProvider))[typeId];
    if (selected == null) return fail('اختر نوع الإيراد');
    final count = selected.pharmacy ? units : 1;
    if (saleTotal(value, count) == null) {
      return fail('راجع سعر الوحدة وأدخل كمية صحيحة أكبر من صفر');
    }
    widget.onBusy?.call(true);
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final repos = ref.read(reposProvider);
      bool current() =>
          sameSession &&
          staff == staffCreatedBy() &&
          identical(repos, ref.read(reposProvider)) &&
          ref.read(clinicMutationAllowedProvider) &&
          staffAllowed(action) &&
          scopeAllowed;
      for (final date in {if (old != null) revenueDay(old), day}) {
        if (!current()) {
          return fail('تغيرت صلاحية الكتابة أو العيادة. أعد فتح السجل');
        }
        if (!await confirmClosedDayWrite(context, repos.settings, date)) {
          return fail('لم يتم الحفظ في اليوم المغلق');
        }
      }
      if (!current()) return fail('تغيرت صلاحية الكتابة. أعد فتح السجل');
      final type = choices(ref.read(appConfigProvider))[typeId];
      if (type == null ||
          type.name != selected.name ||
          type.pharmacy != selected.pharmacy) {
        return fail('تغيّر النوع. راجع بيانات الإيراد');
      }
      if (old != null &&
          (!scopeAllowed ||
              !revenueUnchanged(repos.records.getById('${old['id']}'), old))) {
        return fail('تغيّر السجل. أغلق النافذة وراجع آخر تعديل');
      }
      final result = revenueRecord(
        original: old,
        type: type,
        amount: value,
        quantity: count,
        day: day,
        patientName: patient.text,
        payment: pay,
        note: note.text,
        createdBy: staff,
      );
      timer?.cancel();
      repos.db.transaction(() {
        draft?.consume();
        repos.records.upsertLocal(result, base: old, inferPatientId: false);
      });
      changed = false;
    } catch (_) {
      return fail('تعذّر الحفظ. راجع بيانات الإيراد والصلاحيات');
    }
    if (!mounted) return;
    if (widget.onSaved == null) {
      Navigator.pop(context, true);
    } else {
      widget.onSaved!(again, typeId);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(currentStaffProvider);
    if (!center) ref.watch(writableClinicsProvider);
    if (epoch != ref.watch(accountEpochProvider) ||
        !ref.watch(revenueAccessProvider) ||
        _staffKey() != staffKey ||
        !scopeAllowed) {
      return const Center(
        child: Text('تغيّرت صلاحيات الحساب. أعد فتح النافذة.'),
      );
    }
    final types = choices(ref.watch(appConfigProvider));
    final pharmacy =
        types[typeId]?.pharmacy ?? (row != null && pharmacyReceipt(row!));
    final items = types.values.where((t) => t.pharmacy == pharmacy);
    final total = pharmacy && validMoneyInput(amount.text)
        ? saleTotal(jsNumOr0(amount.text), units)
        : null;
    void selectType(RevenueType next) {
      if (next.id == typeId) return;
      setState(() {
        typeId = next.id;
        error = null;
        if (row == null || pharmacy) {
          amount.text = next.price > 0 ? formatEditableAmount(next.price) : '';
          quantity.text = '1';
        }
        _queueDraft();
      });
    }

    final valid =
        types.containsKey(typeId) && ref.watch(clinicMutationAllowedProvider);
    final message =
        error ??
        (types.isEmpty
            ? 'أضف نوع إيراد أو صنفًا للصيدلية من الإعدادات ← الإيرادات الإضافية للمركز'
            : valid
            ? null
            : 'راجع صلاحية الإضافة والأنواع المفعّلة في الإعدادات');
    final fields = EntryFields(
      compactPair: true,
      compact: widget.onSaved == null,
      title: pharmacy ? 'بيع من الصيدلية' : 'إيراد للمركز',
      icon: pharmacy
          ? Icons.local_pharmacy_outlined
          : Icons.account_balance_outlined,
      top:
          row != null ||
              !types.values.any((t) => t.pharmacy) ||
              !types.values.any((t) => !t.pharmacy)
          ? null
          : SegmentedButton<bool>(
              key: const Key('revenue-kind'),
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                  value: false,
                  label: Text('خدمات'),
                  icon: Icon(Icons.medical_services_outlined),
                ),
                ButtonSegment(
                  value: true,
                  label: Text('الصيدلية'),
                  icon: Icon(Icons.local_pharmacy_outlined),
                ),
              ],
              selected: {pharmacy},
              onSelectionChanged: (v) => selectType(
                types.values.firstWhere((t) => t.pharmacy == v.single),
              ),
            ),
      fields: [
        TextField(
          key: const Key('revenue-patient-name'),
          controller: patient,
          readOnly: !center,
          textInputAction: TextInputAction.next,
          decoration: const InputDecoration(
            labelText: 'اسم المريض',
            prefixIcon: Icon(Icons.person_outline_rounded),
          ),
          onChanged: (_) => _queueDraft(),
        ),
        DropdownButtonFormField<String>(
          key: const Key('revenue-select-type'),
          isExpanded: true,
          menuMaxHeight: 280,
          initialValue: types.containsKey(typeId) ? typeId : null,
          decoration: InputDecoration(
            labelText: pharmacy ? 'صنف الصيدلية' : 'نوع الإيراد',
          ),
          items: [
            for (final t in items)
              DropdownMenuItem(
                value: t.id,
                child: Text(t.name, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: linked || (!center && patient.text.isNotEmpty)
              ? null
              : (v) {
                  if (v != null) selectType(types[v]!);
                },
        ),
        if (pharmacy)
          TextField(
            key: const Key('pharmacy-quantity'),
            controller: quantity,
            textAlign: TextAlign.center,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'الكمية'),
            onChanged: (_) => setState(_queueDraft),
          ),
        TextField(
          key: const Key('anal-reg-edit-price'),
          controller: amount,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textAlign: TextAlign.center,
          decoration: InputDecoration(
            labelText: pharmacy ? 'سعر الوحدة' : 'المبلغ',
            suffixText: ref.watch(currencyProvider),
          ),
          onChanged: (_) => pharmacy ? setState(_queueDraft) : _queueDraft(),
        ),
        EntryDate(
          day: day,
          onChanged: linked
              ? null
              : (v) => setState(() {
                  day = v;
                  _queueDraft();
                }),
        ),
        EntryPayment(
          key: const Key('anal-reg-edit-pay'),
          payment: pay,
          onChanged: (v) => setState(() {
            pay = v;
            _queueDraft();
          }),
        ),
      ],
      bottom: pharmacy
          ? Text(
              total == null
                  ? 'راجع الكمية وسعر الوحدة'
                  : 'الإجمالي  ${formatEditableAmount(total)} ${ref.watch(currencyProvider)}',
              key: const Key('pharmacy-total'),
              style: TextStyle(
                color: Theme.of(context).colorScheme.primary,
                fontWeight: FontWeight.w800,
                fontSize: 18,
              ),
            )
          : null,
      note: TextField(
        key: const Key('revenue-note'),
        controller: note,
        maxLength: 240,
        maxLines: 2,
        onChanged: (_) => _queueDraft(),
        decoration: const InputDecoration(
          labelText: 'معلومات إضافية (اختياري)',
          alignLabelWithHint: true,
        ),
      ),
    );
    if (widget.onSaved != null) {
      return MoneyEntryForm(
        fields: fields,
        save: valid ? save : null,
        busy: busy,
        error: message,
        label: 'حفظ الإيراد',
        saveKey: const Key('anal-reg-edit-save'),
      );
    }
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(row == null ? 'إيراد إضافي جديد' : 'تعديل الإيراد'),
      content: SizedBox(
        width: 420,
        child: AbsorbPointer(
          absorbing: busy,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              fields,
              if (message != null)
                Text(
                  message,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : _discard,
          child: const Text('إلغاء'),
        ),
        FilledButton(
          key: const Key('anal-reg-edit-save'),
          onPressed: busy || !valid ? null : save,
          child: const Text('حفظ'),
        ),
      ],
    );
  }
}
