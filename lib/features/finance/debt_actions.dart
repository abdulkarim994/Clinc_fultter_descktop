/// إجراءات الديون — نقل حرفي لمنطق DebtsTab.vue المالي:
///
///  • **confirmInst** (سداد قسط بتاريخ وطريقة دفع): للتركيبات يقسم القسط
///    مخبراً أولاً (toLab = min(القسط، متبقي المخبر)) ثم ربحاً، بنسبة
///    التركيبات **للعيادة** من اللقطة (لا العامة) — يحدّث labPaid
///    وdoctorEarned، **وينشئ سجل الدفعة المرتبط** بخدمة «دفعة تركيبات — X»
///    وحقوله _fullAmount/_labAmount/_docAmount ولقطة النسب — وهو السجل الذي
///    تتغذى عليه الخزينة والأرشيف (فجوة أصلحتها هذه الجولة: السداد السابق
///    لم يكن ينشئه). العادي: سجل «دفعة دين — X» بلقطته. يصبح الدين مسدّداً عند وصول المتبقي إلى الصفر.
///  • **previewInst**: معاينة تقسيم القسط (مخبر/ربح/طبيب/عيادة).
///  • **confirmEditDebt**: تعديل اسم/هاتف/ملاحظات/إجمالي مع إعادة اشتقاق
///    المتبقي والحالة، وانعكاس الإجمالي الجديد على التركيبة (بحصص لقطتها)
///    أو على السجل الأصلي.
///  • **delDebt**: حذف تعاقبي — شواهد لسجلات الدفعات والسجل الأصلي
///    والتركيبة ثم الدين نفسه.
///  • **forgiveDebt (مسامحة)**: الإجمالي = المدفوع فعلياً والمتبقي 0
///    والحالة مسدد، مع انعكاس الإجمالي الجديد على التركيبة (حصص من نسبة
///    لقطتها المجمّدة، مقصوصة عند الصفر) وعلى مبلغ السجل الأصلي.
///  • **cancelDebtInstallment (إلغاء دفعة)**: عكس المبالغ والحالة
///    وإعادة اشتقاق labPaid/doctorEarned بنسبة تركيبات العيادة، شاهدة
///    حذف ناعمة للقسط (تحافظ على ترقيم «دفعة N»)، وحذف سجل الدفعة
///    المرتبط (بمعرّفه وإلا بتاريخه).
library;

/// م191/ب-١ — حراسةٌ في **طبقة المنطق** لا في الواجهة وحدها.
///
/// كل الحراسة في هذا التطبيق كانت في نداءات الواجهة، وصفرُ إنفاذٍ في
/// المستودعات — فأيُّ مسارٍ جديد لنفس الفعل يتجاوزها كلها. وهذه الأفعال
/// **مالية مدمِّرة**، فحارسُها هنا يعمل لأي منادٍ حاضرٍ أو قادم.
///
/// و`staffAllowed` يفشل **مفتوحاً** بلا جلسة عمداً (وضع الطبيب المنفرد
/// والاختبارات النقية) — فلا يتغيّر شيءٌ خارج التطبيق الحي.

import '../../data/audit/recycle_bin.dart';
import '../staff/staff_gate.dart' show staffAllowed;
import '../../core/money.dart' show isLedgerAmount, moneyInputError, fromCents, quantize, shareCents, toCents;
import '../../core/utils/js_compat.dart';
import '../../core/utils/uid.dart';
import '../../data/audit/audit_trail.dart' show recordAudit;
import '../../data/license/clinic_access.dart'
    show ClinicReadonlyException, SubscriptionReadOnlyException;
import '../../data/rates/rate_snapshot.dart';
import '../../data/repositories/repositories.dart';
import '../../data/sync/merge/recompute.dart' show recomputeDebts;
import '../patients/audit_log.dart' show appendAudit;
import 'treasury_logic.dart' show activeInstallments;
import 'installment_link.dart';
import '../staff/staff_session.dart' show staffCreatedBy;

