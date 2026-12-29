/// ============================================================================
///  نافذة «تسجيل دفعة» الموحّدة — v33
/// ============================================================================
///
///  استُخرجت نافذة قسم الديون (توأم Installment Modal) **حرفياً** إلى
///  وحدة مشتركة واحدة يستدعيها قسم الديون بالمالية وملف المريض بالسجلات
///  معاً — فطريقة تسجيل الدفعة واحدة في المكانين تماماً:
///    • المتبقي + «المعمل المتبقي» وتحذير الخصم لديون التركيبات.
///    • قيمة الدفعة + منتقي التاريخ + قائمة **طريقة الدفع** من إعدادات
///      الحساب (كانت نافذة الملف تثبّت «كاش» بالكود — علة هذه المرحلة).
///    • معاينة التقسيم الحرفية (للمعمل / ربح الطبيب / ربح العيادة).
///  التنفيذ عبر payDebtInstallment نفسه (اللقطات والأقساط وسجل الدفعة).
library;

import '../../app/payment_revision.dart';
import '../../core/widgets/money_input.dart';
import '../../core/theme/phone_glass_theme.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/providers.dart';
import '../../data/rates/rate_snapshot.dart' show resolveDoctorPct;
import '../../core/utils/js_compat.dart';
import '../../core/utils/uid.dart' show genId;
import '../patients/patients_logic.dart' show navIdentityOf;
import '../print/treatment_tables.dart' show formatNumber;
import '../staff/staff_gate.dart' show gateStaff, staffAllowed;
import '../staff/staff_session.dart' show currentStaffProvider;
import '../records/day_close_store.dart' show confirmClosedDayWrite;
import '../records/income_day_dialog.dart' show askIncomeDay;
import 'debt_actions.dart' hide JMap;
import 'treasury_logic.dart' show installmentsForDisplay;
import '../../core/widgets/app_toast.dart' show showAppToast;

typedef JMap = Map<String, Object?>;

/// نتيجة النافذة: null = إلغاء؛ وإلا نجاح مع علم السداد الكامل.
class InstallmentOutcome {
  const InstallmentOutcome({required this.isFull});
  final bool isFull;
}

// The confirmation ID deduplicates retries of one payment. Also guard the
// interval before confirmation, when two taps could create two different IDs.
final _pendingDialogs = Expando<Set<String>>();

/// يفتح نافذة تسجيل الدفعة الموحّدة وينفّذ الدفعة عند التأكيد.
/// يعيد null عند الإلغاء، أو النتيجة عند النجاح. أخطاء التحقق
/// (كدفعة أكبر من المتبقي) تُعرض snack ويُعاد null.
Future<InstallmentOutcome?> showInstallmentDialog(
  BuildContext context,
  WidgetRef ref,
  JMap debt,
) async {
  final db = ref.read(localDbProvider);
  final epoch = ref.read(accountEpochProvider);
  final staff = ref.read(currentStaffProvider);
  final owner = db.getOwnerUid();
  final id = '${debt['id'] ?? ''}';
  bool allowed() => context.mounted &&
      epoch == ref.read(accountEpochProvider) &&
      identical(db, ref.read(localDbProvider)) &&
      owner == db.getOwnerUid() &&
      identical(staff, ref.read(currentStaffProvider)) &&
      !ref.read(initialDataPendingProvider) &&
      gateStaff(context, 'debts.pay');
  if (id.isEmpty || !allowed()) return null;
  final pending = _pendingDialogs[db] ??= <String>{};
  if (!pending.add(id)) return null;
  try {
    return await _confirmPayment(context, ref, debt, allowed);
  } finally {
    pending.remove(id);
  }
}

