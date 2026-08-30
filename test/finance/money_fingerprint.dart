/// البصمةُ الماليةُ الشاملة — أداةُ حراسةٍ لكلِّ ميلستونِ أداءٍ يمسّ رقماً.
///
/// ## لماذا
///
/// قاعدةُ المالك: **لا يتغيّر رقمٌ ماليٌّ بقرش.** وإثباتُ ذلك لا يكون
/// بالنظر إلى شاشةٍ ولا بمقارنةِ مجموعٍ واحد، بل **حقلاً بحقل** على كلِّ
/// رقمٍ يراه المالكُ فعلاً: دفترُ اليوم بمجاميعه وتوزيعِه بطريقةِ الدفع ·
/// الخزينةُ الشهرية · التقريرُ الشهريُّ بحقوله الخمسةَ عشر · دخلُ العيادات ·
/// التحاليل · وإجماليُّ السنة.
///
/// ## الاستعمال
///
/// ```dart
/// final before = moneyFingerprint(...);   // بالسلوك القديم
/// // ... فعِّل المفتاح ...
/// final after  = moneyFingerprint(...);   // بالسلوك الجديد
/// expect(diffMoney(before, after), isEmpty);
/// ```
///
/// ## ثلاثةُ قراراتٍ في التصميم
///
/// **١) كلُّ المبالغ بالقروش الصحيحة (`int`).** المقارنةُ بالعشريات تُنتج
/// فروقاً وهميةً من تمثيل الفاصلة (0.1+0.2 ≠ 0.3)، فتُخفي فرقاً حقيقياً
/// وسط الضجيج أو تختلق فرقاً لا وجودَ له.
///
/// **٢) الخريطةُ مسطَّحةٌ بمفاتيحَ نصّية** (`2026-08/report/recCash`) — فحين
/// يختلف رقمٌ يقول لك التقريرُ **أيُّ رقمٍ بالضبط** في أيِّ شهر، لا «البصمتان
/// مختلفتان».
///
/// **٣) 🔴 البصمةُ تُرفض إن لم تحمل مالاً حقيقياً.** تساوي صفرين بلا معنى:
/// بصمةٌ فارغةٌ تمرّ دائماً وتعطي أماناً كاذباً. فـ[assertCarriesRealMoney]
/// شرطٌ يُستدعى قبل الاعتماد على أيِّ مقارنة.
library;

import 'package:dental_clinic_flutter/features/archive/month_stats.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_logic.dart';
import 'package:dental_clinic_flutter/features/records/home_logic.dart';

typedef JMap = Map<String, Object?>;

/// إلى القروش الصحيحة — نفسُ التقريب في كلِّ موضع.
int _c(num v) => (v * 100).round();