typedef JMap = Map<String, Object?>;

void _stampVoidAndDelete(
  BaseRepository repo,
  String id, {
  String reason = 'إلغاء القيد',
}) {
  final cur = repo.getById(id);
  if (cur != null) {
    final nowTs = jsNow();
    final voidedBy = staffCreatedBy() ?? '';
    final audit = appendAudit(
      cur,
      {'_voidedAt': reason},
      at: nowTs,
      valueOverrides: {'_voidedAt': (old: 'نشط', new_: reason)},
    );
    if (audit.isNotEmpty) audit.last['label'] = reason;
    try {
      repo.upsertLocal({
        ...cur,
        '_voidedAt': nowTs,
        if (voidedBy.isNotEmpty) '_voidedBy': voidedBy,
        '_audit': audit,
      }, base: cur);
    } on SubscriptionReadOnlyException {
      // let delete() enforce its neverSynced carve-out
    } on ClinicReadonlyException {
      // let delete() enforce its neverSynced guard
    }
  }
  repo.delete(id);
}

class InstallmentPreview {
  const InstallmentPreview({
    required this.toLab,
    required this.toProfit,
    required this.docShare,
    required this.clinShare,
  });

  final num toLab;
  final num toProfit;
  final num docShare;
  final num clinShare;
}

num _labRemaining(JMap debt) {
  if (debt['type'] != 'prosthetic') return 0;
  final labC = toCents(debt['labValue']);
  final paidC = toCents(debt['labPaid']);
  return labC > paidC ? fromCents(labC - paidC) : 0;
}

num _doctorEarnedFromSavedPayments(
  Repositories repos,
  JMap config,
  String debtId,
) {
  var totalDocC = 0;
  for (final row in repos.records.getByDebtId(debtId)) {
    if (!jsTruthy(row['isDebtPayment'])) continue;
    if (row.containsKey('_docAmount')) {
      totalDocC += toCents(row['_docAmount']);
      continue;
    }
    final snapshot = row['_rateSnapshot'];
    final pct = snapshot is Map
        ? jsNumOr0(snapshot['doctorPct'])
        : resolveDoctorPct(
            config,
            clinic: '${row['clinic'] ?? ''}',
            isPros: true,
            effectiveDate: '${row['date'] ?? ''}',
          );
    final grossC = toCents(row['_fullAmount'] ?? row['amount']);
    final labC = toCents(row['_labAmount']);
    final profitC = grossC > labC ? grossC - labC : 0;
    totalDocC += shareCents(profitC, pct);
  }
  return fromCents(totalDocC);
}

/// previewInst — نسبةُ العيادة/المعالجة حسب يوم الدفعة.
InstallmentPreview previewInstallment(
  JMap config,
  JMap debt,
  num amount, {
  String? effectiveDate,
}) {
  final ip = debt['type'] == 'prosthetic';
  final amtC = toCents(amount);
  final labRemC = ip ? toCents(_labRemaining(debt)) : 0;
  final toLabC = ip ? (amtC < labRemC ? amtC : labRemC) : 0;
  final toProfitC = amtC - toLabC;
  final dp = resolveDoctorPct(
    config,
    clinic: '${debt['clinic'] ?? ''}',
    service: '${debt['service'] ?? ''}',
    isPros: ip,
    effectiveDate: effectiveDate,
  );
  final docC = toProfitC > 0 ? shareCents(toProfitC, dp) : 0;
  return InstallmentPreview(
    toLab: fromCents(toLabC),
    toProfit: fromCents(toProfitC),
    docShare: fromCents(docC),
    // العيادة بالطرح ⇒ docShare + clinShare = toProfit بالضبط بلا غبار.
    clinShare: fromCents(toProfitC - docC),
  );
}

class PayInstallmentResult {
  const PayInstallmentResult({required this.isFull, required this.payRecordId, this.clinic = '', this.replayed = false});

  final bool isFull;
  final String payRecordId;
  final String clinic;
  final bool replayed;
}

