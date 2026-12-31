/// أفعال ملف المريض — نقل حرفي من PatientProfile.vue:
///   • **updateRecAmount**: تعديل قيمة سجل/تركيبة — التركيبة يعاد حساب
///     حصتيها من لقطة النسبة **المجمدة** في الصف (أو نسبة تركيبات
///     العيادة الحالية للصفوف القديمة بلا لقطة)، لا النسبة العامة أبداً.
///   • **deleteEntryCascade** (delRec): حذف تركيبة/سجل — الدين المرتبط
///     يُحذف مع كل سجلات دفعاته؛ وحذف «سجل دفعة» يعيد حساب دينه
///     (المدفوع/المتبقي/الحالة، وللتركيبات labPaid وdoctorEarned بنسبة
///     العيادة) ويزيل قسطه من القائمة.
library;

import '../../data/audit/recycle_bin.dart';
import '../finance/installment_link.dart';
import '../staff/staff_gate.dart' show staffAllowed;
import 'audit_log.dart' show appendAudit;
import 'treatment_plan_store.dart';
import '../../core/money.dart' show isLedgerAmount, fromCents, quantize, shareCents, toCents;
import '../../data/audit/audit_trail.dart' show AuditAction, recordAudit;
import '../../data/license/clinic_access.dart'
    show ClinicReadonlyException, SubscriptionReadOnlyException;
import '../../data/sync/merge/config_tombs.dart';
import '../../data/sync/merge/recompute.dart'
    show activeInstallments, recomputeDebts;
import '../../core/utils/js_compat.dart';
import '../../data/db/local_db.dart' show LocalDb;
import 'clinic_scope.dart' show clinicScopedRemove;
import 'patient_scope_rows.dart' show patientScopedRows, patientHasAnyRows;
import 'patients_logic.dart' show IdentityIndex, rowMatchesIdentity;
import '../staff/staff_session.dart' show staffCreatedBy;
import '../xrays/xray_store.dart' show XrayStore, xrayGalleryKey;
import '../../data/rates/rate_snapshot.dart';
import '../../data/repositories/repositories.dart';
import '../xrays/storage_meter.dart' show StorageMeter;
import '../xrays/xray_pipeline.dart'
    show XrayUploadQueue, enqueuePendingDelete, markXrayDeleted;
import '../xrays/xray_delete.dart' show applyXrayDeletes, XrayDeleteTarget;
import '../../data/sync/context.dart' show SyncContext;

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

bool _syncPayment(Repositories repos, JMap old, JMap row) {
  if (!staffAllowed('debts.manage') || !jsTruthy(old['debtId'])) return false;
  final debt = repos.debts.getById('${old['debtId']}');
  if (debt == null || debt['clinic'] != old['clinic']) return false;
  if (!completeInstallments(debt)) return false;
  final items = [...?(debt['installments'] as List?)];
  final index = matchingInstallment(repos, items, old);
  if (index < 0) return false;
  final item = items[index] as Map;
  final oldC = toCents(old['_fullAmount'] ?? old['amount']);
  final newC = toCents(row['amount']);
  if (newC <= 0) return false;
  // The lab and doctor allocations of downstream prosthetic installments
  // cannot be changed by editing the gross amount of a single receipt.
  if (debt['type'] == 'prosthetic' || old['_docAmount'] != null) {
    if (toCents(old['amount']) != newC) return false;
  } else {
    row['_fullAmount'] = row['amount'];
  }
  final next = <String, Object?>{
    ...Map<String, Object?>.from(item),
    'recordId': row['id'],
    'amount': row['_fullAmount'] ?? row['amount'],
    'date': row['date'],
    if (jsTruthy(row['payment'])) 'payment': row['payment'],
  };
  _applyIncomeDate(next, '${row['incomeDate'] ?? ''}');
  items[index] = next;
  final updated = recomputeDebts({...debt, 'installments': items});
  final total = toCents(debt['total'] ?? debt['totalAmount'] ?? debt['total_amount']);
  final paid = toCents(updated['paidAmount']);
  if (paid > total) return false;
  if (newC != oldC) row['debtPaymentType'] = paid == total ? 'full' : 'partial';
  repos.debts.upsertLocal(updated, base: debt);
  return true;
}