/// البصمةُ الماليةُ الشاملة لقاعدةٍ كاملة.
///
/// [months] الشهورُ المفحوصة (`YYYY-MM`). و[clinics] أسماءُ العيادات كما
/// تعرضها الشاشة. و[doctorPct] النسبةُ الاحتياطيةُ للصفوف التي لا تحمل
/// لقطةَ نسبةٍ خاصةً بها.
Map<String, int> moneyFingerprint({
  required List<JMap> records,
  required List<JMap> prosthetics,
  required List<JMap> debts,
  required List<String> months,
  required List<String> clinics,
  required num doctorPct,
}) {
  final f = <String, int>{};

  for (final m in months) {
    // ── ١) التقريرُ الشهريُّ بحقوله الخمسةَ عشر ──────────────────────────
    final rep = getMonthlyReport(records, prosthetics, debts, m, doctorPct);
    f['$m/report/recCount'] = rep.recCount;
    f['$m/report/recCash'] = _c(rep.recCash);
    f['$m/report/recXfer'] = _c(rep.recXfer);
    f['$m/report/recTotal'] = _c(rep.recTotal);
    f['$m/report/recDoctor'] = _c(rep.recDoctor);
    f['$m/report/recClinic'] = _c(rep.recClinic);
    f['$m/report/prosCount'] = rep.prosCount;
    f['$m/report/prosRevenue'] = _c(rep.prosRevenue);
    f['$m/report/prosLabCost'] = _c(rep.prosLabCost);
    f['$m/report/prosProfit'] = _c(rep.prosProfit);
    f['$m/report/prosDoctor'] = _c(rep.prosDoctor);
    f['$m/report/prosClinic'] = _c(rep.prosClinic);
    f['$m/report/doctorTotal'] = _c(rep.doctorTotal);
    f['$m/report/clinicTotal'] = _c(rep.clinicTotal);
    f['$m/report/grandTotal'] = _c(rep.grandTotal);

    // ── ٢) الخزينةُ الشهرية ────────────────────────────────────────────
    final slice = TreasurySlice(m,
        records: records, prosthetics: prosthetics, debts: debts);
    final tt = treasuryTotals(slice);
    f['$m/treasury/cash'] = _c(tt.cash);
    f['$m/treasury/xfer'] = _c(tt.xfer);
    f['$m/treasury/prosDoc'] = _c(tt.prosDoc);
    f['$m/treasury/prosPaid'] = _c(tt.prosPaid);
    f['$m/treasury/grand'] = _c(tt.grand);
    f['$m/treasury/debtRem'] = _c(tt.debtRem);

    // ── ٣) التحاليل (قسمٌ مستقلٌّ بالبناء) ──────────────────────────────
    final an = analysesTotals(slice);
    f['$m/analyses/total'] = _c(an.total);
    f['$m/analyses/cash'] = _c(an.cash);
    f['$m/analyses/transfer'] = _c(an.transfer);

    // ── ٤) دخلُ العيادات — صفٌّ لكلِّ عيادةٍ بحقوله الأربعة ─────────────
    final rows = monthlyClinicRows(m,
        records: records,
        prosthetics: prosthetics,
        debts: debts,
        clinics: clinics,
        doctorPct: doctorPct);
    for (final r in rows) {
      f['$m/clinic/${r.name}/revenue'] = _c(r.revenue);
      f['$m/clinic/${r.name}/doctor'] = _c(r.doctor);
      f['$m/clinic/${r.name}/clinicShare'] = _c(r.clinicShare);
      f['$m/clinic/${r.name}/lab'] = _c(r.lab);
    }

    // ── ٥) الأرشيفُ الشهريّ — نفسُ الشهر من مسارِ قراءةٍ آخر ─────────────
    //
    // 🔴 هذا **ليس تكراراً**: شاشةُ الأرشيف تحسب الشهرَ بدالّةٍ مستقلّةٍ عن
    // التقرير الشهريّ. فمسارُ قراءةٍ ثانٍ قد ينحرف وحدَه — وهو بالضبط نوعُ
    // العطل الذي تحرسه هذه البصمة.
    final md = monthData(m,
        records: records, prosthetics: prosthetics, debts: debts);
    f['$m/archive/cash'] = _c(md.cash);
    f['$m/archive/xfer'] = _c(md.xfer);
    f['$m/archive/prosDoc'] = _c(md.prosDoc);
    f['$m/archive/prosTotal'] = _c(md.prosTotal);
    f['$m/archive/total'] = _c(md.total);
    f['$m/archive/inMem'] = md.inMem ? 1 : 0;
  }

  // ── ٦) إجماليُّ السنة ────────────────────────────────────────────────
  final years = {for (final m in months) m.substring(0, 4)}.toList()..sort();
  for (final y in years) {
    final yt = yearTotals(y,
        records: records, prosthetics: prosthetics, debts: debts);
    f['$y/year/cash'] = _c(yt.cash);
    f['$y/year/xfer'] = _c(yt.xfer);
    f['$y/year/prosDoc'] = _c(yt.prosDoc);
    f['$y/year/prosCash'] = _c(yt.prosCash);
    f['$y/year/prosXfer'] = _c(yt.prosXfer);

    for (final r in yearlyClinicRows(y,
        records: records,
        prosthetics: prosthetics,
        debts: debts,
        clinics: clinics,
        doctorPct: doctorPct)) {
      f['$y/yearClinic/${r.name}/revenue'] = _c(r.revenue);
      f['$y/yearClinic/${r.name}/doctor'] = _c(r.doctor);
      f['$y/yearClinic/${r.name}/clinicShare'] = _c(r.clinicShare);
      f['$y/yearClinic/${r.name}/lab'] = _c(r.lab);
    }
  }

  // ── ٧) دفترُ اليوم — المجاميعُ **والتوزيعُ بطريقة الدفع** ─────────────
  final ledger = ledgerTotals(todayLedgerRows(records, prosthetics, debts));
  f['today/ledger/count'] = ledger.count;
  f['today/ledger/value'] = _c(ledger.value);
  f['today/ledger/paid'] = _c(ledger.paid);
  f['today/ledger/remaining'] = _c(ledger.remaining);
  f['today/ledger/expense'] = _c(ledger.expense);
  f['today/ledger/net'] = _c(ledger.net);
  for (final e in ledger.paidBy.entries) {
    f['today/ledger/paidBy/${e.key}'] = _c(e.value);
  }
  for (final e in ledger.expenseBy.entries) {
    f['today/ledger/expenseBy/${e.key}'] = _c(e.value);
  }

  return f;
}