/// confirmInst حرفياً — يحدّث الدين **وينشئ سجل الدفعة المرتبط**.
PayInstallmentResult payDebtInstallment(
  Repositories repos,
  JMap config,
  JMap debtRow, {
  required num amount,
  required String date,
  required String payment,
  String incomeDate = '',
  String? requestId,
}) {
  // ignore: parameter_assignments — تُضبَط على القرش مرّة واحدة (م85).
  // دفعة صفر/أ — منع تدمير دفعة مسجّلة (عيب اللقطة القديمة):
  //
  // الدالة كانت تعمل على `debtRow` التي التقطتها البطاقة وقت البناء، ثم
  // تكتبها بـ upsertLocal بلا `base:`. فإن وصلت دفعة من جهاز آخر أثناء فتح
  // النافذة (ثوانٍ تتخللها دورة مزامنة) كانت تُدهَس نهائياً ويولّد المحرك
  // لها شاهدة حذف تنشر الفقدان لكل الأجهزة — أُثبت باختبار: دفعة 400
  // تختفي والمريض يُطالَب بها ثانيةً.
  //
  // الإصلاح: (1) نعيد قراءة الصف الطازج فنرى أي دفعة بعيدة وصلت،
  // (2) نُلحق الدفعة الجديدة بالقائمة الطازجة لا القديمة، (3) نشتق
  // المبالغ من القائمة الكاملة عبر recomputeDebts النقي، (4) نمرّر
  // `base:` فيدمج المحرك القوائم بالمعرّف — فتنجو الدفعتان معاً حتى لو
  // وصلت ثالثة في النافذة الضيقة بين القراءة والكتابة.
  final debtId = '${debtRow['id'] ?? ''}';
  final stored = debtId.isEmpty ? null : repos.debts.getById(debtId);
  if (stored == null || (requestId != null && requestId.trim().isEmpty)) {
    throw ArgumentError('تعذر تحديد الدين أو الدفعة. أعد فتح الدين.');
  }
  final base = Map<String, Object?>.from(stored);
  // م85 — الدفعة مضبوطة على القرش عند الكتابة.
  if (!isLedgerAmount(amount)) throw ArgumentError(moneyInputError);
  amount = quantize(amount);
  // An installment can arrive from another device before the derived
  // columns. Use the live list for the cap and the remaining lab share.
  final debt = recomputeDebts(Map<String, Object?>.from(stored));
  final amountC = toCents(amount);
  if (amount.isNaN || amountC <= 0) {
    throw ArgumentError('يرجى إدخال قيمة دفعة صحيحة');
  }
  if (date.isEmpty) {
    throw ArgumentError('يرجى اختيار تاريخ الدفعة');
  }
  // The confirmation ID survives sync as the installment ID. Replay is
  // checked before the balance limit, including replay of the final payment.
  if (requestId != null) {
    for (final item in (stored['installments'] as List? ?? const [])) {
      if (item is! Map || item['id'] != requestId) continue;
      final record = item['recordId'];
      if (jsTruthy(item['_deleted']) || record is! String || record.isEmpty ||
          toCents(item['amount']) != amountC || item['date'] != date ||
          item['payment'] != payment ||
          (item['incomeDate'] ?? date) != (incomeDate.isEmpty ? date : incomeDate)) {
        throw ArgumentError('تغيّرت الدفعة أو أُلغيت. راجع سجل الدفعات.');
      }
      return PayInstallmentResult(
        isFull: debt['status'] == 'paid', payRecordId: record, replayed: true,
      );
    }
    if (toCents(debtRow['remaining']) != toCents(debt['remaining']) ||
        debtRow['type'] != stored['type']) {
      throw ArgumentError('تغيّر رصيد الدين. راجع الدفعات قبل إعادة التأكيد.');
    }
  }
  if (toCents(stored['paidAmount']) > toCents(debt['paidAmount'])) {
    throw ArgumentError('تفاصيل الأقساط غير مكتملة. أعد تحميل الدين قبل الدفع.');
  }
  final remC = toCents(debt['remaining']);
  if (amountC > remC) {
    throw ArgumentError(
      'الدفعة أكبر من المتبقي (${jsNumOr0(debt['remaining'])})',
    );
  }

  final ip = debt['type'] == 'prosthetic';
  final labRemC = ip ? toCents(_labRemaining(debt)) : 0;
  final toLabC = ip ? (amountC < labRemC ? amountC : labRemC) : 0;
  final toProfitC = amountC - toLabC;
  final toLab = fromCents(toLabC);
  final dp = resolveDoctorPct(
    config,
    clinic: '${debt['clinic'] ?? ''}',
    service: '${debt['service'] ?? ''}',
    isPros: ip,
    effectiveDate: date,
  );

  // دفعة صفر/ج — سجل الدفعة والدين يُكتبان ذرّياً: لا سجلَّ دفعةٍ يتيماً
  // ولا ديناً مدفوعاً بلا أثر خزينة عند انهيار بينهما.
  // م101 — يوم الاحتساب يُخزَّن فقط حين يخالف تاريخ الدفعة.
  final String? incomeDay = (incomeDate.isNotEmpty && incomeDate != date)
      ? incomeDate
      : null;
  return repos.db.transaction(() {
    final installments = [...?(debt['installments'] as List?)];
    final instId = requestId ?? genId();
    final nowTs = jsNow();
    // متبقٍ متوقَّع لعنوان سجل الدفعة (كامل/جزئي) فقط — أما المبالغ المخزَّنة
    // فتشتقّها recomputeDebts من قائمة الأقساط الكاملة في النهاية.
    final predRemC = remC > amountC ? remC - amountC : 0;
    final isFull = predRemC == 0;

    final payRecId = genId();
    final service = '${debt['service'] ?? ''}';
    if (ip) {
      // labPaid تشتقّه recomputeDebts (min(labValue, paid)) من القائمة.
      // نحفظ docAmount داخل القسط نفسه كي تعيد recomputeDebts اشتقاق doctorEarned
      // عبر الأجهزة بعد دمج الأقساط بلا فقدان نصيب أي دفعة أوفلاين.
      final dProfit = toProfitC > 0 ? fromCents(shareCents(toProfitC, dp)) : 0;
      if (toProfitC > 0) {
        debt['doctorEarned'] = fromCents(
          toCents(debt['doctorEarned']) + toCents(dProfit),
        );
      }
      final svcLabel = service.isNotEmpty
          ? 'دفعة تركيبات — $service'
          : 'تركيبات (دفعة دين)';
      installments.add({
        'id': instId, 'amount': amount, 'docAmount': dProfit,
        'date': date, 'payment': payment,
        'createdBy': ?staffCreatedBy(), // م120 — هوية المُدخِل
        'incomeDate': ?incomeDay,
        'recordId': payRecId, 'createdAt': nowTs,
      });
      repos.records.upsertLocal({
        'id': payRecId, 'date': date, 'name': debt['name'],
        'createdBy': ?staffCreatedBy(), // م120
        'amount': amount, '_fullAmount': amount,
        '_labAmount': toLab, '_docAmount': dProfit,
        '_rateSnapshot': buildRateSnapshot(
          config,
          clinic: '${debt['clinic'] ?? ''}',
          service: service,
          isPros: true,
          effectiveDate: date,
        ),
        'clinic': debt['clinic'], 'service': svcLabel, 'payment': payment,
        'incomeDate': ?incomeDay,
        // م181 — سكّ الهوية: سجل الدفعة يرث هاتف دينه ومعرّف مريضه، فلا
        // ينزلق «بلا رقم» شبحاً يوازي سميّاً حقيقياً في قوائم المرضى.
        if (jsTruthy(debt['phone'])) 'phone': debt['phone'],
        'patient_id': ?resolvePid(debt),
        // م76 — أرقام لا منطقيات. هذه الأعلام أعمدة مرقّاة في `records`
        // فكان `_bindable` ينقذها بالمصادفة لا بالتصميم؛ وإسقاط أيٍّ منها
        // من قائمة الأعمدة يوماً كان سيحوّلها صامتاً إلى منطقيات في كتلة
        // `data` — وهي علّة التركيبات نفسها بحذافيرها.
        'isDebt': 0, 'isPros': 0, 'isDebtPayment': 1,
        'debtId': debt['id'],
        'debtPaymentType': isFull ? 'full' : 'partial',
        '_activityAt': nowTs, '_t': 'r',
      });
    } else {
      final svcLabel = service.isNotEmpty ? 'دفعة دين — $service' : 'دفعة دين';
      installments.add({
        'id': instId, 'amount': amount, 'date': date, 'payment': payment,
        'createdBy': ?staffCreatedBy(), // م120 — هوية المُدخِل
        'incomeDate': ?incomeDay,
        'recordId': payRecId, 'createdAt': nowTs,
      });
      repos.records.upsertLocal({
        'id': payRecId, 'date': date, 'name': debt['name'],
        'createdBy': ?staffCreatedBy(), // م120
        'amount': amount, '_fullAmount': amount,
        '_rateSnapshot': buildRateSnapshot(
          config,
          clinic: '${debt['clinic'] ?? ''}',
          service: service,
          isPros: false,
          effectiveDate: date,
        ),
        'clinic': debt['clinic'], 'service': svcLabel, 'payment': payment,
        'incomeDate': ?incomeDay,
        // م181 — سكّ الهوية (توأم فرع التركيبات أعلاه).
        if (jsTruthy(debt['phone'])) 'phone': debt['phone'],
        'patient_id': ?resolvePid(debt),
        'isDebt': 0, 'isPros': 0, 'isDebtPayment': 1, // م76 — أرقام لا منطقيات
        'debtId': debt['id'],
        'debtPaymentType': isFull ? 'full' : 'partial',
        '_activityAt': nowTs, '_t': 'r',
      });
    }

    debt['installments'] = installments;
    // اشتقاق paidAmount/remaining/status (وlabPaid/doctorEarned) من قائمة الأقساط
    // الكاملة — تمرير `base:` يجعل المحرك يدمج القوائم بالمعرّف فتنجو أي دفعة بعيدة.
    final merged = recomputeDebts(debt);
    repos.debts.upsertLocal(merged, base: base);
    recordAudit(
      repos.db,
      action: 'debt.pay',
      entity: 'debts',
      entityId: debtId,
      detail: {
        'amount': amount,
        'instId': instId,
        'payRecordId': payRecId,
        'isPros': ip ? 1 : 0,
      },
    );
    final storedNow = repos.debts.getById(debtId);
    final fullNow = storedNow == null
        ? isFull
        : '${storedNow['status']}' == 'paid';
    return PayInstallmentResult(isFull: fullNow, payRecordId: payRecId,
        clinic: '${debt['clinic'] ?? ''}'.trim());
  }); // repos.db.transaction
}