bool _syncLinkedOriginDebt(
  Repositories repos, {
  required String type,
  required JMap oldRow,
  required num newAmount,
  num? labValue,
}) {
  JMap? debt;
  final rawDebtId = '${oldRow['debtId'] ?? ''}';
  if (rawDebtId.isNotEmpty && !jsTruthy(oldRow['isDebtPayment'])) {
    debt = repos.debts.getById(rawDebtId);
  }
  if (debt == null && jsTruthy(oldRow['isDebt'])) {
    final field = type == 'p' ? 'prostheticId' : 'recordId';
    for (final d in repos.debts.getByJsonFieldIn(field, ['${oldRow['id']}'])) {
      if (d[field] == oldRow['id']) {
        if (debt != null) return false;
        debt = d;
      }
    }
  }
  if (debt == null) return !jsTruthy(oldRow['isDebt']) && rawDebtId.isEmpty;
  if (debt['clinic'] != oldRow['clinic']) return false;
  final origin = debt[type == 'p' ? 'prostheticId' : 'recordId'];
  if (jsTruthy(origin) && origin != oldRow['id']) return false;
  final paidC = toCents(debt['paidAmount'] ?? recomputeDebts(debt)['paidAmount']);
  final newC = toCents(newAmount);
  if (newC < paidC) return false;
  if (type == 'p' && paidC > 0 && toCents(labValue) != toCents(debt['labValue'])) {
    return false;
  }
  final nextDebt = recomputeDebts({
    ...debt,
    'total': newAmount,
    'totalAmount': newAmount,
    'total_amount': newAmount,
    if (type == 'p' && labValue != null) 'labValue': labValue,
  });
  if (toCents(nextDebt['paidAmount']) != paidC) return false;
  repos.debts.upsertLocal(nextDebt, base: debt);
  return true;
}