/// فرقٌ حقلاً بحقل. الخريطةُ الفارغةُ = تساوٍ تامّ.
///
/// ويُبلَّغ **المفتاحُ الغائبُ** أيضاً: حقلٌ اختفى من إحدى البصمتين تغييرٌ
/// ماليٌّ كالحقلِ الذي تغيّرت قيمتُه — وأخفى، لأن مقارنةَ القيمِ وحدَها
/// تتجاهله.
Map<String, String> diffMoney(Map<String, int> before, Map<String, int> after) {
  final out = <String, String>{};
  for (final k in {...before.keys, ...after.keys}.toList()..sort()) {
    final b = before[k];
    final a = after[k];
    if (b == a) continue;
    if (b == null) {
      out[k] = 'ظهر حقلٌ جديد: ${_money(a!)}';
    } else if (a == null) {
      out[k] = 'اختفى حقل: كان ${_money(b)}';
    } else {
      out[k] = 'كان ${_money(b)} ⇒ صار ${_money(a)} '
          '(فرق ${_money(a - b)})';
    }
  }
  return out;
}

String _money(int cents) => (cents / 100).toStringAsFixed(2);

/// 🔴 حارسُ المعنى: بصمةٌ بلا مالٍ حقيقيٍّ تمرّ دائماً وتعطي أماناً كاذباً.
///
/// يُرجع سببَ الرفض، أو `null` إن كانت البصمةُ صالحةً للاعتماد عليها.
String? realMoneyProblem(Map<String, int> f) {
  final grand = [
    for (final e in f.entries)
      if (e.key.endsWith('/report/grandTotal')) e.value,
  ];
  if (grand.isEmpty) return 'لا حقلَ إجماليٍّ شهريٍّ في البصمة إطلاقاً';
  final monthsWithMoney = grand.where((v) => v > 0).length;
  if (monthsWithMoney == 0) {
    return 'كلُّ الإجماليات الشهرية صفر — البصمةُ لا تحمل مالاً';
  }
  if (monthsWithMoney < 2) {
    return 'شهرٌ واحدٌ فقط فيه مال ($monthsWithMoney) — '
        'لا يكفي لحراسة تجميعٍ عبر الشهور';
  }
  // ودفترُ اليوم والخزينةُ والديونُ كلُّها مساراتٌ مستقلّة: صفرُها يعني أنّ
  // فرعاً كاملاً من البصمة لا يحرس شيئاً.
  final treasuryGrand = [
    for (final e in f.entries)
      if (e.key.endsWith('/treasury/grand')) e.value,
  ];
  if (!treasuryGrand.any((v) => v > 0)) {
    return 'كلُّ إجماليات الخزينة صفر — فرعُ الخزينة لا يحرس شيئاً';
  }
  final debtRem = [
    for (final e in f.entries)
      if (e.key.endsWith('/treasury/debtRem')) e.value,
  ];
  if (!debtRem.any((v) => v > 0)) {
    return 'لا ديونَ مفتوحةً في البصمة — والديونُ أكثرُ المسارات حساسيةً';
  }
  return null;
}

/// تقريرٌ مقروءٌ للفروق (للطباعة في سجلِّ الاختبار).
String formatMoneyDiff(Map<String, String> diff, {int max = 40}) {
  if (diff.isEmpty) return '✅ تساوٍ تامٌّ حقلاً بحقل — صفرُ فرق';
  final b = StringBuffer('❌ ${diff.length} حقلاً مالياً تغيّر:\n');
  var i = 0;
  for (final e in diff.entries) {
    if (i++ >= max) {
      b.writeln('  … و${diff.length - max} حقلاً آخر');
      break;
    }
    b.writeln('  • ${e.key}: ${e.value}');
  }
  return b.toString();
}