/// confirmEditDebt حرفياً — التعديل مع الانعكاس على التركيبة/السجل الأصلي.
///
/// م191/ب-١ — صارت تعيد `bool` بدل `void` كي تُبلّغ المنادي بالمنع كما
/// تفعل أخواتها (`forgiveDebt` بـnull و`deleteDebtCascade` بصفر). المنادون
/// الحاليون يتجاهلون القيمة فلا يتغيّر سلوكهم.
bool editDebt(
  Repositories repos,
  JMap config,
  String debtId, {
  required String name,
  required String phone,
  required String notes,
  num? total,
  num? expectedTotal,
}) {
  if (!staffAllowed('debts.manage')) return false; // م191/ب-١
  final existing = repos.debts.getById(debtId);
  if (existing == null) return false;
  final base = Map<String, Object?>.from(existing);
  var debt = Map<String, Object?>.from(existing);
  final originalTotalC = toCents(
    debt['total'] ?? debt['totalAmount'] ?? debt['total_amount'],
  );
  if (expectedTotal != null && toCents(expectedTotal) != originalTotalC) {
    throw ArgumentError('تغيّر إجمالي الدين. راجع المبلغ قبل الحفظ.');
  }

  if (name.trim().isNotEmpty) debt['name'] = name.trim();
  debt['phone'] = phone.trim();
  debt['notes'] = notes.trim();

  num? qTotal;
  var totalChanged = false;
  if (total != null) {
    if (!total.isFinite || toCents(total) <= 0) {
      throw ArgumentError('يرجى إدخال قيمة إجمالي صحيحة');
    }
    if (!isLedgerAmount(total)) throw ArgumentError(moneyInputError);
    qTotal = quantize(total);
    final newTotalC = toCents(qTotal);
    totalChanged = newTotalC != originalTotalC;
    if (totalChanged) {
      if (!completeInstallments(debt)) {
        throw ArgumentError('تغيّرت الأقساط. أعد تحميل الدين قبل تعديل الإجمالي.');
      }
      final paidC = toCents(recomputeDebts(debt)['paidAmount']);
      if (newTotalC < paidC) {
        throw ArgumentError(
          'لا يمكن أن يقل الإجمالي عن المدفوع (${fromCents(paidC)})',
        );
      }
      if (debt.containsKey('total_amount')) debt['total_amount'] = qTotal;
      debt['totalAmount'] = qTotal;
      debt['total'] = qTotal;
      debt = recomputeDebts(debt);
    }
  }
  // دفعة صفر/ج — الدين وانعكاسه على التركيبة/السجل ذرّياً.
  repos.db.transaction(() {
    repos.debts.upsertLocal(debt, base: base);

    if (totalChanged &&
        debt['type'] == 'prosthetic' &&
        jsTruthy(debt['prostheticId'])) {
      final p = repos.prosthetics.getById('${debt['prostheticId']}');
      if (p != null) {
        final netC = toCents(qTotal!) - toCents(debt['labValue']);
        // نسبة تركيبات العيادة من اللقطة المجمّدة، لا العامة (إصلاح #3).
        final snap = p['_rateSnapshot'];
        final snapPct = snap is Map ? jsNumber(snap['doctorPct']) : double.nan;
        final dp = snapPct.isFinite
            ? snapPct
            : jsNumOr0(
                buildRateSnapshot(
                  config,
                  clinic: '${p['clinic'] ?? ''}',
                  service: '${p['service'] ?? ''}',
                  isPros: true,
                  effectiveDate: '${p['date'] ?? ''}',
                )['doctorPct'],
              );
        final docC = shareCents(netC, dp);
        repos.prosthetics.upsertLocal({
          ...p,
          'total': qTotal,
          'doctorShare': fromCents(docC),
          'clinicShare': fromCents(netC - docC),
          'name': debt['name'],
        }, base: p);
      }
    }
    if (totalChanged &&
        debt['type'] == 'regular' &&
        jsTruthy(debt['recordId'])) {
      final r = repos.records.getById('${debt['recordId']}');
      if (r != null) {
        repos.records.upsertLocal({
          ...r,
          'amount': qTotal,
          'name': debt['name'],
        }, base: r);
      }
    }
    recordAudit(
      repos.db,
      action: 'debt.edit',
      entity: 'debts',
      entityId: debtId,
      detail: {
        'totalChanged': totalChanged ? 1 : 0,
        if (totalChanged && qTotal != null) 'total': qTotal,
      },
    );
  }); // repos.db.transaction
  return true;
}