/// updateRecAmount — يعيد true عند التطبيق.
bool updateRecAmount(
  Repositories repos,
  JMap config, {
  required String id,
  required String type, // 'p' | 'r'
  required num newAmount,
  num? labValue,
  String? date,
  String? payment,
  String? service,
  // م102 — يوم احتساب الإيراد: null = لا تغيير؛ فارغ أو مساوٍ للتاريخ =
  // مسح الحقل (يُحسب بيوم السجل)؛ قيمة أخرى = تعيينها (إيراد اليوم).
  String? incomeDate,
}) {
  if (!isLedgerAmount(newAmount) ||
      (labValue != null && !isLedgerAmount(labValue))) {
    return false;
  }
  return repos.db.transaction(() {
    final qAmount = quantize(newAmount);
    if (type == 'p') {
      final old = repos.prosthetics.getById(id);
      if (old == null) return false;
      final lab = labValue != null ? quantize(labValue) : quantize(old['labValue']);
      final netC = toCents(qAmount) - toCents(lab);
      final snap = old['_rateSnapshot'];
      final snapPct = snap is Map ? num.tryParse('${snap['doctorPct']}') : null;
      final prosPct =
          snapPct ??
          jsNumOr0(
            buildRateSnapshot(
              config,
              clinic: '${old['clinic'] ?? ''}',
              isPros: true,
              effectiveDate: date ?? '${old['date'] ?? ''}',
            )['doctorPct'],
          );
      final docC = shareCents(netC, prosPct);
      final changes = <String, Object?>{
        'total': qAmount,
        'labValue': lab,
        if (date != null && date.isNotEmpty) 'date': date,
        if (payment != null && payment.isNotEmpty) 'payment': payment,
      };
      final row = <String, Object?>{
        ...old,
        ...changes,
        'doctorShare': fromCents(docC),
        'clinicShare': fromCents(netC - docC),
        '_edited': true,
        '_audit': appendAudit(old, changes),
      };
      _applyIncomeDate(row, incomeDate);
      if (!_syncLinkedOriginDebt(
        repos,
        type: 'p',
        oldRow: old,
        newAmount: qAmount,
        labValue: lab,
      )) {
        return false;
      }
      repos.prosthetics.upsertLocal(row, base: old);
      recordAudit(
        repos.db,
        action: 'record.edit',
        entity: 'prosthetics',
        entityId: id,
        detail: {
          'newAmount': qAmount,
          'labValue': lab,
        },
      );
      return true;
    }
    final old = repos.records.getById(id);
    if (old == null) return false;
    final changes = <String, Object?>{
      'amount': qAmount,
      if (date != null && date.isNotEmpty) 'date': date,
      if (payment != null && payment.isNotEmpty) 'payment': payment,
      if (service != null && service.isNotEmpty) 'service': service,
    };
    final row = <String, Object?>{
      ...old,
      ...changes,
      '_edited': true,
      '_audit': appendAudit(old, changes),
    };
    _applyIncomeDate(row, incomeDate);
    if (jsTruthy(old['isDebtPayment'])) {
      if (!_syncPayment(repos, old, row)) return false;
    } else if (!_syncLinkedOriginDebt(
      repos,
      type: 'r',
      oldRow: old,
      newAmount: qAmount,
    )) {
      return false;
    }
    repos.records.upsertLocal(row, base: old);
    recordAudit(
      repos.db,
      action: 'record.edit',
      entity: 'records',
      entityId: id,
      detail: {'newAmount': qAmount},
    );
    return true;
  });
}

/// م102 — تطبيق يوم الاحتساب على صفٍّ قبل كتابته (انظر عقد المعامل أعلاه).
void _applyIncomeDate(Map<String, Object?> row, String? incomeDate) {
  if (incomeDate == null) return;
  if (incomeDate.isEmpty || incomeDate == '${row['date'] ?? ''}') {
    row.remove('incomeDate');
  } else {
    row['incomeDate'] = incomeDate;
  }
}