Future<InstallmentOutcome?> _confirmPayment(
  BuildContext context,
  WidgetRef ref,
  JMap debt,
  bool Function() allowed,
) async {
  final cfg = ref.read(appConfigProvider);
  final cur = ref.read(currencyProvider);
  final payments = cfg['payments'] is List
      ? [for (final p in cfg['payments'] as List) '$p']
      : <String>['كاش'];
  final amountCtl = TextEditingController();
  var date = getCurrentDate();
  var payment = payments.isNotEmpty ? payments.first : 'كاش';
  final n = formatNumber;
  final ip = debt['type'] == 'prosthetic';
  final labRem = ip
      ? (jsNumOr0(debt['labValue']) - jsNumOr0(debt['labPaid'])).clamp(
          0,
          double.infinity,
        )
      : 0;
  final requestId = genId();
  var submitted = false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setDialogState) {
        final amount = jsNumOr0(amountCtl.text);
        final dpLabel = resolveDoctorPct(
          cfg,
          clinic: '${debt['clinic'] ?? ''}',
          service: '${debt['service'] ?? ''}',
          isPros: ip,
          effectiveDate: date,
        );
        final preview = amount > 0
            ? previewInstallment(cfg, debt, amount, effectiveDate: date)
            : null;
        return AlertDialog(
          title: Row(
            children: [
              Icon(
                Icons.add_circle_outline_rounded,
                size: 15,
                color: GlassColors.of(context).goldDark,
              ),
              SizedBox(width: 6),
              Text(
                'تسجيل دفعة',
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w800,
                  color: GlassColors.of(context).goldDark,
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'المتبقي:',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: GlassColors.of(context).mut,
                      ),
                    ),
                    Text(
                      '${n(jsNumOr0(debt['remaining']))} $cur',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w900,
                        color: GlassColors.of(context).red,
                      ),
                    ),
                  ],
                ),
                if (ip && labRem > 0) ...[
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'المعمل المتبقي:',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: GlassColors.of(context).mut,
                        ),
                      ),
                      Text(
                        '${n(labRem)} $cur',
                        style: TextStyle(
                          fontSize: 12,
                          color: GlassColors.of(context).orange,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.only(top: 6),
                    decoration: BoxDecoration(
                      border: Border(
                        top: BorderSide(
                          color: GlassColors.of(context).line,
                          width: .6,
                        ),
                      ),
                    ),
                    child: Text(
                      '⚠ تُخصم أولاً من المعمل ثم الربح',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: GlassColors.of(context).orange,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                TextField(
                  key: const Key('inst-amount'),
                  controller: amountCtl,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'قيمة الدفعة'),
                  onChanged: (_) => setDialogState(() {}),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        key: const Key('inst-date'),
                        onPressed: () async {
                          final picked = await showDatePicker(
                            context: context,
                            initialDate: DateTime.parse(date),
                            firstDate: DateTime(2020),
                            lastDate: DateTime(2035),
                          );
                          if (picked != null) {
                            setDialogState(
                              () => date =
                                  '${picked.year.toString().padLeft(4, '0')}-'
                                  '${picked.month.toString().padLeft(2, '0')}-'
                                  '${picked.day.toString().padLeft(2, '0')}',
                            );
                          }
                        },
                        child: Text(date, style: const TextStyle(fontSize: 12)),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        key: const Key('inst-payment'),
                        initialValue: payment,
                        items: [
                          for (final p in payments)
                            DropdownMenuItem(value: p, child: Text(p)),
                        ],
                        onChanged: (v) =>
                            setDialogState(() => payment = v ?? payment),
                        decoration: const InputDecoration(labelText: 'الدفع'),
                      ),
                    ),
                  ],
                ),
                if (preview != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: GlassColors.of(context).surface2,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          'معاينة:',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: GlassColors.of(context).mut,
                          ),
                        ),
                        const SizedBox(height: 6),
                        if (ip) ...[
                          if (preview.toLab > 0)
                            _pvRow(
                              context,
                              'للمعمل:',
                              '${n(preview.toLab)} $cur',
                              GlassColors.of(context).orange,
                            ),
                          if (preview.toProfit > 0) ...[
                            _pvRow(
                              context,
                              'ربح الطبيب ($dpLabel%):',
                              '${n(preview.docShare)} $cur',
                              GlassColors.of(context).green,
                            ),
                            _pvRow(
                              context,
                              'ربح العيادة (${100 - dpLabel}%):',
                              '${n(preview.clinShare)} $cur',
                              GlassColors.of(context).green,
                            ),
                          ] else
                            Text(
                              'كل الدفعة للمعمل فقط',
                              style: TextStyle(
                                fontSize: 11,
                                color: GlassColors.of(context).orange,
                              ),
                            ),
                        ] else
                          _pvRow(
                            context,
                            'قيمة الدفعة:',
                            '${n(amount)} $cur',
                            GlassColors.of(context).green,
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              key: const Key('inst-confirm'),
              onPressed: () {
                if (submitted || !checkMoneyInput(context, [amountCtl.text])) return;
                submitted = true;
                Navigator.pop(context, true);
              },
              child: const Text('تأكيد الدفعة'),
            ),
          ],
        );
      },
    ),
  );
  if (ok != true) return null;
  // م101 — دفعة بتاريخ غير اليوم: أين يُحسب الإيراد؟ (الإلغاء = لا دفع).
  if (!context.mounted || !allowed()) return null;
  final incomeDay = await askIncomeDay(context, date);
  if (incomeDay == null) return null;
  // م104 — يوم الاحتساب مقفول؟ تنبيه ومتابعة بالتأكيد فقط.
  if (!context.mounted || !allowed()) return null;
  if (!await confirmClosedDayWrite(
    context,
    ref.read(reposProvider).settings,
    incomeDay,
  )) {
    return null;
  }
  if (!context.mounted || !allowed()) return null;
  try {
    final result = payDebtInstallment(
      ref.read(reposProvider),
      ref.read(appConfigProvider),
      debt,
      amount: jsNumOr0(amountCtl.text),
      date: date,
      payment: payment,
      incomeDate: incomeDay,
      requestId: requestId,
    );
    if (!result.replayed) {
      publishPayment(ref, (
        clinic: result.clinic,
        date: date,
        incomeDate: incomeDay.isEmpty ? date : incomeDay,
      ));
    }
    return InstallmentOutcome(isFull: result.isFull);
  } on ArgumentError catch (e) {
    if (context.mounted) {
      showAppToast(context, '${e.message}');
    }
    return null;
  }
}