/// forgiveDebt حرفياً — مسامحة بالمبلغ المتبقي: الإجمالي يصبح المدفوع
/// فعلياً. يعيد الإجمالي الجديد، أو null إن كان الدين غير موجود/مسدداً.
num? forgiveDebt(
  Repositories repos,
  JMap config,
  String debtId, {
  num? expectedRemaining,
}) {
  if (!staffAllowed('debts.manage')) return null; // م191/ب-١
  final existing = repos.debts.getById(debtId);
  if (existing == null || existing['status'] == 'paid') return null;
  final base = Map<String, Object?>.from(existing);
  if (!completeInstallments(existing)) return null;
  final paidC = toCents(recomputeDebts(existing)['paidAmount']);
  final newTotal = fromCents(paidC);
  final origTotalC = toCents(
    existing['total'] ?? existing['totalAmount'] ?? existing['total_amount'],
  );
  final forgivenC = origTotalC - paidC;
  if (forgivenC <= 0 ||
      (expectedRemaining != null && toCents(expectedRemaining) != forgivenC)) {
    return null;
  }
  final debt = recomputeDebts({
    ...existing,
    if (existing.containsKey('total_amount')) 'total_amount': newTotal,
    'totalAmount': newTotal,
    'total': newTotal,
  });
  // دفعة صفر/ج — المسامحة وانعكاسها ذرّياً.
  repos.db.transaction(() {
    repos.debts.upsertLocal(debt, base: base);

    if (jsTruthy(debt['prostheticId'])) {
      final old = repos.prosthetics.getById('${debt['prostheticId']}');
      if (old != null) {
        // معمل التركيبة نفسها (حرفية الأصل — لا معمل الدين).
        final netC = toCents(newTotal) - toCents(old['labValue']);
        final clampedNetC = netC > 0 ? netC : 0;
        // نسبة تركيبات العيادة من اللقطة المجمّدة، لا العامة (إصلاح #3).
        final snap = old['_rateSnapshot'];
        final snapPct = snap is Map ? jsNumber(snap['doctorPct']) : double.nan;
        final dp = snapPct.isFinite
            ? snapPct
            : jsNumOr0(
                buildRateSnapshot(
                  config,
                  clinic: '${old['clinic'] ?? ''}',
                  service: '${old['service'] ?? ''}',
                  isPros: true,
                  effectiveDate: '${old['date'] ?? ''}',
                )['doctorPct'],
              );
        final docC = shareCents(clampedNetC, dp);
        repos.prosthetics.upsertLocal({
          ...old,
          'total': newTotal,
          'doctorShare': fromCents(docC),
          'clinicShare': fromCents(clampedNetC - docC),
        }, base: old);
      }
    }
    if (jsTruthy(debt['recordId'])) {
      final r = repos.records.getById('${debt['recordId']}');
      if (r != null) {
        repos.records.upsertLocal({...r, 'amount': newTotal}, base: r);
      }
    }
    recordAudit(
      repos.db,
      action: 'debt.forgive',
      entity: 'debts',
      entityId: debtId,
      detail: {
        'newTotal': newTotal,
        'forgiven': fromCents(forgivenC),
      },
    );
  }); // repos.db.transaction
  return newTotal;
}