/// deleteEntryCascade — يعيد عدد الصفوف المحذوفة/المعدلة.
int deleteEntryCascade(
  Repositories repos,
  JMap config, {
  required String id,
  bool replacing = false,
  required String source, // 'p' | 'r'
}) {
  return repos.db.transaction(() {
    final batch = DeletionBatch(repos.db);
    void remove(BaseRepository repo, String key) =>
        batch.capture(repo, key, () => _stampVoidAndDelete(repo, key));
    var touched = 0;
    if (source == 'p') {
      final p = repos.prosthetics.getById(id);
      if (jsTruthy(p?['isDebt'])) {
        // S2-B — دَينُ هذه التركيبة بفهرس `prostheticId`، ودفعاتُه بفهرس `debtId`
        // (لا حلقتان متداخلتان على الجدولين كاملين).
        JMap? debt;
        for (final d in repos.debts.getByJsonFieldIn('prostheticId', [id])) {
          if (d['prostheticId'] == id) {
            debt = d;
            break;
          }
        }
        if (debt != null) {
          for (final r in repos.records
              .getByBlobNames(['${debt['id']}'], column: 'debtId')) {
            if (jsTruthy(r['isDebtPayment']) && r['debtId'] == debt['id']) {
              remove(repos.records, '${r['id']}');
              touched++;
            }
          }
          remove(repos.debts, '${debt['id']}');
          touched++;
        }
      }
      remove(repos.prosthetics, id);
      if (p != null || touched > 0) {
        recordAudit(
          repos.db,
          action: AuditAction.deleteRecord,
          entity: 'prosthetics',
          entityId: id,
          detail: {'voided': 1, 'touched': touched + 1, 'source': source},
        );
      }
      if (!replacing) batch.finish();
      return touched + 1;
    }

    final r = repos.records.getById(id);
    if (r == null) return 0;

    // حذف سجل دفعة: عكسها على دينها مع تحويل القسط إلى شاهد حذف متزامن.
    if (jsTruthy(r['isDebtPayment'])) {
      if (!staffAllowed('debts.manage') || !jsTruthy(r['debtId'])) return 0;
      final debt0 = repos.debts.getById('${r['debtId']}');
      if (debt0 == null || debt0['clinic'] != r['clinic']) return 0;
      if (!completeInstallments(debt0)) return 0;
      var debt = Map<String, Object?>.from(debt0);
      final ip = debt['type'] == 'prosthetic';
      final insts = [...?(debt['installments'] as List?)];
      final idx = matchingInstallment(repos, insts, r);
      if (idx < 0) return 0;
      final activeBefore = activeInstallments(insts);
      final allHaveDocAmt =
          activeBefore.isNotEmpty &&
          activeBefore.every((el) => el['docAmount'] != null);
      final willTombstone =
          insts[idx] is Map &&
          (insts[idx] as Map)['id'] != null &&
          '${(insts[idx] as Map)['id']}'.isNotEmpty;
      if (ip && (!willTombstone || !allHaveDocAmt)) {
        final int removedDocC;
        if (r.containsKey('_docAmount')) {
          removedDocC = toCents(r['_docAmount']);
        } else {
          final snap = r['_rateSnapshot'];
          final dp = snap is Map
              ? jsNumOr0(snap['doctorPct'])
              : jsNumOr0(
                  buildRateSnapshot(
                    config,
                    clinic: '${debt['clinic'] ?? ''}',
                    isPros: true,
                    effectiveDate: '${r['date'] ?? ''}',
                  )['doctorPct'],
                );
          final grossC = toCents(r['_fullAmount'] ?? r['amount']);
          final labC = toCents(r['_labAmount']);
          final profitC = grossC > labC ? grossC - labC : 0;
          removedDocC = shareCents(profitC, dp);
        }
        final prevDocC = toCents(debt['doctorEarned']);
        debt['doctorEarned'] = fromCents(
          prevDocC > removedDocC ? prevDocC - removedDocC : 0,
        );
      }
      final target = insts[idx];
      if (target is Map &&
          target['id'] != null &&
          '${target['id']}'.isNotEmpty) {
        insts[idx] = {...target, '_deleted': 1};
      } else {
        // صفٌّ قديم بلا معرّف قسط (مثل اختبارات البذور التراثية).
        insts.removeAt(idx);
      }
      debt['installments'] = insts;
      debt = recomputeDebts(debt);
      repos.debts.upsertLocal(debt, base: debt0);
      touched++;
    }

    // حذف أصل دين: دينه المرتبط + كل دفعاته.
    if (jsTruthy(r['isDebt'])) {
      JMap? debt;
      for (final d in repos.debts.getByJsonFieldIn('recordId', [id])) {
        if (d['recordId'] == id) {
          debt = d;
          break;
        }
      }
      if (debt != null) {
        for (final rec in repos.records
            .getByBlobNames(['${debt['id']}'], column: 'debtId')) {
          if (jsTruthy(rec['isDebtPayment']) && rec['debtId'] == debt['id']) {
            remove(repos.records, '${rec['id']}');
            touched++;
          }
        }
        remove(repos.debts, '${debt['id']}');
        touched++;
      }
    }

    remove(repos.records, id);
    recordAudit(
      repos.db,
      action: AuditAction.deleteRecord,
      entity: 'records',
      entityId: id,
      detail: {
        'voided': 1,
        'touched': touched + 1,
        'source': source,
        if (jsTruthy(r['isDebtPayment'])) 'isDebtPayment': 1,
      },
    );
    if (!replacing && !jsTruthy(r['isDebtPayment'])) batch.finish();
    return touched + 1;
  });
}