Widget _pvRow(BuildContext context, String label, String value, Color color) =>
    Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: GlassColors.of(context).mut,
              ),
            ),
          ),
          // م41 — القيمة تتقلص رشيقاً عند الضيق بدل الفيضان.
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );

/// ============================================================================
///  نافذة «سجل الدفعات» الموحّدة — v34 (توأم Payment History Popup حرفياً)
/// ============================================================================
///
///  معلومات الدين (شارة الحالة + المريض + الهاتف + الكلي/المدفوع/المتبقي)
///  + شريط التقدم بنسبة السداد + الدفعات المرقمة أحدث أولاً + **إلغاء
///  دفعة بنقرتين خلال 3 ثوانٍ** (cancelDebtInstallment: يحذف القسط وسجل
///  دفعته ويعيد حساب المدفوع/المتبقي/الحالة). يستدعيها قسم الديون
///  بالمالية وملف المريض بالسجلات — شكل وسلوك واحد في المكانين.
Future<void> showDebtPaymentsDialog(
  BuildContext context,
  WidgetRef ref,
  JMap debtRow, {

  /// فتح ملف المريض — يمررها قسم المالية؛ وفي ملف المريض تُترك null (نحن
  /// داخل الملف أصلاً) فيظهر الاسم نصاً بلا رابط.
  ///
  /// م89 — يحمل الآن **عيادة صفّ الدين المفتوح** مع الاسم، فلا يُخطَف القفزُ
  /// لسميٍّ في عيادة أخرى عند تشابه الأسماء.
  /// م90 — وهويتَه (هاتفَه) أيضاً — تفرقةُ السميّين داخل العيادة الواحدة.
  void Function(String name, String clinic, String identity)? onOpenPatient,

  /// نبضة تحديث بعد إلغاء دفعة (يمررها كل مستدعٍ بمزوداته).
  VoidCallback? onChanged,
}) async {
  final debtId = '${debtRow['id']}';
  final cur = ref.read(currencyProvider);
  final n = formatNumber;
  String? armedInstId;
  Timer? armTimer;

  await showDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setDialogState) {
        final repos = ref.read(reposProvider);
        final debt = repos.debts.getById(debtId) ?? debtRow;
        final records = repos.records.getAll();
        final insts = installmentsForDisplay(debt, records);
        final paid = debt['status'] == 'paid';
        final total = jsNumOr0(jsOr(debt['totalAmount'], debt['total']));
        final payPct = total > 0
            ? ((jsNumOr0(debt['paidAmount']) / total) * 100).round().clamp(
                0,
                100,
              )
            : 0;
        return AlertDialog(
          title: Row(
            children: [
              Icon(
                Icons.receipt_long_rounded,
                size: 15,
                color: GlassColors.of(context).goldDark,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'سجل الدفعات — ${debt['name'] ?? ''}',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: GlassColors.of(context).goldDark,
                  ),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 340,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // ── معلومات الدين ──
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: GlassColors.of(context).surface2,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'معلومات الدين',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w800,
                                  color: (GlassColors.active(context)
                                      ? GlassColors.of(context).brandText
                                      : GlassColors.of(context).brand700),
                                ),
                              ),
                            ),
                            // م41 — الشارة تتقلص رشيقاً عند الضيق.
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: _payBadge(
                                paid ? 'مسدد بالكامل' : 'غير مسدد',
                                paid
                                    ? GlassColors.of(context).green
                                    : GlassColors.of(context).red,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'المريض:',
                              style: TextStyle(
                                fontSize: 11,
                                color: GlassColors.of(context).mut,
                              ),
                            ),
                            Flexible(
                              child: onOpenPatient != null
                                  ? InkWell(
                                      key: const Key('pays-patient'),
                                      onTap: () {
                                        Navigator.pop(context);
                                        onOpenPatient(
                                          '${debt['name'] ?? ''}',
                                          '${debt['clinic'] ?? ''}',
                                          // م181 — هوية الحلّال الموروث
                                          navIdentityOf(
                                            ref.read(reposProvider),
                                            debt,
                                          ),
                                        );
                                      },
                                      child: Text(
                                        '${debt['name'] ?? ''}',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w900,
                                          color: GlassColors.of(
                                            context,
                                          ).goldDark,
                                        ),
                                      ),
                                    )
                                  : Text(
                                      '${debt['name'] ?? ''}',
                                      key: const Key('pays-patient'),
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w900,
                                        color: GlassColors.of(context).goldDark,
                                      ),
                                    ),
                            ),
                          ],
                        ),
                        if (jsTruthy(debt['phone'])) ...[
                          const SizedBox(height: 4),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'الهاتف:',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: GlassColors.of(context).mut,
                                ),
                              ),
                              // م-تكافؤ — سدّ تسريب: الرقم كان يظهر
                              // هنا بلا فحص patients.phones إطلاقاً.
                              // الرؤية بالصلاحية، والاتصال متاح دائماً
                              // (نفس فلسفة بقية الشاشات بعد الفصل).
                              InkWell(
                                onTap: () => launchUrl(
                                  Uri.parse('tel:${debt['phone']}'),
                                ),
                                child: Text(
                                  staffAllowed('patients.phones')
                                      ? '${debt['phone']}'
                                      : 'اتصال ☎ (الرقم محجوب)',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: GlassColors.of(context).green,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 4),
                        _pvRow(
                          context,
                          'المبلغ الكلي:',
                          '${n(total)} $cur',
                          GlassColors.of(context).orange,
                        ),
                        _pvRow(
                          context,
                          'المدفوع:',
                          '${n(jsNumOr0(debt['paidAmount']))} $cur',
                          GlassColors.of(context).green,
                        ),
                        _pvRow(
                          context,
                          'المتبقي:',
                          '${n(jsNumOr0(debt['remaining']))} $cur',
                          GlassColors.of(context).red,
                        ),
                        const SizedBox(height: 6),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: SizedBox(
                            height: 8,
                            child: Stack(
                              children: [
                                Container(
                                  color: GlassColors.of(
                                    context,
                                  ).line.withValues(alpha: .45),
                                ),
                                FractionallySizedBox(
                                  widthFactor: payPct / 100,
                                  child: Container(
                                    color: payPct >= 100
                                        ? GlassColors.of(context).green
                                        : GlassColors.of(context).gold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Center(
                          child: Text(
                            '$payPct% مسدد',
                            style: TextStyle(
                              fontSize: 11,
                              color: GlassColors.of(context).mut2,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),

                  // ── قائمة الدفعات ──
                  if (insts.isNotEmpty) ...[
                    Text(
                      'الدفعات (${insts.length})',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: (GlassColors.active(context)
                            ? GlassColors.of(context).brandText
                            : GlassColors.of(context).brand700),
                      ),
                    ),
                    const SizedBox(height: 6),
                    for (final inst in insts)
                      Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: GlassColors.of(context).surface,
                          border: Border.all(
                            color: GlassColors.of(
                              context,
                            ).brand.withValues(alpha: .08),
                          ),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${n(jsNumOr0(inst['amount']))} $cur',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: GlassColors.of(context).green,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${inst['date'] ?? ''} — ${inst['payment'] ?? ''}',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: GlassColors.of(context).mut2,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Text(
                              'دفعة ${jsNumOr0(inst['seq']).toInt()}',
                              style: TextStyle(
                                fontSize: 11,
                                color: GlassColors.of(context).mut,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Material(
                              color: GlassColors.of(
                                context,
                              ).red.withValues(alpha: .06),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                                side: BorderSide(
                                  color: GlassColors.of(
                                    context,
                                  ).red.withValues(alpha: .18),
                                ),
                              ),
                              child: InkWell(
                                key: Key('pay-cancel-${inst['id']}'),
                                borderRadius: BorderRadius.circular(8),
                                onTap: () {
                                  // م191/ب-١ — إلغاء دفعةٍ مسجَّلة كان بلا
                                  // أي فحص إطلاقاً: مالٌ مقبوضٌ يُشطَب.
                                  if (!gateStaff(context, 'debts.manage')) {
                                    return;
                                  }
                                  final instId = '${inst['id']}';
                                  if (armedInstId == instId) {
                                    armTimer?.cancel();
                                    armedInstId = null;
                                    final done = cancelDebtInstallment(
                                      ref.read(reposProvider),
                                      ref.read(appConfigProvider),
                                      debtId,
                                      instId,
                                    );
                                    if (done) {
                                      onChanged?.call();
                                      showAppToast(context, 'تم إلغاء الدفعة');
                                    } else {
                                      showAppToast(context,
                                          'تعذر تحديد قيد واحد للدفعة. راجع السجلات قبل الإلغاء.');
                                    }
                                    setDialogState(() {});
                                  } else {
                                    armTimer?.cancel();
                                    setDialogState(() => armedInstId = instId);
                                    armTimer = Timer(
                                      const Duration(seconds: 3),
                                      () {
                                        armedInstId = null;
                                        if (context.mounted) {
                                          setDialogState(() {});
                                        }
                                      },
                                    );
                                  }
                                },
                                child: SizedBox(
                                  width: armedInstId == '${inst['id']}'
                                      ? 44
                                      : 28,
                                  height: 28,
                                  child: Center(
                                    child: armedInstId == '${inst['id']}'
                                        ? Text(
                                            'تأكيد',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w800,
                                              color: GlassColors.of(
                                                context,
                                              ).red,
                                            ),
                                          )
                                        : Icon(
                                            Icons.delete_outline_rounded,
                                            size: 13,
                                            color: GlassColors.of(context).red,
                                          ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ] else
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: Center(
                        child: Text(
                          'لا توجد دفعات مسجلة',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: GlassColors.of(context).mut2,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                key: const Key('pays-close'),
                onPressed: () => Navigator.pop(context),
                child: const Text('إغلاق'),
              ),
            ),
          ],
        );
      },
    ),
  );
  armTimer?.cancel();
}

Widget _payBadge(String text, Color color) => Container(
  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1.5),
  decoration: BoxDecoration(
    color: color.withValues(alpha: .12),
    border: Border.all(color: color.withValues(alpha: .28)),
    borderRadius: BorderRadius.circular(20),
  ),
  child: Text(
    text,
    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: color),
  ),
);