/// doCancelPayPopupInst حرفياً — إلغاء دفعة **بمعرّفها** (لا بموضعها:
/// القائمة معكوسة للعرض والمصفوفة يعاد فرزها بعد المزامنة).
bool cancelDebtInstallment(
  Repositories repos,
  JMap config,
  String debtId,
  String instId,
) {
  // م191/ب-١ — إلغاء دفعةٍ مسجَّلة كان **بلا أي فحص**، وهو بعينه سيناريو
  // التلاعب الذي وُجد توقيعُ الإدارة لأجله (انظر رأس staff_gate).
  if (!staffAllowed('debts.manage')) return false;
  final existing = repos.debts.getById(debtId);
  if (existing == null || instId.isEmpty || !completeInstallments(existing)) return false;
  var debt = Map<String, Object?>.from(existing);
  final matches = activeInstallments(
    debt,
  ).where((el) => '${el['id'] ?? ''}' == instId).toList();
  if (matches.length != 1) return false;
  final inst = matches.first;
  final instAmt = jsNumOr0(inst['amount']);
  final ip = debt['type'] == 'prosthetic';

  // شاهدة حذف ناعمة (العنصر يبقى بمعرّفه) — الدمج يحوّلها شاهدة دائمة
  // على كل النسخ فلا «تنبعث» الدفعة من جديد.
  debt['installments'] = [
    for (final el in [...?(debt['installments'] as List?)])
      if (el is Map && '${el['id'] ?? ''}' == instId)
        {...el, '_deleted': 1}
      else
        el,
  ];
  // دفعة صفر/ج — إلغاء الدفعة وحذف سجلها ذرّياً: لا دينَ عُكست دفعته بينما
  // سجل الخزينة باقٍ (أو العكس) عند انهيار بينهما.
  // Confirm the inverse link against the original list before the void.
  final receipts = repos.records.getByDebtId(debtId);
  final items = existing['installments'] as List;
  final linked = receipts.where((r) {
    if (!jsTruthy(r['isDebtPayment']) || r['clinic'] != existing['clinic']) {
      return false;
    }
    return jsTruthy(inst['recordId'])
        ? inst['recordId'] == r['id']
        : samePayment(r, inst);
  }).toList();
  if (linked.length != 1) return false;
  final index = matchingInstallment(repos, items, linked.single, receipts: receipts);
  if (index < 0 || '${items[index]['id']}' != instId) return false;
  repos.db.transaction(() {
    _stampVoidAndDelete(
      repos.records, '${linked.single['id']}', reason: 'إلغاء دفعة',
    );
    debt = recomputeDebts(debt);
    final remActive = activeInstallments(debt);
    if (ip &&
        (remActive.isEmpty || remActive.any((el) => el['docAmount'] == null))) {
      debt['doctorEarned'] = _doctorEarnedFromSavedPayments(
        repos,
        config,
        debtId,
      );
    }
    repos.debts.upsertLocal(debt, base: existing);
    recordAudit(
      repos.db,
      action: 'debt.void',
      entity: 'debts',
      entityId: debtId,
      detail: {
        'voided': 1,
        'actionType': 'installment_cancel',
        'instId': instId,
        'amount': instAmt,
      },
    );
  });
  return true;
}