/// deletePatientData — الحذف السلطوي الشامل حرفياً: كل سجلات/تركيبات/
/// ديون/مواعيد المريض + صفوف أشعته + صف المرضى + الكتل المسماة في
/// config (المعلومات الطبية، خطط العلاج، مفاتيح الأشعة وبياناتها).
///
/// م142 — تعطّف الحذف على كائنات R2 والحصة: كل مفتاح أشعة يُزال من المعرض
/// يُختَم بحارس المحذوف (`markXrayDeleted`) كي لا يبعثه جهازٌ نظير عبر دمج
/// الإعدادات، ويُصفّ في طابور حذف R2 (`enqueuePendingDelete`)، وتُحرَّر
/// مساحته من الحصة (`meter.removeKey`). المنادي يصرّف الطابور فوراً عند
/// الاتصال (drainNow) ويبلّغ الخادم. [db] و[meter] مطلوبان لهذا التعطّف.
List<JMap> patientImagesForDeletion(Repositories repos,String name,String phone,String clinic,String patientId) {
  final nm=name.trim();
  final exact=patientId.trim();
  final oc=repos.db.ownerClause();
  final matches=repos.db.query("select id from patients where _deleted=0 and trim(name)=?${oc.sql} limit 2",[nm,...oc.params]);
  final ambiguous=matches.length>1 || (exact.isNotEmpty && matches.isNotEmpty && matches.first['id']!=exact);
  final rows=<String,JMap>{
    for(final r in repos.xrays.galleryRows(clinic,nm,phone:phone)) '${r['id']}':r,
    if(!ambiguous) for(final r in repos.xrays.getByPatient(nm)) '${r['id']}':r,
  };
  final cid=clinicKeyFor(clinic);
  final identity=exact.isNotEmpty?exact:patientKeyFor(name:nm,phone:phone);
  return rows.values.where((r){
    final rc='${r['clinic_id']??''}';
    if(cid.isNotEmpty && rc.isNotEmpty && cid!=rc) return false;
    if(!ambiguous) return true;
    return identity!=null && identity!=nm && r['patient_id']==identity;
  }).toList();
}

