import 'dart:async';
import 'package:flutter/material.dart';
import '../records/visit_draft.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../../core/finance/cash_payment.dart';
import '../../core/money.dart';
import '../../core/utils/js_compat.dart';
import '../../data/search/patient_search_session.dart';
import '../records/day_close_store.dart';
import '../records/entry_patient_picker.dart';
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
      'clinic',
      'incomeDate',
      'date',
    ].every((k) => current[k] == original[k]);

class RevenueEditor extends ConsumerStatefulWidget {
  const RevenueEditor({
    super.key,
    this.original,
    this.typeId = '',
    this.clinic = '',
  });
  final RevenueRow? original;
  final String typeId, clinic;
  @override
  ConsumerState<RevenueEditor> createState() => _RevenueEditorState();
}

class _RevenueEditorState extends ConsumerState<RevenueEditor>
    with WidgetsBindingObserver {
  final amount = TextEditingController();
  final note = TextEditingController();
  late final int epoch;
  late final String? staff;
  late String typeId, clinic, pay, day;
  PatientSearchHit? patient;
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
        if (!ref.read(writableClinicsProvider).contains(previous['clinic'])) {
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
        clinic = previous['clinic'] as String;
        typeId = previous['type'] as String;
        pay = previous['payment'] as String;
        amount.text = previous['amount'] as String;
        note.text = previous['note'] as String;
        if (previous['patient'] is String) {
          patient = PatientSearchHit(
            id: previous['patient'] as String,
            name: previous['name'] as String,
            clinicId: clinic,
          );
        }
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
        !ref.read(writableClinicsProvider).contains(clinic)) {
      return;
    }
    try {
      draft!.write({
        'base': row?['_hlc'],
        'baseMod': row?['_mod'],
        'day': day,
        'clinic': clinic,
        'type': typeId,
        'payment': pay,
        'amount': amount.text,
        'note': note.text,
        'patient': patient?.id,
        'name': patient?.name,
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
          jsNumOr0(old['amount']),
          false,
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
    final clinics = ref.read(writableClinicsProvider);
    final old = row;
    typeId = old == null
        ? (types.containsKey(widget.typeId)
              ? widget.typeId
              : types.keys.firstOrNull ?? '')
        : revenueId(old);
    clinic = old == null
        ? (clinics.contains(widget.clinic)
              ? widget.clinic
              : clinics.firstOrNull ?? '')
        : revenueClinic(old);
    final price = old == null
        ? types[typeId]?.price ?? 0
        : jsNumOr0(old['amount']);
    amount.text = price > 0 ? formatEditableAmount(price) : '';
    note.text = '${old?['extraRevenueNote'] ?? ''}';
    day = old == null ? getCurrentDate() : revenueDay(old);
    pay = old == null || isCashPayment(old['payment']) ? 'كاش' : 'تحويل';
    _startDraft();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    amount.dispose();
    note.dispose();
    super.dispose();
  }

  void fail(String message) {
    if (mounted) {
      setState(() {
        error = message;
        busy = false;
      });
    }
  }

  Future<void> save() async {
    if (busy) return;
    final old = row;
    final action = old == null ? 'records.add' : 'records.edit';
    if (!sameSession || !gateStaff(context, action)) return;
    if (!validMoneyInput(amount.text)) return fail(moneyInputError);
    final value = jsNumOr0(amount.text);
    if (value <= 0) return fail('أدخل مبلغًا أكبر من صفر');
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
          ref.read(writableClinicsProvider).contains(clinic);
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
      if (type == null) return fail('اختر نوعًا نشطًا من الإعدادات');
      if (old != null &&
          (!ref.read(writableClinicsProvider).contains(revenueClinic(old)) ||
              !revenueUnchanged(repos.records.getById('${old['id']}'), old))) {
        return fail('تغيّر السجل. أغلق النافذة وراجع آخر تعديل');
      }
      final result = revenueRecord(
        original: old,
        type: type,
        amount: value,
        day: day,
        clinic: clinic,
        payment: pay,
        note: note.text,
        createdBy: staff,
      );
      final hit = patient;
      if (hit != null) {
        final p = repos.patients.getById(hit.id);
        if (p == null || p['name'] != hit.name || typeId == triRevenueId) {
          return fail('أعد التحقق من ملف المريض');
        }
        result.addAll({
          'patient_id': hit.id,
          'name': hit.name,
          'patient_name': hit.name,
          'phone': p['phone'],
        });
      }
      timer?.cancel();
      repos.db.transaction(() {
        draft?.consume();
        repos.records.upsertLocal(result, base: old, inferPatientId: false);
      });
      changed = false;
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      fail('تعذّر الحفظ. راجع بيانات الإيراد وصلاحيات العيادة');
    }
  }

  Future<void> selectDay() async {
    final date = await showDatePicker(
      context: context,
      firstDate: DateTime(1900),
      lastDate: DateTime(2200),
      initialDate: DateTime.tryParse(day) ?? DateTime.now(),
    );
    if (mounted && date != null) {
      setState(() {
        day = date.toIso8601String().substring(0, 10);
        _queueDraft();
      });
    }
  }

  Future<void> selectPatient() async {
    final p = await showDialog<PatientSearchHit>(
      context: context,
      builder: (_) => EntryPatientPicker(clinic: clinic, initial: ''),
    );
    if (mounted && p != null) {
      setState(() {
        patient = p;
        _queueDraft();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (epoch != ref.watch(accountEpochProvider) ||
        !ref.watch(revenueAccessProvider) ||
        _staffKey() != staffKey) {
      return AlertDialog(
        title: const Text('تغيّرت جلسة الحساب'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إغلاق'),
          ),
        ],
      );
    }
    final types = choices(ref.watch(appConfigProvider));
    final clinics = ref.watch(writableClinicsProvider);
    final valid = types.containsKey(typeId) && clinics.contains(clinic);
    final old = row;
    final named =
        old != null &&
        '${old['name'] ?? old['patient_name'] ?? ''}'.trim().isNotEmpty;
    final currency = ref.watch(currencyProvider);
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(
        old == null ? 'إيراد إضافي جديد' : 'تعديل الإيراد',
        style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
      ),
      content: SizedBox(
        width: 420,
        child: AbsorbPointer(
          absorbing: busy,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (named)
                Text(
                  '${old['name'] ?? old['patient_name']}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                key: const Key('revenue-select-type'),
                isExpanded: true,
                initialValue: types.containsKey(typeId) ? typeId : null,
                decoration: const InputDecoration(labelText: 'نوع الإيراد'),
                items: [
                  for (final t in types.values)
                    DropdownMenuItem(
                      value: t.id,
                      child: Text(t.name, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: linked || named
                    ? null
                    : (v) {
                        if (v != null && typeId != v) {
                          setState(() {
                            typeId = v;
                            _queueDraft();
                            if (v == triRevenueId) patient = null;
                            final price = types[v]!.price;
                            if (old == null) {
                              amount.text = price > 0
                                  ? formatEditableAmount(price)
                                  : '';
                            }
                          });
                        }
                      },
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                key: const Key('revenue-select-clinic'),
                isExpanded: true,
                initialValue: clinics.contains(clinic) ? clinic : null,
                decoration: const InputDecoration(labelText: 'العيادة'),
                items: [
                  for (final c in clinics)
                    DropdownMenuItem(
                      value: c,
                      child: Text(c, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: linked || named
                    ? null
                    : (v) {
                        if (v != null) {
                          setState(() {
                            clinic = v;
                            patient = null;
                            _queueDraft();
                          });
                        }
                      },
              ),
              const SizedBox(height: 14),
              TextField(
                key: const Key('anal-reg-edit-price'),
                controller: amount,
                onChanged: (_) => _queueDraft(),
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: 'المبلغ',
                  suffixText: currency,
                ),
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                key: const Key('anal-reg-edit-pay'),
                initialValue: pay,
                decoration: const InputDecoration(labelText: 'طريقة الدفع'),
                items: [
                  for (final p in ['كاش', 'تحويل'])
                    DropdownMenuItem(value: p, child: Text(p)),
                ],
                onChanged: (v) {
                  if (v != null) {
                    setState(() {
                      pay = v;
                      _queueDraft();
                    });
                  }
                },
              ),
              OutlinedButton.icon(
                onPressed: linked ? null : selectDay,
                icon: const Icon(Icons.calendar_today_outlined, size: 17),
                label: Text(day),
              ),
              if (!named && !linked && typeId != triRevenueId)
                Row(
                  children: [
                    Expanded(
                      child: TextButton.icon(
                        onPressed: selectPatient,
                        icon: const Icon(Icons.person_search_outlined),
                        label: Text(patient?.name ?? 'ربط بملف مريض (اختياري)'),
                      ),
                    ),
                    if (patient != null)
                      IconButton(
                        onPressed: () => setState(() {
                          patient = null;
                          _queueDraft();
                        }),
                        icon: const Icon(Icons.close),
                      ),
                  ],
                ),
              if (typeId == triRevenueId && !linked && !named)
                const Text(
                  'لربط التحليل بمريض أضفه من الزيارة للتحقق من التكرار.',
                  style: TextStyle(fontSize: 12),
                ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('revenue-note'),
                controller: note,
                onChanged: (_) => _queueDraft(),
                maxLength: 240,
                decoration: const InputDecoration(
                  labelText: 'ملاحظة (اختيارية)',
                ),
              ),
              if (error != null || !valid)
                Text(
                  error ?? 'راجع أنواع الإيرادات والعيادات المتاحة',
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