/// delDebt حرفياً — حذف الدين وكل سجلات دفعاته والسجل الأصلي/التركيبة
/// (شواهد تتزامن). يعيد عدد الصفوف المحذوفة.
int deleteDebtCascade(Repositories repos, String debtId) {
  if (!staffAllowed('debts.manage')) return 0; // م191/ب-١
  final debt = repos.debts.getById(debtId);
  if (debt == null) return 0;
  // دفعة صفر/ج — الحذف التعاقبي ذرّي: لا يبقى سجل دفعة يتيم أو تركيبة معلّقة
  // إن انهار التطبيق وسط السلسلة.
  return repos.db.transaction(() {
    final batch = DeletionBatch(repos.db);
    void remove(BaseRepository repo, String key) =>
        batch.capture(repo, key, () => _stampVoidAndDelete(repo, key));
    var deleted = 0;
    for (final r in repos.records.getAll()) {
      if (jsTruthy(r['isDebtPayment']) && r['debtId'] == debtId) {
        remove(repos.records, '${r['id']}');
        deleted++;
      }
    }
    if (jsTruthy(debt['prostheticId'])) {
      remove(repos.prosthetics, '${debt['prostheticId']}');
      deleted++;
    }
    if (jsTruthy(debt['recordId'])) {
      remove(repos.records, '${debt['recordId']}');
      deleted++;
    }
    remove(repos.debts, debtId);
    recordAudit(
      repos.db,
      action: 'debt.void',
      entity: 'debts',
      entityId: debtId,
      detail: {
        'voided': 1,
        'deletedCount': deleted + 1,
        'total': jsNumOr0(jsOr(debt['totalAmount'], debt['total'])),
      },
    );
    batch.finish();
    return deleted + 1;
  });
}