int deletePatientData(
  Repositories repos,
  JMap config, {
  required String name,
  String patientId = '',
  String clinic = '',
  // م-عزل الهوية — [identity] (p:هاتف / none) و[phone] يحصران الحذف
  // بهوية الملف المفتوح: سميُّ المريض (بهاتف مختلف) لا تُمس بياناته.
  // فارغةٌ = حذف كل صفوف الاسم في العيادة (السلوك القائم — م35).
  String identity = '',
  String phone = '',
  required LocalDb db,
  required StorageMeter meter,
  // م418 — مخزن الأشعة الفعلي: حذف المريض يحذف **ملف الصورة من القرص** لا
  // صفَّها وحده. التنبيه يعد بشمول الصور — فلا تبقى على الجهاز بلا مالك.
  XrayStore? xrayStore,
  // م420 — 🔴 **الحذف الحقيقي من R2** (بلاغ المالك: «حذفت المريض لكن الصورة
  // باقية في النسخ الاحتياطي»). بلا [queue]/[syncCtx] كانت صور المحذوف تُمحى
  // من الجهاز وحده وتبقى كائناتها في R2 السحابي وتعود بجهازٍ آخر. معهما يمرّ
  // الحذف بطابور R2 + حارس المحذوف + تحرير الحصة (الدلالة الكاملة م352).
  XrayUploadQueue? queue,
  SyncContext? syncCtx,
  bool recycle=true,
}) {
  final nm = name.trim();
  if (nm.isEmpty) return 0;
  final batch=DeletionBatch(db);
  if (syncCtx?.isStaleEpoch==true) return 0;
  final result=db.transaction((){
  final cl = clinic.trim();
  final exact = patientId.trim();
  final idPhone = phone.replaceAll(RegExp(r'[^0-9]'), '');
  // م181 — نطاق الهوية بالحلّال الموروث: دفعةُ ما قبل م181 بلا هاتفٍ
  // تتبع دينَها فتُحذف مع صاحبها (كانت تفلت من الحذف فتبقى شبحاً يتيماً).
  // S2-B — صفوفُ هذا المريض وروابطُها فقط (لا الجداولُ كاملة).
  final scope = patientScopedRows(repos, name: nm, patientId: exact);
  final idIdx = IdentityIndex(scope.records, scope.prosthetics, scope.debts);
  // م35 (قرار مالك): [clinic] غير الفارغة تحصر الحذف بصفوف تلك العيادة
  // — مريض العيادة الأخرى بنفسه الاسم لا يُمس. الصف **بلا عيادة** (إرث)
  // يظهر في كل الملفات فيُحذف مع أي منها (سياسة الأشعة نفسها).
  // م-عزل الهوية — الهوية غير الفارغة تحصر أكثر: صفوف تلك الهوية وحدها.
  bool inScope(JMap r) {
    if (exact.isNotEmpty) {
      if ('${r['patient_id'] ?? ''}'.trim() != exact) return false;
    } else {
      if ('${r['name'] ?? ''}'.trim() != nm) return false;
      if (!rowMatchesIdentity(r, identity, idIdx)) return false;
    }
    if (cl.isEmpty) return true;
    final rc = '${r['clinic'] ?? ''}'.trim();
    return rc.isEmpty || rc == cl;
  }

  var touched = 0;
  void wipe(List<JMap> rows, BaseRepository repo) {
    for (final r in rows) {
      if (inScope(r)) {
        final id='${r['id']}';
        batch.capture(repo,id,()=>repo.delete(id));
        touched++;
      }
    }
  }

  wipe(scope.records, repos.records);
  wipe(scope.prosthetics, repos.prosthetics);
  wipe(scope.debts, repos.debts);
  // المواعيد: صفوفُ الاسم (كتلةً وعموداً) وصفوفُ المعرّف — ثم يُرشِّح inScope.
  final apptRows = <String, JMap>{};
  for (final r in [
    ...repos.appointments.getByBlobNames({nm}),
    ...repos.appointments.getByBlobNames({nm}, column: 'patient_name'),
    if (exact.isNotEmpty) ...repos.appointments.getByExactPatientId(exact),
  ]) {
    // An unrelated reservation with the same name survives patient deletion.
    if (r['freeBooking'] == 1) continue;
    apptRows['${r['id']}'] = r;
  }
  wipe(apptRows.values.toList(), repos.appointments);
  // م423 — 🔴 **الجذر المُقاس نهائياً** (عدّاد «صورة 0» بينما القسم يرى 3):
  // القسم والمعرض يقرآن بـ galleryRows التي تطابق patient_id بثلاث صيغ
  // متساهلة (معرّف الهاتف + معرّف بلا هاتف + الاسم)، بينما الحذف قرأ بمسارٍ
  // ضيّق لا يراها. **التوحيد على galleryRows نفسها** — ما يراه القسم هو ما
  // يحذفه الحذف حرفياً، وبلا شرط عيادة (بلا فلتر cid) فيشمل كل العيادات.
  // القرار (المالك 2026-09-17): حذف المريض يحذف كل صوره بالمعرّف/الاسم.
  //
  // م424 — 🔴 **شاهد m418 المقيس**: galleryRows بـ [idPhone] يبني معرّفات
  // الهاتف، لكن صورةً كُتبت بمعرّفٍ لا يطابقه (هاتفٌ قديم/مختلف وقت الالتقاط)
  // تفلت — كما في الاختبار (كُتبت بـ p:هاتف:سالم وحُذفت بلا هاتف). فنضيف
  // **طبقةَ أمانٍ بالاسم الصرف**: getByPatient(nm) يلتقط كل صفٍّ باسم المريض
  // مهما كان معرّفه المخزَّن. الاتحاد (dedup بالمفتاح) يضمن ألا تبقى صورة.
  final xrayRows=patientImagesForDeletion(repos,nm,idPhone,cl,exact);
  final rowXrayKeys = <String>{};
  // م420 — 🔴 نجمع أهداف الأشعة أولاً ثم نحذفها **بالدلالة الكاملة**:
  // ملفٌ محلي + طابورُ حذف R2 + حارسُ المحذوف + تحريرُ الحصة.
  final xrayTargets = <XrayDeleteTarget>[];
  for (final x in xrayRows) {
    // م424 — لا شرطَ عيادة ولا ترشيحَ معرّفٍ ضيّق: الاتحاد التقط أصلاً.
    final xid = '${x['id']}';
    xrayTargets.add((key: xid, patient: nm, phone: idPhone));
    final rk = '${x['file_key'] ?? x['id'] ?? ''}'.trim();
    if (rk.isNotEmpty && !rk.startsWith('data:')) rowXrayKeys.add(rk);
    touched++;
  }
  if (xrayTargets.isNotEmpty) {
    if (xrayStore != null && syncCtx != null) {
      // المسار الكامل (م352): صف + ملف + مصغّرة + طابور R2 + حارس + حصة.
      applyXrayDeletes(
        repos: repos,
        store: xrayStore,
        db: db,
        meter: meter,
        syncCtx: syncCtx,
        queue: queue,
        targets: xrayTargets,
        group:batch,
      );
    } else {
      // توافق قديم (بلا مخزن/سياق): الصف + حارس المحذوف + طابور R2 يدوياً.
      for (final t in xrayTargets) {
        if (xrayStore != null) {
          batch.captureImage(repos.xrays,t.key,xrayStore.fileBytes(t.key),xrayStore.thumbnailBytes(t.key));
          batch.afterCommit((){
            xrayStore.deleteFile(t.key);
            xrayStore.deleteThumbFile(t.key);
            xrayStore.evictThumbCache(t.key);
          });
        } else {
          repos.xrays.delete(t.key);
        }
        markXrayDeleted(db, t.key);
        enqueuePendingDelete(db, t.key);
      }
    }
  }
  // صف المريض (معرفه اسمه — مشترك): يُحذف فقط إن لم يبق له أثر في أي
  // عيادة أخرى بعد اكتساح العيادة الحالية.
  final remains =
      cl.isNotEmpty && patientHasAnyRows(repos, name: nm, exact: exact);
  final registryId = exact.isNotEmpty ? exact : nm;
  final pat = repos.patients.getById(registryId);
  if (pat != null && !remains) {
    batch.capture(repos.patients,registryId,()=>repos.patients.delete(registryId));
    touched++;
  }

  // v29 — مراحل خطة العلاج صفوف مستقلة: تُختم بشواهد قبور (حذف حتمي).
  // م97 — يشمل مفتاح الهوية (هاتف صف المريض) ومفتاح العيادة والإرث.
  TreatmentPlanStore(repos.settings).removeAllFor(
    nm,
    cl,
    onDeleted:batch.capturePlan,
    phone: '${pat?['phone'] ?? ''}'.replaceAll('null', ''),
  );

  // الكتل المسماة في config — م35: يُزال مدخل (اسم|عيادة)، والإرث
  // بالاسم فقط إن لم يبق للمريض أثر في عيادة أخرى.
  var cfg = Map<String, Object?>.from(config);
  var changed = false;
  for (final key in ['patientMedical', 'treatmentPlans']) {
    final before = cfg[key];
    if (before is! Map) continue;
    final after = clinicScopedRemove(
      before,
      nm,
      cl,
      removeLegacy: cl.isEmpty || !remains,
    );
    if (after.length != before.length) {
      cfg[key] = after;
      changed = true;
      // v28 — شاهد حذف صريح لكل مدخل أُزيل: يميّز الحذف المتعمّد عن
      // «مدخل أضافه الجهاز الآخر» فلا يعود بالدمج ولا يُمحى غيره.
      for (final k in before.keys) {
        if (!after.containsKey(k)) {
          batch.captureSetting(key,'$k',before[k]);
          cfg = markMapKeyDeleted(cfg, key, '$k');
        }
      }
    }
  }
  // مفاتيح أشعة المريض xrayKeys/xrayMeta (بنية الأصل: xrays{name:[keys]})
  // + معرض patientXrays — م35: عند حذف عيادة واحدة تُزال مفاتيح صورها
  // (الموسومة بها أو غير الموسومة) فقط، ويبقى معرض العيادة الأخرى.
  bool keyInScope(Object? k) {
    if (cl.isEmpty) return true;
    final metaV = cfg['xrayMeta'];
    final m = metaV is Map ? metaV['$k'] : null;
    final kc = m is Map ? '${m['clinic'] ?? ''}'.trim() : '';
    return kc.isEmpty || kc == cl;
  }

  // م142 — اتحاد مفاتيح الأشعة المُزالة عبر المعرضين (xrays + patientXrays):
  // تُختَم وتُصفّ لحذف R2 وتُحرَّر حصتها بعد اكتمال تجريد config.
  // م-عزل الهوية — يُعالَج سطلا المعرض: سطل الهوية «اسم|هاتف» (صورُ هذه
  // الهوية الجديدة) وسطل الاسم القديم (المشترك — القديمة). حين لا هوية،
  // يبقى سطل الاسم وحده (السلوك القائم).
  final buckets = <String>{
    nm,
    if (idPhone.isNotEmpty) xrayGalleryKey(nm, phone: idPhone),
  };
  final removedXrayKeys = <String>{...rowXrayKeys}; // م355/ب — اتحادُ المصدرَين
  for (final galleryKey in const ['xrays', 'patientXrays']) {
    if (cfg[galleryKey] is! Map) continue;
    final xr = Map<String, Object?>.from(cfg[galleryKey] as Map);
    var galleryChanged = false;
    for (final bucket in buckets) {
      if (!xr.containsKey(bucket)) continue;
      final keys = [...?(xr[bucket] as List?)];
      final removed = [
        for (final k in keys)
          if (keyInScope(k)) k,
      ];
      final kept = [
        for (final k in keys)
          if (!keyInScope(k)) k,
      ];
      if (kept.isEmpty) {
        xr.remove(bucket);
      } else {
        xr[bucket] = kept;
      }
      if (cfg['xrayMeta'] is Map && removed.isNotEmpty) {
        final meta = Map<String, Object?>.from(cfg['xrayMeta'] as Map);
        for (final k in removed) {
          meta.remove('$k');
        }
        cfg['xrayMeta'] = meta;
      }
      for (final k in removed) {
        if (k is String && k.isNotEmpty) removedXrayKeys.add(k);
      }
      galleryChanged = true;
    }
    if (galleryChanged) {
      cfg[galleryKey] = xr;
      changed = true;
    }
  }
  if (changed) repos.settings.set('app.config', cfg);
  // م142 — تعطّف R2 + الحصة + حارس المحذوف على كل مفتاح أشعة أُزيل. حرجٌ:
  // markXrayDeleted لكل مفتاح كي لا يبعثه جهازٌ نظير عبر دمج الإعدادات.
  for (final key in removedXrayKeys) {
    markXrayDeleted(db, key);
    enqueuePendingDelete(db, key);
    if (!rowXrayKeys.contains(key) || syncCtx==null) batch.afterCommit(()=>meter.removeKey(key));
  }
  if(recycle) batch.finish();
  return touched;
  });
  batch.committed();
  return result;
}
