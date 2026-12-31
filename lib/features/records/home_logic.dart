/// منطق الشاشة الرئيسية — نقل حرفي من AddRecord.vue وhelpers.js:
///   • **todayPatients**: أسماء فريدة من سجلات وتركيبات اليوم.
///   • **todayIncome** (تعريف المالك م23): إجمالي المقبوض فعلياً اليوم =
///     مجموع مجاميع كشف todayIncomeByClinic نفسه — مصدر واحد للرأس
///     والكشف (روافد حصة الطبيب القديمة باقية أدناه لمستهلكيها الآخرين).
///   • **todayDebt**: مجموع متبقي الديون المسجلة اليوم.
///   • تفصيلات العدادات حسب العيادة (بدون عيادة للفارغ) بصفوف الأصل.
///   • **localNameSearch**: فهرس أسماء موحّد من السجلات + التركيبات +
///     الديون بعزل عيادة صارم وبحث ضبابي وحد 8 — أساس اقتراحات
///     «الهاتف أولاً» واختيار المريض.
library;

import '../../core/finance/cash_payment.dart'
    show canonicalPaymentLabel, isCashPayment;
import '../../core/locked_services.dart' show isDocumentationOnly;
import '../../core/money.dart' show fromCents, sumMoney, toCents;
import '../../core/utils/ar_normalize.dart' show normAr;
import '../../core/utils/js_compat.dart';
import '../../data/db/local_db.dart' show LocalDb, parseRowDataInPlace;
import '../../data/repositories/patients_repository.dart' show resolvePid;
import '../../data/repositories/repositories.dart' show Repositories;
import '../finance/extra_revenue.dart';
import '../appointments/appointments_logic.dart' show fuzzyMatch;


typedef JMap = Map<String, Object?>;

const kNoClinic = 'بدون عيادة';

/// م105 — قيمة «يوم احتساب» خاصة تعني: في السجلات والمالية فقط —
/// لا يظهر السجل/الدفعة في **أي** جدول دخل يومي (لا تطابق أي تاريخ).
const kNoIncomeDay = 'none';

num _sum(Iterable<JMap> arr, String key) => sumMoney(arr, key);

/// pdDocAmt — حصة الطبيب من دفعة دين تركيبات: _docAmount إن وُجد وإلا
/// كامل المبلغ (سلوك الصف القديم حرفياً).
num pdDocAmt(JMap r) => r.containsKey('_docAmount')
    ? jsNumOr0(r['_docAmount'])
    : jsNumOr0(r['amount']);

/// prosDocEarnings.pDoc — حصة الطبيب من التركيبات + دفعات ديونها.
num prosDocEarnings(List<JMap> cp, List<JMap> pdPays) {
  final nonDebt = cp.where((p) => !jsTruthy(p['isDebt']));
  var totalC = toCents(_sum(nonDebt, 'doctorShare'));
  for (final r in pdPays) {
    totalC += toCents(pdDocAmt(r));
  }
  return fromCents(totalC);
}

/// مرضى اليوم — أسماء فريدة (سجلات + تركيبات).
int todayPatients(List<JMap> records, List<JMap> prosthetics) {
  final today = getCurrentDate();
  final names = <String>{
    for (final r in records)
      if (r['date'] == today && jsTruthy(r['name'])) '${r['name']}',
    for (final p in prosthetics)
      if (p['date'] == today && jsTruthy(p['name'])) '${p['name']}',
  };
  return names.length;
}

/// دخل اليوم — **تعريف المالك (م23، 2026-07-27): إجمالي المقبوض فعلياً
/// اليوم** = مجموع مجاميع كشف «دخل اليوم» نفسه (todayIncomeByClinic)
/// مصدراً واحداً، فيستحيل تناقض الرأس والكشف بعد اليوم.
///
/// انحراف مقصود عن الأصل: صيغة AddRecord.vue القديمة كانت تجمع نقديَّ
/// اليوم + «حصة الطبيب» من التركيبات ودفعات ديونها (pDoc/_docAmount) +
/// دفعات الديون — فأظهر الرأس 6,310 بينما كشفه 7,500 لليوم نفسه (لقطة
/// 2026-07-27): دفعتا تركيبات 500+1,200 دخلتا بحصة الطبيب 150+360 فقط.
/// قرار المالك الصريح: «الدخل هو الإجمالي المدفوع اليوم فقط». الصيغة
/// القديمة موثقة في m23 (توثيق سبب التناقض)، وروافد حصة الطبيب
/// (prosDocEarnings/pdDocAmt) باقية لمستهلكيها الآخرين. وسيط debts باقٍ
/// لثبات الواجهة (الكشف لا يحتاجه).
num todayIncome(
    List<JMap> records, List<JMap> prosthetics, List<JMap> debts) {
  var totalC = 0;
  for (final g in todayIncomeByClinic(records, prosthetics)) {
    totalC += toCents(g.total);
  }
  return fromCents(totalC);
}

/// دين اليوم — مجموع متبقي الديون المسجّلة اليوم.
num todayDebt(List<JMap> debts) {
  final today = getCurrentDate();
  var totalC = 0;
  for (final d in debts) {
    if (d['date'] == today && jsNumOr0(d['remaining']) > 0) {
      totalC += toCents(d['remaining']);
    }
  }
  return fromCents(totalC);
}

// ── تفصيلات العدادات حسب العيادة ────────────────────────────────────────────

class ClinicPatientsGroup {
  const ClinicPatientsGroup(this.clinic, this.patients);

  final String clinic;
  final List<({String name, List<String> services, int visits})> patients;
}

/// مرضى اليوم موزعين على العيادات — todayPatientsByClinic حرفياً
/// (سجلات + تركيبات، لا دفعات ديون؛ زيارات وخدمات فريدة لكل اسم).
List<ClinicPatientsGroup> todayPatientsByClinic(
    List<JMap> records, List<JMap> prosthetics) {
  final today = getCurrentDate();
  final recs = [
    for (final r in [...records, ...prosthetics])
      // نظام «التحاليل» — التحليل لا يُحسب زيارةً في عدّاد مرضى اليوم.
      if (r['date'] == today &&
          jsTruthy(r['name']) &&
          !jsTruthy(r['isAnalysis']) &&
          !jsTruthy(r['isDebtPayment']))
        r,
  ];
  final groups =
      <String, Map<String, ({Set<String> services, int visits})>>{};
  for (final r in recs) {
    final c = jsTruthy(r['clinic']) ? '${r['clinic']}' : kNoClinic;
    final pmap = groups[c] ??= {};
    final name = '${r['name']}';
    final prev = pmap[name];
    final services = prev?.services ?? <String>{};
    if (jsTruthy(r['service'])) services.add('${r['service']}');
    pmap[name] = (services: services, visits: (prev?.visits ?? 0) + 1);
  }
  return [
    for (final e in groups.entries)
      ClinicPatientsGroup(e.key, [
        for (final p in e.value.entries)
          (
            name: p.key,
            services: p.value.services.toList(),
            visits: p.value.visits,
          ),
      ]),
  ];
}

class ClinicIncomeGroup {
  const ClinicIncomeGroup(this.clinic, this.total, this.patients);

  final String clinic;
  final num total;
  final List<({String name, num amount, String payment, String service})>
      patients;
}

/// م98 — مجموعة «كشف الحساب» بمدى تاريخي: كصنف اليوم مع تاريخ كل صف
/// (يُعرض حين يتجاوز المدى يوماً واحداً).
class ClinicIncomeRangeGroup {
  const ClinicIncomeRangeGroup(this.clinic, this.total, this.patients);

  final String clinic;
  final num total;
  final List<
      ({
        String name,
        num amount,
        String payment,
        String service,
        String date,
      })> patients;
}

/// م98 — «كشف الحساب»: دخل مدى تاريخي `[from..to]` بنفس قواعد م23
/// حرفياً (المقبوض فعلاً: استبعاد أصل الدين غير المدفوع إلا الدفعات،
/// والموجب فقط؛ التركيبات بمبلغها)، مع فلترةٍ اختيارية بالعيادة وطريقة
/// الدفع، **والأحدث إنشاءً أولاً**.
///
///   • التواريخ نصوص `YYYY-MM-DD` — فالمقارنة المعجمية تكافئ الزمنية.
///   • `clinic`/`payment` فارغان أو null = الكل. فلتر العيادة يطابق
///     [kNoClinic] للصفوف بلا عيادة (كما يعرضها الكشف نفسه).
///   • الفرز على `createdAt` (يضبطه الحفظ لكل سجل) وعند غيابه `_mod` —
///     فأحدثُ ما أُضيف يتصدّر، وترتيبُ مجموعات العيادات يتبع أحدثَ صفٍّ
///     في كلٍّ منها.
List<ClinicIncomeRangeGroup> incomeByClinicRange(
  List<JMap> records,
  List<JMap> prosthetics, {
  required String from,
  required String to,
  String? clinic,
  String? payment,
}) {
  bool inRange(Object? d) {
    final s = '${d ?? ''}';
    return s.compareTo(from) >= 0 && s.compareTo(to) <= 0;
  }

  num sortKey(JMap r) => r.containsKey('createdAt')
      ? jsNumOr0(r['createdAt'])
      : jsNumOr0(r['_mod']);

  bool clinicMatch(JMap r) {
    if (clinic == null || clinic.isEmpty) return true;
    final c = jsTruthy(r['clinic']) ? '${r['clinic']}' : kNoClinic;
    return c == clinic;
  }

  bool payMatch(JMap r) =>
      payment == null ||
      payment.isEmpty ||
      '${r['payment'] ?? ''}' == payment;

  final recs = <JMap>[];
  final seenReceipts = <String>{};
  for (final r in records) {
    if (jsTruthy(r['isAnalysis'])) {
      final day = revenueDay(r);
      final id = '${r['id'] ?? ''}';
      if (id.isEmpty || id == 'null' || !inRange(day) || !seenReceipts.add(id)) {
        continue;
      }
      final receipt = <String, Object?>{
        ...r,
        'name': revenuePatient(r),
        'service': receiptDescription(r),
        'payment': isCashPayment(r['payment']) ? 'كاش' : 'تحويل',
        'clinic': revenueClinic(r).isEmpty ? 'المركز' : revenueClinic(r),
        'date': day,
      };
      if (clinicMatch(receipt) && payMatch(receipt)) recs.add(receipt);
      continue;
    }
    // م253 — توثيقٌ لا مال (قرارُ المالك). صريحٌ لا اتكالاً على حارس
    // «القيمة ≤ صفر» أدناه: لو أُدخلت قيمةٌ بخطأٍ يوماً بقي الاستثناءُ.
    if (isDocumentationOnly(r['service'])) continue;
    if (!inRange(r['date'])) continue;
    if (r['payment'] == 'دين' && !jsTruthy(r['isDebtPayment'])) continue;
    if (jsNumOr0(r['amount']) <= 0) continue;
    if (!clinicMatch(r) || !payMatch(r)) continue;
    recs.add(r);
  }
  for (final p in prosthetics) {
    if (!inRange(p['date'])) continue;
    if (jsNumOr0(p['amount']) <= 0) continue;
    if (!clinicMatch(p) || !payMatch(p)) continue;
    recs.add(p);
  }

  // م114 — الأحدث أولاً **بالتاريخ** ثم بالأحدث إنشاءً ضمن اليوم؛
  // وأولُ ظهورٍ لعيادةٍ يحدد موضع مجموعتها.
  recs.sort((a, b) {
    final c = '${b['date'] ?? ''}'.compareTo('${a['date'] ?? ''}');
    return c != 0 ? c : sortKey(b).compareTo(sortKey(a));
  });

  final groups = <String,
      List<
          ({
        String name,
        num amount,
        String payment,
        String service,
        String date,
      })>>{};
  final totalsC = <String, int>{};
  for (final r in recs) {
    final c = jsTruthy(r['clinic']) ? '${r['clinic']}' : kNoClinic;
    final amt = jsNumOr0(r['amount']);
    totalsC[c] = (totalsC[c] ?? 0) + toCents(amt);
    (groups[c] ??= []).add((
      name: jsTruthy(r['name']) ? '${r['name']}' : '—',
      amount: amt,
      payment: '${r['payment'] ?? ''}',
      service: '${r['service'] ?? ''}',
      date: '${r['date'] ?? ''}',
    ));
  }
  return [
    for (final e in groups.entries)
      ClinicIncomeRangeGroup(e.key, fromCents(totalsC[e.key] ?? 0), e.value),
  ];
}

/// م360 — «الكشفُ المالي» (م99) انتقل إلى `finance/statement_logic.dart`
/// بقواعد الخزينة نفسها (تركيبات بـ`total` ودفعاتُها والتحاليل).

/// م98 — صار غلافاً لليوم الحالي فوق [incomeByClinicRange]: مصدرٌ واحد
/// للقواعد (تعريف م23 محفوظ حرفياً)، والأحدثُ إضافةً أولاً هنا أيضاً.
List<ClinicIncomeGroup> todayIncomeByClinic(
    List<JMap> records, List<JMap> prosthetics) {
  final today = getCurrentDate();
  return [
    for (final g in incomeByClinicRange(records, prosthetics,
        from: today, to: today))
      ClinicIncomeGroup(g.clinic, g.total, [
        for (final p in g.patients)
          (
            name: p.name,
            amount: p.amount,
            payment: p.payment,
            service: p.service,
          ),
      ]),
  ];
}

class ClinicDebtGroup {
  const ClinicDebtGroup(this.clinic, this.total, this.patients);

  final String clinic;
  final num total;
  final List<
      ({
        String name,
        num remaining,
        num total,
        num paid,
        String service,
      })> patients;
}

/// ديون اليوم حسب العيادة — todayDebtByClinic حرفياً.
List<ClinicDebtGroup> todayDebtByClinic(List<JMap> debts) {
  final today = getCurrentDate();
  final groups = <String,
      List<
          ({
        String name,
        num remaining,
        num total,
        num paid,
        String service,
      })>>{};
  final totalsC = <String, int>{};
  for (final d in debts) {
    if (d['date'] != today) continue;
    final rem = jsNumOr0(d['remaining']);
    if (rem <= 0) continue;
    final c = jsTruthy(d['clinic']) ? '${d['clinic']}' : kNoClinic;
    totalsC[c] = (totalsC[c] ?? 0) + toCents(rem);
    (groups[c] ??= []).add((
      name: jsTruthy(d['name']) ? '${d['name']}' : '—',
      remaining: rem,
      total: jsNumOr0(jsOr(d['totalAmount'], d['total'])),
      paid: jsNumOr0(d['paidAmount']),
      service: '${d['service'] ?? ''}',
    ));
  }
  return [
    for (final e in groups.entries)
      ClinicDebtGroup(e.key, fromCents(totalsC[e.key] ?? 0), e.value),
  ];
}

// ── اقتراحات المرضى (localNameSearch حرفياً) ────────────────────────────────

class PatientSuggestion {
  const PatientSuggestion(
      {required this.name,
      this.phone = '',
      this.phone2 = '',
      this.clinic = ''});

  final String name;
  final String phone;
  final String phone2;
  final String clinic;
}

/// فهرس موحّد: سجلات + تركيبات ثم ديون — العزل الصارم للعيادة المختارة
/// (اسم بعيادة مختلفة أو مفقودة لا يُقترح عند اختيار عيادة)، ضبابي، حد 8.
List<PatientSuggestion> localNameSearch(
  String q, {
  required String selectedClinic,
  required List<JMap> records,
  required List<JMap> prosthetics,
  required List<JMap> debts,
}) {
  final map = <String, ({String phone, String phone2, String clinic})>{};
  for (final r in [...records, ...prosthetics]) {
    if (!jsTruthy(r['name'])) continue;
    if (selectedClinic.isNotEmpty && r['clinic'] != selectedClinic) {
      continue;
    }
    final name = '${r['name']}';
    final prev = map[name];
    if (prev == null) {
      map[name] = (
        phone: '${r['phone'] ?? ''}',
        phone2: '${r['phone2'] ?? ''}',
        clinic: '${r['clinic'] ?? ''}',
      );
    } else {
      map[name] = (
        phone: prev.phone.isEmpty ? '${r['phone'] ?? ''}' : prev.phone,
        phone2: prev.phone2,
        clinic:
            prev.clinic.isEmpty ? '${r['clinic'] ?? ''}' : prev.clinic,
      );
    }
  }
  for (final d in debts) {
    if (!jsTruthy(d['name'])) continue;
    if (selectedClinic.isNotEmpty && d['clinic'] != selectedClinic) {
      continue;
    }
    final name = '${d['name']}';
    final prev = map[name];
    if (prev == null) {
      map[name] = (
        phone: '${d['phone'] ?? ''}',
        phone2: '${d['phone2'] ?? ''}',
        clinic: '${d['clinic'] ?? ''}',
      );
    } else if (prev.phone.isEmpty && jsTruthy(d['phone'])) {
      map[name] =
          (phone: '${d['phone']}', phone2: prev.phone2, clinic: prev.clinic);
    }
  }
  return [
    for (final e in map.entries)
      if (fuzzyMatch(q, e.key))
        PatientSuggestion(
          name: e.key,
          phone: e.value.phone,
          phone2: e.value.phone2,
          clinic: e.value.clinic,
        ),
  ].take(8).toList();
}

/// بحث «الهاتف أولاً» — onPhoneInput المحلي: نفس الرقم المطبّع داخل
/// العيادة المختارة فقط (حد 8).
List<PatientSuggestion> phoneFirstSearch(
  String phone, {
  required String selectedClinic,
  required List<JMap> records,
  required List<JMap> prosthetics,
  required List<JMap> debts,
}) {
  final ph = normPhoneDigits(phone);
  if (ph.length < 3) return const [];
  bool inClinic(Object? c) =>
      selectedClinic.isEmpty || c == selectedClinic;
  final seen = <String>{};
  final out = <PatientSuggestion>[];
  for (final r in [...records, ...prosthetics, ...debts]) {
    if (!jsTruthy(r['name']) || !inClinic(r['clinic'])) continue;
    if (normPhoneDigits('${r['phone'] ?? ''}') != ph) continue;
    final name = '${r['name']}';
    if (!seen.add(name)) continue;
    out.add(PatientSuggestion(
      name: name,
      phone: '${r['phone'] ?? ''}',
      phone2: '${r['phone2'] ?? ''}',
      clinic: '${r['clinic'] ?? ''}',
    ));
    if (out.length >= 8) break;
  }
  return out;
}

/// تطبيع هاتف — normPhone حرفياً (أرقام عربية ← لاتينية، إسقاط 00 و218
/// وأصفار البداية).
String normPhoneDigits(String? p) {
  if (p == null || p.isEmpty) return '';
  final b = StringBuffer();
  for (final ch in p.runes) {
    if (ch >= 0x0660 && ch <= 0x0669) {
      b.write(ch - 0x0660);
    } else if (ch >= 0x06F0 && ch <= 0x06F9) {
      b.write(ch - 0x06F0);
    } else {
      b.writeCharCode(ch);
    }
  }
  var d = b.toString().replaceAll(RegExp(r'\D'), '');
  if (d.isEmpty) return '';
  if (d.startsWith('00')) d = d.substring(2);
  if (d.startsWith('218')) d = d.substring(3);
  d = d.replaceFirst(RegExp(r'^0+'), '');
  return d;
}

// ══════════════════════════════════════════════════════════════════════════
//  م470 — اقتراحاتُ «زيارة جديدة» بالفهرس، **بالناتج نفسِه حرفياً**
// ══════════════════════════════════════════════════════════════════════════
//
//  كان المصدرُ `moneyTablesProvider`: الجداولُ الثلاثةُ كاملةً (≈ 1.1 مليون
//  صفٍّ بعد عشر سنين) لأجل ثمانيةِ اقتراحات. والقاعدةُ هنا: **SQL يجلب
//  مجموعةً أعمَّ مضمونة، ثم [localNameSearch]/[phoneFirstSearch] نفسُهما
//  تحكمان عليها بلا تعديل** — فالترتيبُ والقصُّ بثمانيةٍ من الأصل حرفياً.
//
//  🔴 ولماذا لا فهرسُ الثلاثيات (`patients_tri`): يغطّي جدولَ المرضى وحدَه،
//  والاقتراحُ يُبنى من أسماء السجلات/التركيبات/الديون. وصفُّ المريض **غيرُ
//  مضمونٍ** لكلِّ اسم: ردمُ الهوية في الهجرات يُنشئه لمن له هاتفٌ فقط
//  (`p:%`)، وصفوفُ Vue/المزامنة القديمة تسبقه. فالاعتمادُ عليه يُخفي مرضى.
//
//  ⇒ **دليلُ أسماءٍ من فهرس `idx_*_jname` نفسِه** (مسحُ فهرسٍ مُغطٍّ: لا
//  كتلةَ تُقرأ ولا خريطةَ Dart لكلِّ صف)، مذكَّرٌ بنبضات البيانات التي كان
//  المصدرُ الكاملُ يُبطَل بها. ولكلِّ قيمةِ اسمٍ أصغرُ rowid في كلِّ جدول.

/// اسمُ عمودِ rowid المستعار في الجلب المقصور — يُنزع قبل تسليم الصف.
const _kRid = '__m470_rid';

/// قيمةُ اسمٍ مميّزةٌ في الدليل (كما يعيدها `json_extract`).
class _NameEntry {
  _NameEntry(this.value)
      : str = '$value',
        // غيرُ النصّ (رقمٌ، `true` تصير 1…) أو نصُّ كائنٍ/مصفوفة: نصُّه في
        // Dart قد يخالف نصَّ SQL ⇒ «مرشَّحٌ دائماً» ويحكم الصفُّ المدموج.
        wild = value is! String ||
            value.startsWith('{') ||
            value.startsWith('[');

  final Object value;
  final String str;
  final bool wild;
  late final String norm = normAr(str);

  /// أصغرُ rowid للقيمة في [records, prosthetics, debts] — **حدٌّ أدنى**:
  /// يشمل المحذوفَ وحسابَ غيرِ المالك (الفهرسُ لا يعرفهما)، فالموضعُ
  /// الفعليُّ (أولُ صفٍّ مؤهَّل) لا يسبقه أبداً.
  final mins = List<int?>.filled(3, null);

  /// (الجدول، rowid) — ترتيبُ الأصل: السجلاتُ ثم التركيباتُ ثم الديون.
  (int, int) get lowerBound {
    if (wild) return (-1, 0);
    for (var t = 0; t < 3; t++) {
      final m = mins[t];
      if (m != null) return (t, m);
    }
    return (3, 0);
  }
}

int _cmpPos((int, int) a, (int, int) b) =>
    a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2);

class _NameDir {
  _NameDir(this.entries, this.byStr, this.clinicCol);
  final List<_NameEntry> entries;
  final Map<String, List<_NameEntry>> byStr;

  /// هل لكلِّ جدولٍ عمودُ `clinic`؟ (يحدد صيغةَ مرشِّح العيادة الأعمّ).
  final List<bool> clinicCol;
}

/// دليلُ الهواتف: قيمُ `$.phone` بصيغتها المطبَّعة ← rowid صفوفها لكلِّ جدول.
class _PhoneDir {
  _PhoneDir(this.byNorm, this.wild);

  /// normPhoneDigits(القيمة) ← [ids للسجلات، للتركيبات، للديون].
  final Map<String, List<List<String>>> byNorm;

  /// قيمٌ لا يُضمن تطابقُ نصِّها بين SQL وDart (عشريٌّ/كائن) ⇒ تُجلب دائماً.
  final List<List<String>> wild;
}

/// م470 — **اقتراحاتُ الاسم والهاتف لشاشة الإدخال** بلا الجداول الكاملة.
///
/// تُنشأ لكلِّ شاشة (حالتها) فتُحرَّر معها، وتُذكِّر دليلَيها بمفتاح
/// [revKey] (نبضاتُ البيانات + الحساب) — نفسُ حدِّ تقادمِ المصدر القديم.
/// وأيُّ فشلٍ في SQL (فهرسٌ مفقود، عمودٌ غيرُ متوقَّع) ⇒ المسارُ القديمُ
/// حرفياً على `getAll()` — لا فراغٌ كاذب.
class EntrySuggestIndex {
  EntrySuggestIndex(this.repos);

  final Repositories repos;
  LocalDb get _db => repos.db;

  static const tables = ['records', 'prosthetics', 'debts'];

  Object? _nameKey;
  _NameDir? _names;
  Object? _phoneKey;
  _PhoneDir? _phones;

  /// عددُ مرّات السقوط إلى المسار القديم — للاختبار والقياس.
  int fallbacks = 0;

  /// عددُ قيمِ الأسماء التي جُلبت صفوفُها في آخر بحث — للاختبار والقياس.
  int lastExamined = 0;

  /// نظيرُ [localNameSearch] حرفياً (الناتجُ نفسُه صفاً بصف وترتيباً).
  List<PatientSuggestion> names(
    String q, {
    required String selectedClinic,
    required Object? revKey,
  }) {
    try {
      return _namesIndexed(q, selectedClinic, revKey);
    } catch (_) {
      fallbacks++;
      return localNameSearch(
        q,
        selectedClinic: selectedClinic,
        records: repos.records.getAll().cast<JMap>(),
        prosthetics: repos.prosthetics.getAll().cast<JMap>(),
        debts: repos.debts.getAll().cast<JMap>(),
      );
    }
  }

  /// نظيرُ [phoneFirstSearch] حرفياً.
  List<PatientSuggestion> phones(
    String phone, {
    required String selectedClinic,
    required Object? revKey,
  }) {
    // نفسُ حارس الأصل قبل أيِّ قراءة: أقلُّ من ثلاثة أرقامٍ ⇒ لا شيء.
    if (normPhoneDigits(phone).length < 3) return const [];
    try {
      return _phonesIndexed(phone, selectedClinic, revKey);
    } catch (_) {
      fallbacks++;
      return phoneFirstSearch(
        phone,
        selectedClinic: selectedClinic,
        records: repos.records.getAll().cast<JMap>(),
        prosthetics: repos.prosthetics.getAll().cast<JMap>(),
        debts: repos.debts.getAll().cast<JMap>(),
      );
    }
  }

  // ── الأدلّة ─────────────────────────────────────────────────────────────

  Set<String> _columns(String table) {
    final cols = {
      for (final r in _db.query('PRAGMA table_info($table)')) '${r['name']}',
    };
    // م470 — لا أعمدةَ = جدولٌ لا نعرفه (أو قاعدةٌ لا تنفّذ SQL) ⇒ الصمتُ
    // هنا فراغٌ كاذب، فالمسارُ القديم.
    if (!cols.contains('data')) throw StateError('no $table.data');
    return cols;
  }

  _NameDir _nameDir(Object? revKey) {
    final key = (revKey, _db.getOwnerUid());
    final cached = _names;
    if (cached != null && _nameKey == key) return cached;
    final clinicCol = <bool>[];
    final byValue = <Object, _NameEntry>{};
    for (var t = 0; t < 3; t++) {
      final cols = _columns(tables[t]);
      // الاسمُ في الكتلة وحدَها شرطُ البرهان (prepareForStorage) — عمودٌ
      // باسم `name` يعني أنّ الصفَّ المدموج قد يأخذه ⇒ المسارُ القديم.
      if (cols.contains('name')) throw StateError('name column');
      clinicCol.add(cols.contains('clinic'));
      // بلا شرطٍ على `_deleted`/الحساب عمداً: كي يبقى المسحُ في الفهرس
      // المُغطّي وحدَه — والزائدُ حدٌّ أدنى أصغرُ لا اسمٌ مفقود.
      // م470 — 🔴 الاستعلامُ الفرعيُّ بـ`ORDER BY` مقصود: الصيغةُ المسطَّحة
      // (`SELECT json_extract(..), MIN(rowid) .. GROUP BY 1`) ليست مُغطّاة —
      // «العمودُ العاري» مع `MIN` يقرأ الكتلةَ مرّةً لكلِّ اسمٍ مميّز (مقيس:
      // 295←34 مث لعشرين ألف اسم). والـ`ORDER BY` يمنع التسطيحَ فيُمسح
      // الفهرسُ وحدَه (`COVERING INDEX` — يحرسه اختبارُ م470).
      for (final r in _db.query(
        'SELECT v, MIN(rid) AS m FROM ('
        "SELECT json_extract(data, '\$.name') AS v, rowid AS rid "
        'FROM ${tables[t]} ORDER BY 1) GROUP BY v',
      )) {
        final v = r['v'];
        final m = r['m'];
        if (v == null || m is! int) continue;
        byValue.putIfAbsent(v, () => _NameEntry(v)).mins[t] = m;
      }
    }
    final entries = byValue.values.toList();
    final byStr = <String, List<_NameEntry>>{};
    for (final e in entries) {
      (byStr[e.str] ??= []).add(e);
    }
    _nameKey = key;
    return _names = _NameDir(entries, byStr, clinicCol);
  }

  _PhoneDir _phoneDir(Object? revKey) {
    final key = (revKey, _db.getOwnerUid());
    final cached = _phones;
    if (cached != null && _phoneKey == key) return cached;
    final byNorm = <String, List<List<String>>>{};
    final wild = [<String>[], <String>[], <String>[]];
    for (var t = 0; t < 3; t++) {
      if (_columns(tables[t]).contains('phone')) {
        throw StateError('phone column');
      }
      // م470 — مسحُ **فهرسٍ مُغطٍّ** (`idx_<t>_jphone` الجزئيّ، مرتّبٌ بالقيمة
      // فلا شجرةَ تجميعٍ مؤقّتة): مقيسٌ على 300 ألف صفّ 269 مث مقابل 1,109
      // لمسحِ الكتل. ولذلك **بلا** `_deleted`/شرطِ الحساب هنا (عمودان خارج
      // الفهرس يُسقطان التغطية): الدليلُ مجموعةٌ أعمّ، والجلبُ في
      // [_rowsWhereIn] يطبّقهما على كلِّ صفّ ⇒ العضويةُ هي عضويةُ getAll.
      //
      // والتصنيفُ بنوع القيمة في دارت بدل `json_type` (يحتاج الكتلة):
      // النصُّ الصِّرف والعددُ الصحيح نصُّهما في SQL = نصُّهما في دارت.
      // و`true/false` تعودان 1/0 ⇒ أقلُّ من ثلاثة أرقام فتُتخطّيان — كما لا
      // تطابق `'true'` شيئاً في الأصل. وكلُّ ما سواهما (عشريٌّ، كائنٌ أو
      // مصفوفةٌ تعود نصَّ JSON، أو نصٌّ يبدأ بهما) ⇒ «مرشَّحٌ دائماً».
      for (final r in _db.query(
        'SELECT v, group_concat(rid) AS ids FROM ('
        "SELECT json_extract(data, '\$.phone') AS v, rowid AS rid "
        'FROM ${tables[t]} INDEXED BY idx_${tables[t]}_jphone '
        "WHERE json_extract(data, '\$.phone') IS NOT NULL ORDER BY 1"
        ') GROUP BY v',
      )) {
        final v = r['v'];
        final ids = '${r['ids'] ?? ''}';
        if (ids.isEmpty) continue;
        final exact = v is int ||
            (v is String && !v.startsWith('{') && !v.startsWith('['));
        if (exact) {
          final k = normPhoneDigits('$v');
          // أقلُّ من ثلاثةٍ لا يساوي أبداً هاتفاً مطبَّعاً مقبولاً.
          if (k.length < 3) continue;
          (byNorm[k] ??= [<String>[], <String>[], <String>[]])[t].add(ids);
        } else {
          wild[t].add(ids);
        }
      }
    }
    _phoneKey = key;
    return _phones = _PhoneDir(byNorm, wild);
  }

  // ── الجلب المقصور ───────────────────────────────────────────────────────

  /// صفوفٌ **بعضويةِ getAll نفسِها** (`_deleted = 0` + شرطُ الحساب) يطابق
  /// فيها [expr] إحدى [values]، مع rowid كلٍّ منها، مرتّبةً بـrowid عبر
  /// الدفعات كلِّها — وهو ترتيبُ getAll الفعليّ (مسحُ الجدول).
  List<(int, JMap)> _rowsWhereIn(
    int t,
    String expr,
    List<Object?> values, {
    String andSql = '',
    List<Object?> andParams = const [],
  }) {
    final oc = _db.ownerClause();
    final out = <(int, JMap)>[];
    const chunk = 400;
    for (var i = 0; i < values.length; i += chunk) {
      final slice = values.sublist(
          i, i + chunk > values.length ? values.length : i + chunk);
      final marks = List.filled(slice.length, '?').join(',');
      for (final r in _db.query(
        'SELECT rowid AS $_kRid, * FROM ${tables[t]} WHERE _deleted = 0 '
        'AND $expr IN ($marks)$andSql${oc.sql}',
        [...slice, ...andParams, ...oc.params],
      )) {
        final rid = r.remove(_kRid);
        if (rid is! int) continue;
        out.add((rid, parseRowDataInPlace(r)));
      }
    }
    out.sort((a, b) => a.$1.compareTo(b.$1));
    return out;
  }

  /// مرشِّحُ عيادةٍ **أعمّ** من شرط الأصل `r['clinic'] != selectedClinic`
  /// على الصفّ المدموج (الكتلةُ تفوز): صفٌّ في كتلته مفتاحُ `clinic` يُقبل
  /// بقيمتها، وصفٌّ بلا مفتاحٍ يُحكم بعموده إن وُجد العمود (وإلا فقيمتُه
  /// null لا تساوي عيادةً أبداً — لكنه يُقبل هنا احتياطاً ويحكم Dart).
  (String, List<Object?>) _clinicFilter(int t, String clinic, _NameDir dir) {
    if (clinic.isEmpty) return ('', const []);
    return dir.clinicCol[t]
        ? (
            " AND (clinic = ? OR json_type(data, '\$.clinic') IS NOT NULL)",
            [clinic],
          )
        : (
            " AND (json_extract(data, '\$.clinic') = ? "
                "OR json_type(data, '\$.clinic') IS NULL)",
            [clinic],
          );
  }

  List<(int, JMap)> _rowsByNames(
      int t, List<Object?> values, String clinic, _NameDir dir) {
    final (sql, params) = _clinicFilter(t, clinic, dir);
    return _rowsWhereIn(t, "json_extract(data, '\$.name')", values,
        andSql: sql, andParams: params);
  }

  // ── البحث بالاسم ────────────────────────────────────────────────────────

  List<PatientSuggestion> _namesIndexed(
      String q, String selectedClinic, Object? revKey) {
    final dir = _nameDir(revKey);
    // ١) المرشَّحون: كلُّ قيمةٍ يمكن أن يقبلها [fuzzyMatch]. والمرشِّحُ
    //    المسبق **شرطٌ لازمٌ** له: الاحتواءُ، أو (للاستعلام > حرفين) فرقُ
    //    طولٍ ≤ الحدِّ الأقصى لأن مسافة التحرير ≥ فرقَ الطولين. ثم الحكمُ
    //    لـ[fuzzyMatch] نفسِها على من لم يَثبت احتواؤه.
    final qn = normAr(q);
    final third = qn.length ~/ 3;
    final maxDist = third > 2 ? third : 2;
    final cands = <_NameEntry>[
      for (final e in dir.entries)
        if (e.wild ||
            e.norm.contains(qn) ||
            (qn.length > 2 &&
                (e.norm.length - qn.length).abs() <= maxDist &&
                fuzzyMatch(q, e.str)))
          e,
    ]..sort((a, b) => _cmpPos(a.lowerBound, b.lowerBound));

    // ٢) العتبة: موضعُ الاسم الفعليّ = أولُ صفٍّ مؤهَّلٍ له (حيٌّ، للحساب،
    //    اسمٌ غيرُ فارغ، العيادة، ويقبله fuzzyMatch) بترتيب الأصل. نعالج
    //    بالحدِّ الأدنى تصاعدياً، ونقف حين يتجاوز حدُّ التالي موضعَ الثامن.
    final best = <String, (int, int)>{};
    var i = 0;
    var batch = 16;
    lastExamined = 0;
    while (i < cands.length) {
      if (best.length >= 8) {
        final pos = best.values.toList()..sort(_cmpPos);
        if (_cmpPos(cands[i].lowerBound, pos[7]) > 0) break;
      }
      final end = i + batch > cands.length ? cands.length : i + batch;
      final slice = cands.sublist(i, end);
      i = end;
      lastExamined += slice.length;
      if (batch < 256) batch *= 2;
      for (var t = 0; t < 3; t++) {
        final vals = [
          for (final e in slice)
            if (e.mins[t] != null) e.value,
        ];
        if (vals.isEmpty) continue;
        for (final (rid, r) in _rowsByNames(t, vals, selectedClinic, dir)) {
          if (!jsTruthy(r['name'])) continue;
          if (selectedClinic.isNotEmpty && r['clinic'] != selectedClinic) {
            continue;
          }
          final s = '${r['name']}';
          if (!fuzzyMatch(q, s)) continue;
          final pos = (t, rid);
          final cur = best[s];
          if (cur == null || _cmpPos(pos, cur) < 0) best[s] = pos;
        }
      }
    }

    // ٣) الثمانيةُ الأوائل ⇒ صفوفُهم **كلُّها** (ومعها كلُّ «مرشَّحٍ دائم»)
    //    إلى [localNameSearch] نفسِها: هواتفُهم وعياداتُهم من صفوفهم كاملةً
    //    وبترتيبها، وترتيبُهم النسبيُّ محفوظٌ لأن الجلبَ بترتيب rowid.
    final top = best.entries.toList()
      ..sort((a, b) => _cmpPos(a.value, b.value));
    final chosen = <_NameEntry>{
      for (final e in top.take(8)) ...?dir.byStr[e.key],
      for (final e in dir.entries)
        if (e.wild) e,
    };
    final lists = [<JMap>[], <JMap>[], <JMap>[]];
    for (var t = 0; t < 3; t++) {
      final vals = [
        for (final e in chosen)
          if (e.mins[t] != null) e.value,
      ];
      if (vals.isEmpty) continue;
      for (final (_, r) in _rowsByNames(t, vals, selectedClinic, dir)) {
        lists[t].add(r);
      }
    }
    return localNameSearch(
      q,
      selectedClinic: selectedClinic,
      records: lists[0],
      prosthetics: lists[1],
      debts: lists[2],
    );
  }

  // ── البحث بالهاتف ───────────────────────────────────────────────────────

  List<PatientSuggestion> _phonesIndexed(
      String phone, String selectedClinic, Object? revKey) {
    final dir = _phoneDir(revKey);
    final hit = dir.byNorm[normPhoneDigits(phone)];
    final lists = [<JMap>[], <JMap>[], <JMap>[]];
    for (var t = 0; t < 3; t++) {
      final ids = <int>{
        for (final csv in [...?hit?[t], ...dir.wild[t]])
          for (final s in csv.split(','))
            if (int.tryParse(s) case final int id) id,
      }.toList();
      if (ids.isEmpty) continue;
      // الصفُّ يُعاد جلبُه حيّاً بمعرّف صفّه، والحكمُ لـ[phoneFirstSearch].
      for (final (_, r) in _rowsWhereIn(t, 'rowid', ids)) {
        lists[t].add(r);
      }
    }
    return phoneFirstSearch(
      phone,
      selectedClinic: selectedClinic,
      records: lists[0],
      prosthetics: lists[1],
      debts: lists[2],
    );
  }
}

/// medicalHasData — هل لسجل المريض الطبي بيانات فعلية؟
bool medicalHasData(Object? m) {
  if (m is! Map) return false;
  return jsTruthy(m['gender']) ||
      jsTruthy(m['age']) ||
      (m['conditions'] is List && (m['conditions'] as List).isNotEmpty) ||
      jsTruthy(m['diagnosis']) ||
      jsTruthy(m['notes']);
}

// ── دخل اليوم كجدول (LedgerRow) — أساس شاشة الإيراد اليومي ──────────────────
//
//  صفٌّ لكل حدث دخلٍ اليوم: علاجات (سجلات + تركيبات) + دفعات ديونٍ تمّت اليوم.
//  القيمة/المدفوع/المتبقي: نقداً ⇒ القيمة=المدفوع والمتبقي=0؛ ديناً ⇒ يُوصَل
//  بالدين المرتبط (القيمة=الإجمالي، المدفوع=المسدَّد، المتبقي=المتبقي)؛ دفعةُ
//  دينٍ ⇒ القيمة=المدفوع=مبلغ الدفعة والمتبقي=متبقي دينها بعدها.

const revenueFilters=['الصور والأشعة','الصيدلية','التحاليل الثلاثية'];
class LedgerRow {
  const LedgerRow({
    required this.name,
    required this.clinic,
    required this.service,
    required this.payment,
    required this.timeMs,
    required this.value,
    required this.paid,
    required this.remaining,
    this.isExpense = false,
    this.method = '',
    this.id = '',
    this.kind = '',this.revenueGroup='',
    this.phone = '',
    this.patientId = '',
    this.by = '',
    this.payParts = const {},
  });

  final String name;
  final String clinic;
  final String service;
  final String payment; // كاش/تحويل/دين/دفعة دين/تركيبات/مصروف
  final num timeMs; // زمن التسجيل (ms) للترتيب والعرض
  final num value; // القيمة (الإجمالي) — للمصروف: مبلغ الخصم
  final num paid; // المدفوع
  final num remaining; // الدين المتبقي
  final bool isExpense; // صفّ مصروف (خصمٌ من الدخل، لا يُحتسب دخلاً)

  /// م99 — هوية الصف لقائمة الخيارات (ضغط مطول/نقر يميني):
  /// [id] معرف الكيان، [kind] نوعه: r سجل، p تركيبة، dp دفعة دين،
  /// e مصروف، و[phone] هاتف السجل إن وُجد (للزيارة السريعة).
  final String id;
  final String kind,revenueGroup;
  bool get isExtraRevenue => kind == 'revenue';
  final String phone;
  final String patientId;

  /// م120 — اسم دخول الموظف الذي أدخل الصف (createdBy)؛ فارغ للقديم.
  final String by;

  /// م95 — الطريقة **الفعلية** لحركة المال (كاش/تحويل/…) منفصلةً عن
  /// تسمية العرض في [payment]: صف «دفعة دين» يعرض التسمية وطريقته
  /// الحقيقية هنا، وصف المصروف يحمل هنا نوع دفعه. فارغةٌ ⇒ تعامَل
  /// بقيمة [payment] (توافقاً مع منشئي صفوف قدامى).
  final String method;

  /// الطريقة المعتمدة في توزيع البطاقة العلوية.
  String get effectiveMethod => method.isNotEmpty ? method : payment;

  /// م-تكافؤ — أجزاء الدفع حسب الطريقة للدفعة **المختلطة** (كاش + تحويل
  /// معاً في صفٍّ مدموج): تُملأ فقط حين تتعدد الطرق فعلاً، وإلا بقيت
  /// فارغة. البنية لا تحمل دفعةً مقسّمة أصلاً (عمود payment مفرد)، فالخلط
  /// ينشأ حصراً من دمج عدة حركات (دفعات نفس الدين في اليوم) بطرقٍ شتى.
  final Map<String, num> payParts;

  /// الأجزاء الفعّالة للتوزيع والفلترة: المختلط بأجزائه، وغيره جزءٌ
  /// واحد بالطريقة الفعلية وكامل المدفوع — فيتطابق مع السلوك القديم.
  Map<String, num> get effectiveParts =>
      payParts.length > 1 ? payParts : {effectiveMethod: paid};

  /// هل الصف مختلط الدفع (أكثر من طريقة)؟
  bool get isMixedPay => payParts.length > 1;
}

/// فترة اليوم — صباحي/مسائي بفاصلٍ افتراضيّ الظهر (12).
enum LedgerPeriod { morning, evening }

const ledgerPeriodLabels = <LedgerPeriod, String>{
  LedgerPeriod.morning: 'صباحي',
  LedgerPeriod.evening: 'مسائي',
};

/// UTC wall-clock representation in the centre zone. Never use the device
/// timezone or modification clock. Offline writes await the server receipt.
int ledgerCreationTime(JMap row) {
  if (row['ledgerPending'] == 1 && row['ledgerUtc'] == null) return 0;
  final raw = '${row['ledgerUtc'] ?? row['created_at'] ?? ''}'.trim();
  final iso = raw.isEmpty ? null : DateTime.tryParse(
    RegExp(r'(Z|[+-]\d\d:?\d\d)$',caseSensitive:false).hasMatch(raw) ? raw : '${raw}Z');
  final legacy = jsNumOr0(row['createdAt']).toInt();
  final ms = iso?.millisecondsSinceEpoch ?? (legacy > 0 ? legacy : jsNumOr0(row['_activityAt']).toInt());
  if (ms <= 0) return 0;
  // Legacy SQLite datetime('now') was UTC. Libya's default is UTC+2.
  return ms + ((row['ledgerOffset'] as num?)?.toInt() ?? 120) * 60000;
}

LedgerPeriod ledgerPeriodOf(num ms, {int cutoffHour = 12}) {
  if (ms <= 0) return LedgerPeriod.morning;
  final h = DateTime.fromMillisecondsSinceEpoch(ms.toInt(),isUtc:true).hour;
  return h < cutoffHour ? LedgerPeriod.morning : LedgerPeriod.evening;
}

/// «الساعة:الدقيقة» محلياً من زمن ms (— إن غاب).
String ledgerTimeLabel(num ms) {
  if (ms <= 0) return '—';
  final d = DateTime.fromMillisecondsSinceEpoch(ms.toInt(),isUtc:true);
  return '${d.hour.toString().padLeft(2, '0')}:'
      '${d.minute.toString().padLeft(2, '0')}';
}

class LedgerTotals {
  const LedgerTotals({
    required this.count,
    required this.value,
    required this.paid,
    required this.remaining,
    required this.expense,
    required this.net,
    this.paidBy = const {},
    this.expenseBy = const {},
  });
  final int count; // عدد حالات الدخل (بلا صفوف المصروف)
  final num value;
  final num paid;
  final num remaining;
  final num expense; // مجموع صفوف المصروف
  final num net; // صافي الدخل = المدفوع − المصروفات

  /// م95 — توزيع البطاقة العلوية: المدفوع حسب الطريقة الفعلية
  /// (كاش/تحويل/…)، والمصروف حسب طريقة دفعه.
  final Map<String, num> paidBy;
  final Map<String, num> expenseBy;

  /// صافي طريقةٍ ما = مدفوعها − مصروفها.
  num netOf(String m) => (paidBy[m] ?? 0) - (expenseBy[m] ?? 0);
}

/// إجماليات — صفوف المصروف تُجمَع في [LedgerTotals.expense] فقط، وصفوف
/// الدخل في value/paid/remaining، والصافي = المدفوع − المصروفات.
LedgerTotals ledgerTotals(List<LedgerRow> rows) {
  var vC = 0, pC = 0, rC = 0, eC = 0;
  var c = 0;
  final paidByC = <String, int>{};
  final expenseByC = <String, int>{};
  for (final x in rows) {
    // مراجعة wave B (قرار المالك: «كاش» = «نقد» = «نقدي»، والمسافاتُ لا
    // تهمّ) — مفتاحُ التوزيع هو التسميةُ القانونية: مرادفُ الكاش يُجمع على
    // «كاش» (فلا يغيب عن بطاقة الكاش ولا يظهر سطراً مستقلاً)، وما سواه كما
    // هو مقصوصاً. المجاميعُ (القيمة/المدفوع/الصافي) لا تتغيّر.
    final m = canonicalPaymentLabel(x.effectiveMethod);
    if (x.isExpense) {
      final evC = toCents(x.value);
      eC += evC;
      expenseByC[m] = (expenseByC[m] ?? 0) + evC;
    } else {
      // م253 — سجلُّ التوثيق يظهر صفاً ولا يُحسب **حالةَ دخل**: القيمةُ
      // صفرٌ فلا تُغيّر جمعاً، لكنَّ العدّادَ لا ينظر إلى القيمة فيتضخّم.
      if (!x.isExtraRevenue && isDocumentationOnly(x.service)) continue;
      vC += toCents(x.value);
      pC += toCents(x.paid);
      rC += toCents(x.remaining);
      if (!x.isExtraRevenue) c++;
      // المدفوع فقط يدخل التوزيع — صفر المدفوع لا يضيف شيئاً.
      // م-تكافؤ — الصف المختلط يوزَّع بأجزائه الحقيقية (كاش على كاش
      // وتحويل على تحويل) بدل نسبة المجموع كله لطريقة آخر دفعة.
      if (x.paid != 0) {
        x.effectiveParts.forEach((pm, amt) {
          final k = canonicalPaymentLabel(pm);
          final aC = toCents(amt);
          if (aC != 0) paidByC[k] = (paidByC[k] ?? 0) + aC;
        });
      }
    }
  }
  return LedgerTotals(
      count: c,
      value: fromCents(vC),
      paid: fromCents(pC),
      remaining: fromCents(rC),
      expense: fromCents(eC),
      net: fromCents(pC - eC),
      paidBy: {for (final e in paidByC.entries) e.key: fromCents(e.value)},
      expenseBy: {for (final e in expenseByC.entries) e.key: fromCents(e.value)});
}

/// صفوف دخل اليوم مرتّبةً بزمن التسجيل تصاعدياً (الأقدم أولاً).
List<LedgerRow> todayLedgerRows(
    List<JMap> records, List<JMap> prosthetics, List<JMap> debts,
    // م132 — الدمج بالدين سلوكٌ دائم (قرار المالك النهائي): دفعات نفس
    // الدين في اليوم سطرٌ واحد تتحدث قيمه، وكل دينٍ آخر سطرٌ مستقل.
    // العلم يبقى للاختبارات التي توثق سلوك السطر المفرد.
    {bool mergeDebtPays = true,
    // م356 — اليومُ المطلوب (`YYYY-MM-DD`)؛ `null` = اليومُ الحقيقي كما كان.
    String? day}) {
  final today = day ?? getCurrentDate();
  num timeOf(JMap r) =>
      ledgerCreationTime(r);
  num remOf(JMap d) => jsNumOr0(d['remaining']);
  num totOf(JMap d) =>
      jsNumOr0(jsOr(d['totalAmount'], jsOr(d['total'], d['total_amount'])));
  // م101 — يوم احتساب الإيراد: incomeDate إن وُجد وإلا تاريخ الصف —
  // فكل مبلغ يُحسب في يومٍ واحد بالضبط (قرار المالك: لا ازدواج).
  // م105 — القيمة الخاصة [kNoIncomeDay] لا تطابق أي يوم أبداً: السجل
  // في السجلات والمالية فقط، خارج كل جداول الدخل اليومي.
  String effDay(JMap r) =>
      jsTruthy(r['incomeDate']) ? '${r['incomeDate']}' : '${r['date'] ?? ''}';
  // مدفوع صف الدين المدموج = أقساط **هذا اليوم** فقط (بيوم احتسابها) —
  // لا الإجمالي التراكمي الذي كان يُظهر دفعة يومٍ آخر في اليومين معاً.
  // دينٌ بلا قائمة أقساط (بيانات قديمة جداً): التراكمي كما كان.
  num paidTodayOf(JMap d) {
    final inst = d['installments'];
    if (inst is! List) {
      return jsNumOr0(jsOr(d['paidAmount'], d['paid_amount']));
    }
    var sC = 0;
    for (final x in inst) {
      if (x is Map &&
          !jsTruthy(x['_deleted']) &&
          effDay(Map<String, Object?>.from(x)) == today) {
        sC += toCents(x['amount']);
      }
    }
    return fromCents(sC);
  }
  String nm(JMap r) => jsTruthy(r['name'])
      ? '${r['name']}'
      : (jsTruthy(r['patient_name']) ? '${r['patient_name']}' : '—');
  String cli(JMap r) => jsTruthy(r['clinic']) ? '${r['clinic']}' : kNoClinic;
  String ph(JMap r) {
    final p = '${r['phone'] ?? ''}';
    return p == 'null' ? '' : p;
  }

  final debtById = {for (final d in debts) '${d['id']}': d};
  // م-تكافؤ — أجزاء دفعات اليوم لكل دين حسب الطريقة (كاش/تحويل/…):
  // تكشف الدفع المختلط في الصف المدموج فتُعرض وتُوزَّع أجزاؤه بدقة بدل
  // نسبة المجموع كله لطريقةٍ واحدة. كل دفعة (بما فيها الأولى) لها سجل
  // isDebtPayment يحمل طريقته — وهذا مصدر الأجزاء.
  final dpPartsByDebtC = <String, Map<String, int>>{};
  for (final r in records) {
    if (effDay(r) != today || !jsTruthy(r['isDebtPayment'])) continue;
    final amtC = toCents(r['amount']);
    if (amtC <= 0) continue;
    final did = '${r['debtId'] ?? ''}';
    if (did.isEmpty || did == 'null') continue;
    final m = '${r['payment'] ?? ''}'.trim();
    if (m.isEmpty) continue;
    final p = dpPartsByDebtC.putIfAbsent(did, () => <String, int>{});
    p[m] = (p[m] ?? 0) + amtC;
  }
  // أجزاء مختلطة فقط، وبشرط مطابقة مجموعها للمدفوع المعروض — أي انحراف
  // (بيانات قديمة بلا سجلات دفعات) يُسقط الأجزاء فيبقى السلوك القديم.
  Map<String, num> mixedPartsOf(String debtId, num paid) {
    final parts = dpPartsByDebtC[debtId];
    if (parts == null || parts.length < 2) return const {};
    var sC = 0;
    parts.forEach((_, v) => sC += v);
    if (sC != toCents(paid)) return const {};
    return {for (final e in parts.entries) e.key: fromCents(e.value)};
  }
  final debtByPros = {
    for (final d in debts)
      if (jsTruthy(d['prostheticId'])) '${d['prostheticId']}': d,
  };
  // م93 — الرابط الحقيقي يكتبه الحفظ على صف الدين لا على السجل:
  // record_saver يخزّن debt.recordId → record.id بينما السجل نفسه لا يحمل
  // debtId إطلاقاً. بلا هذه الخريطة العكسية كان دينُ اليوم لا يُعثر عليه
  // فيظهر الصف «كاملاً ديناً»: القيمة كلّها متبقّية، المدفوع صفر، والطريقة
  // «دين» رغم دفعةٍ أولى حقيقية (بلاغ ما بعد 92).
  final debtByRecord = {
    for (final d in debts)
      if (jsTruthy(d['recordId'])) '${d['recordId']}': d,
  };
  // طريقة الدفع المعروضة لصفّ الدين: الطريقة الحقيقية (كاش/تحويل) متى دُفع
  // شيء، وإلا «دين» (آجل بلا دفع). — بدل عرض كلمة «دين» دائماً.
  String debtPay(JMap? d, num paid) {
    final p = '${d?['payment'] ?? ''}'.trim();
    return (paid > 0 && p.isNotEmpty && p != 'دين') ? p : 'دين';
  }

  // م130 — «المستحق لحظة الدفعة»: إجمالي الدين ناقص مجموع الدفعات
  // السابقة لهذه الدفعة (قرار المالك: محمد الخالد دينه 5,000 دفع منه
  // 2,000 سابقاً — فدفعة اليوم 2,500 تُعرض قيمتها 3,000 لا 5,000 ولا
  // 2,500، فيقرأ الصف: القيمة − المدفوع = المتبقي). القسط يُطابَق عبر
  // recordId، والسابقُ أقدمُ إنشاءً (وبالترتيب عند التساوي). احتياطان:
  // دينٌ بلا قائمة أقساط ⇒ المتبقي الحالي + الدفعة (يكافئها للدفعة
  // الأخيرة)، ودفعة يتيمة بلا دين ⇒ مبلغ الدفعة نفسه.
  num dueAtPayment(JMap d, String recId, num amt) {
    final inst = d['installments'];
    if (inst is List) {
      num? myAt;
      var myIdx = -1;
      for (var i = 0; i < inst.length; i++) {
        final x = inst[i];
        if (x is Map && '${x['recordId'] ?? ''}' == recId) {
          myAt = jsNumOr0(x['createdAt']);
          myIdx = i;
          break;
        }
      }
      if (myIdx >= 0) {
        var beforeC = 0;
        for (var i = 0; i < inst.length; i++) {
          if (i == myIdx) continue;
          final x = inst[i];
          if (x is! Map || jsTruthy(x['_deleted'])) continue;
          final at = jsNumOr0(x['createdAt']);
          if (at < myAt! || (at == myAt && i < myIdx)) {
            beforeC += toCents(x['amount']);
          }
        }
        final dueC = toCents(totOf(d)) - beforeC;
        if (dueC > 0) return fromCents(dueC);
      }
    }
    final fallbackC = toCents(remOf(d)) + toCents(amt);
    return fallbackC > 0 ? fromCents(fallbackC) : amt;
  }

  final rows = <LedgerRow>[];
  final seenReceipts = <String>{};

  for (final r in records) {
    // Receipts are money movements, not visits. No patient or doctor lookup.
    if (jsTruthy(r['isAnalysis'])) {
      final id = '${r['id'] ?? ''}';
      if (revenueDay(r) != today || id.isEmpty || id == 'null' ||
          !seenReceipts.add(id)) {
        continue;
      }
      final patient = revenuePatient(r);
      final amount = jsNumOr0(r['amount']);
      rows.add(LedgerRow(
        id: id,
        kind: 'revenue',
        revenueGroup:pharmacyReceipt(r)?revenueFilters[1]:(revenueId(r)==triRevenueId||r['extraRevenueKind']=='analysis')?revenueFilters[2]:revenueFilters[0],
        name: patient.isEmpty ? 'إيراد إضافي' : patient,
        service: receiptDescription(r),
        clinic: revenueClinic(r).isEmpty ? 'المركز' : revenueClinic(r),
        payment: isCashPayment(r['payment']) ? 'كاش' : 'تحويل',
        by: '${r['createdBy'] ?? ''}',
        timeMs: timeOf(r),
        value: amount,
        paid: amount,
        remaining: 0,
      ));
      continue;
    }
    if (effDay(r) != today || jsTruthy(r['isDebtPayment'])) continue;
    final amt = jsNumOr0(r['amount']);
    final isDebtCase = r['payment'] == 'دين' || jsTruthy(r['isDebt']);
    // م253 — 🔴 عكسُ المتوقَّع: هذا الحارسُ كان **يُخفي** سجلَّ «مراجعة»
    // من إدخال اليوم لأن قيمتَه صفر. وقرارُ المالك أن يظهر هناك (توثيق)
    // ⇒ يُستثنى من الحارس لا يُضاف إليه. ولا يُفسد جمعاً: قيمتُه صفر،
    // وعدُّ حالات الدخل يستثنيه صراحةً في [ledgerTotals].
    if (amt <= 0 && !isDebtCase && !isDocumentationOnly(r['service'])) {
      continue;
    }
    if (isDebtCase) {
      // بحث مزدوج: debtId إن وُجد (بيانات قديمة) وإلا الخريطة العكسية
      // بمعرّف السجل نفسه — وهو مسار البيانات التي يكتبها الحفظ اليوم.
      final d =
          debtById['${r['debtId'] ?? ''}'] ?? debtByRecord['${r['id']}'];
      final value = d != null ? totOf(d) : amt;
      final paid = d != null ? paidTodayOf(d) : 0;
      rows.add(LedgerRow(
        name: nm(r),
        clinic: cli(r),
        service: '${r['service'] ?? ''}',
        payment: debtPay(d, paid),
        // م95 — الطريقة الفعلية لتوزيع البطاقة: طريقة الدين المخزنة.
        method: '${d?['payment'] ?? ''}'.trim(),
        // م-تكافؤ — دفعات اليوم على دين اليوم بطرقٍ مختلفة ⇒ أجزاء.
        payParts: d != null ? mixedPartsOf('${d['id']}', paid) : const {},
        id: '${r['id'] ?? ''}',
        kind: 'r',
        phone: ph(r),
        patientId: resolvePid(r) ?? '',
        by: '${r['createdBy'] ?? ''}',
        timeMs: timeOf(r),
        value: value,
        paid: paid,
        remaining: d != null ? remOf(d) : value,
      ));
    } else {
      rows.add(LedgerRow(
        name: nm(r),
        clinic: cli(r),
        service: '${r['service'] ?? ''}',
        payment: '${r['payment'] ?? ''}',
        id: '${r['id'] ?? ''}',
        kind: 'r',
        phone: ph(r),
        patientId: resolvePid(r) ?? '',
        by: '${r['createdBy'] ?? ''}',
        timeMs: timeOf(r),
        value: amt,
        paid: amt,
        remaining: 0,
      ));
    }
  }

  // 2) التركيبات.
  for (final p in prosthetics) {
    if (effDay(p) != today) continue;
    final amt = jsNumOr0(jsOr(p['total'], p['amount']));
    final isDebtCase = jsTruthy(p['isDebt']);
    if (amt <= 0 && !isDebtCase) continue;
    final svc = jsTruthy(p['type']) ? 'تركيبة ${p['type']}' : 'تركيبات';
    if (isDebtCase) {
      final d = debtByPros['${p['id']}'];
      final value = d != null ? totOf(d) : amt;
      final paid = d != null ? paidTodayOf(d) : 0;
      rows.add(LedgerRow(
        name: nm(p),
        clinic: cli(p),
        service: svc,
        payment: debtPay(d, paid),
        method: '${d?['payment'] ?? ''}'.trim(),
        payParts: d != null ? mixedPartsOf('${d['id']}', paid) : const {},
        id: '${p['id'] ?? ''}',
        kind: 'p',
        phone: ph(p),
        patientId: resolvePid(p) ?? '',
        by: '${p['createdBy'] ?? ''}',
        timeMs: timeOf(p),
        value: value,
        paid: paid,
        remaining: d != null ? remOf(d) : value,
      ));
    } else {
      rows.add(LedgerRow(
        name: nm(p),
        clinic: cli(p),
        service: svc,
        payment: '${p['payment'] ?? 'كاش'}',
        id: '${p['id'] ?? ''}',
        kind: 'p',
        phone: ph(p),
        patientId: resolvePid(p) ?? '',
        by: '${p['createdBy'] ?? ''}',
        timeMs: timeOf(p),
        value: amt,
        paid: amt,
        remaining: 0,
      ));
    }
  }

  // 3) دفعات الديون اليوم — على ديونٍ من أيامٍ سابقة فقط. أما دفعةُ دينِ
  //    اليوم الأولى فمدموجةٌ في صفّ أصله أعلاه (لا صفّ مكرَّر ولا ازدواج مدفوع).
  //    م131 — لكل دفعة: القيمة = المستحق لحظتها، والمتبقي = القيمة −
  //    المدفوع (كان remOf النهائي المشترك فيتطابق خطأً بين دفعتين في
  //    اليوم — بلاغ المالك). ومع [mergeDebtPays] تُدمج دفعات نفس الدين
  //    في اليوم بسطرٍ واحد (عرضٌ فقط — ملف المريض وأقساطه لا يتغيران).
  final dpRecs = <JMap>[];
  for (final r in records) {
    if (effDay(r) != today || !jsTruthy(r['isDebtPayment'])) continue;
    if (jsNumOr0(r['amount']) <= 0) continue;
    final d = debtById['${r['debtId'] ?? ''}'];
    if (d != null && '${d['date'] ?? ''}' == today) continue; // دين اليوم ⇒ مدموج
    dpRecs.add(r);
  }
  LedgerRow dpRow(JMap r, {num? paidSum, int count = 1}) {
    final amt = jsNumOr0(r['amount']);
    final paid = paidSum ?? amt;
    final d = debtById['${r['debtId'] ?? ''}'];
    // في الدمج: المستحق لحظة «أول» دفعةٍ باليوم = مستحق هذه الدفعة +
    // ما دُفع قبلها اليوم — وهنا r هي الأولى زمنياً فالمعادلة مباشرة.
    final due = d != null ? dueAtPayment(d, '${r['id'] ?? ''}', amt) : paid;
    final rem = due - paid;
    return LedgerRow(
      name: nm(r),
      clinic: cli(r),
      service: jsTruthy(r['service'])
          ? '${r['service']}${count > 1 ? ' ×$count' : ''}'
          : 'دفعة دين${count > 1 ? ' ×$count' : ''}',
      payment: 'دفعة دين',
      // م95 — التسمية للعرض؛ الطريقة الفعلية من سجل الدفعة نفسه.
      method: '${r['payment'] ?? ''}'.trim(),
      id: '${r['id'] ?? ''}',
      kind: 'dp',
      phone: ph(r),
      patientId: resolvePid(r) ?? '',
      by: '${r['createdBy'] ?? ''}',
      timeMs: timeOf(r),
      value: due,
      paid: paid,
      remaining: rem > 0 ? rem : 0,
    );
  }

  if (!mergeDebtPays) {
    for (final r in dpRecs) {
      rows.add(dpRow(r));
    }
  } else {
    // تجميع دفعات اليوم بالدين: السطر باسم أول دفعة (قيمتها = المستحق
    // أولاً) ومجموع المدفوع، والوقت للفرز من آخر دفعة عبر timeMs الأكبر.
    final byDebt = <String, List<JMap>>{};
    var orphanIdx = 0;
    for (final r in dpRecs) {
      final key = jsTruthy(r['debtId'])
          ? 'd:${r['debtId']}'
          : 'o:${orphanIdx++}'; // يتيمة بلا دين — لا تُدمج
      byDebt.putIfAbsent(key, () => []).add(r);
    }
    byDebt.forEach((_, group) {
      group.sort((a, b) => timeOf(a).compareTo(timeOf(b)));
      var sumC = 0;
      // م-تكافؤ — أجزاء المجموعة حسب الطريقة: دفعة كاش + دفعة تحويل على
      // نفس الدين تبقى صفاً واحداً لكن بأجزائها الحقيقية (عرضاً وتوزيعاً).
      final partsC = <String, int>{};
      for (final r in group) {
        final amtC = toCents(r['amount']);
        sumC += amtC;
        final m = '${r['payment'] ?? ''}'.trim();
        if (m.isNotEmpty && amtC > 0) partsC[m] = (partsC[m] ?? 0) + amtC;
      }
      final parts = {
        for (final e in partsC.entries) e.key: fromCents(e.value),
      };
      final first = group.first;
      final merged = dpRow(first, paidSum: fromCents(sumC), count: group.length);
      // وقت السطر من آخر دفعة (كصفٍّ حي يقفز لأعلى الجدول مع كل دفعة).
      rows.add(LedgerRow(
        name: merged.name,
        clinic: merged.clinic,
        service: merged.service,
        payment: merged.payment,
        method: '${group.last['payment'] ?? ''}'.trim(),
        payParts: parts.length > 1 ? parts : const {},
        id: merged.id,
        kind: merged.kind,
        phone: merged.phone,
        patientId: merged.patientId,
        by: merged.by,
        timeMs: timeOf(group.last),
        value: merged.value,
        paid: merged.paid,
        remaining: merged.remaining,
      ));
    });
  }

  rows.sort((a, b) => a.timeMs.compareTo(b.timeMs));
  return rows;
}

// ── نظام «التحاليل» — ربط صفوف الدخل بتحاليلها (عرضاً وحذفاً) ──────────────
//
//  صفوف التحاليل محروسةٌ خارج جدول الدخل والمالية (isAnalysis)، فتُقرأ من
//  جدول السجلات مباشرة لبناء خريطتَي ربط: بمعرّف الزيارة (analysisOf) وهي
//  الرابط الحقيقي الذي يكتبه الحفظ، وباسم المريض + يومٍ للاحتياط. لا قيمة
//  مالية تدخل أي إجمالي — عرضٌ بالصلاحية العامة وحذفٌ مشروطٌ بـrecords.delete.

/// تحليلٌ مرتبطٌ للعرض والحذف (الاسم/القيمة/الطريقة/المعرّف).
/// [id] معرّف سجل التحليل في قاعدة البيانات — يتيح الحذف المباشر من الجداول
/// عبر repos.records.delete(id). القيمة الافتراضية '' للتوافق الخلفي.
class AnalysisLink {
  const AnalysisLink({
    required this.name,
    required this.amount,
    required this.payment,
    this.id = '',
  });

  final String name;
  final num amount;
  final String payment;
  // معرّف السجل في قاعدة البيانات — يتيح الحذف المباشر من الجداول.
  final String id;

  // مراجعة wave B — المصنِّفُ الموحّد (كاش/نقد/نقدي مقصوصةً).
  bool get isCash => isCashPayment(payment);
}

/// خريطتا ربط التحاليل: [byRecord] بمعرّف الزيارة (analysisOf)، و[byPatDay]
/// بمفتاح «الاسم|اليوم» للاحتياط حين لا يُطابق المعرّف (بيانات قديمة).
class AnalysisIndex {
  const AnalysisIndex(this.byRecord, this.byPatDay);

  final Map<String, List<AnalysisLink>> byRecord;
  final Map<String, List<AnalysisLink>> byPatDay;

  /// تحاليل صفٍّ: الربط بالمعرّف أولاً ثم بالاسم+اليوم (كما في العرض).
  List<AnalysisLink> forRow(String recId, String name, String day) {
    final byId = byRecord[recId];
    if (byId != null && byId.isNotEmpty) return byId;
    return byPatDay['$name|$day'] ?? const [];
  }
}

/// يبني فهرس التحاليل من صفوف السجلات (isAnalysis فقط). [day] الافتراضي
/// اليوم الحالي (لمفتاح الاسم+اليوم) — يمرَّر صراحةً في الاختبارات.
/// حقل [id] في كل رابط يُملأ من 'id' السجل ليتيح الحذف المباشر.
AnalysisIndex buildAnalysisIndex(List<JMap> records) {
  final byRecord = <String, List<AnalysisLink>>{};
  final byPatDay = <String, List<AnalysisLink>>{};
  for (final r in records) {
    if (!jsTruthy(r['isAnalysis'])) continue;
    // Standalone receipts must never be attached to a same-name visit.
    if (jsTruthy(r['extraRevenueTypeId']) && !jsTruthy(r['analysisOf'])) continue;

    // معرّف سجل التحليل — يُمرَّر في الرابط لإتاحة الحذف المباشر.
    final link = AnalysisLink(
      name: jsTruthy(r['analysisName']) ? '${r['analysisName']}' : 'تحليل',
      amount: jsNumOr0(r['amount']),
      payment: '${r['payment'] ?? ''}'.trim(),
      id: '${r['id'] ?? ''}',
    );
    final of = '${r['analysisOf'] ?? ''}';
    if (of.isNotEmpty && of != 'null') {
      (byRecord[of] ??= []).add(link);
    }
    final nm = '${r['name'] ?? ''}';
    final day = '${r['date'] ?? ''}';
    if (nm.isNotEmpty && day.isNotEmpty) {
      (byPatDay['$nm|$day'] ??= []).add(link);
    }
  }
  return AnalysisIndex(byRecord, byPatDay);
}

// ── م151 — عرض التحاليل وحسابها في «إدخال اليوم» ────────────────────────────
//
//  القاعدة الحاكمة (مواصفة المالك النصية): علامة ✓ **للعرض فقط** وتظهر مرةً
//  واحدة لكل تحليل — على الصف المرتبط به (analysisOf) حصراً، والتحليل القديم
//  بلا ربطٍ يُعلَّم على أول صفوف مريضه في اليوم لا كلِّها. أما **الحساب
//  المالي** فمن صفوف التحاليل المستقلة في القاعدة حصراً بمنع تكرارٍ
//  بالمعرّف الفريد — لا من علامات ✓ ولا من عدد الصفوف أو الزيارات.

/// خريطة «الصف الحامل للعلامة» → تحاليله: كل تحليلٍ يُنسب لصفٍّ واحدٍ
/// بالضبط من [rows]. المرتبط بمعرّف زيارةٍ ظاهرة يُعلَّم عليها؛ والقديم
/// بلا ربطٍ (أو برابطٍ لا يطابق صفاً ظاهراً) يُعلَّم على **أقدم** صفوف
/// مريضه زمناً. تُبنى من صفوف اليوم كلها (قبل الفلاتر) فلا تقفز العلامة
/// بين الصفوف عند تبديل الفلاتر.
Map<String, List<AnalysisLink>> analysisRowMarks(
  List<LedgerRow> rows,
  AnalysisIndex index,
  String day,
) {
  final marks = <String, List<AnalysisLink>>{};
  // التغطية بهوية الكائن: النسخة نفسها من الرابط تسكن الخريطتين
  // (byRecord/byPatDay) في الفهرس، فالمجموعة تميّز المرتبطَ عن اليتيم.
  final covered = <AnalysisLink>{};
  for (final r in rows) {
    if (r.isExpense || r.isExtraRevenue) continue;
    final links = index.byRecord[r.id];
    if (links != null && links.isNotEmpty) {
      marks[r.id] = List<AnalysisLink>.from(links);
      covered.addAll(links);
    }
  }
  // القديم بلا ربطٍ مطابق: أول صف (الأقدم زمناً) لكل مريض.
  final firstRow = <String, LedgerRow>{};
  for (final r in rows) {
    if (r.isExpense || r.isExtraRevenue) continue;
    final cur = firstRow[r.name];
    if (cur == null || r.timeMs < cur.timeMs) firstRow[r.name] = r;
  }
  firstRow.forEach((name, row) {
    final legacy = [
      for (final l in index.byPatDay['$name|$day'] ?? const <AnalysisLink>[])
        if (!covered.contains(l)) l,
    ];
    if (legacy.isEmpty) return;
    marks[row.id] = [...(marks[row.id] ?? const <AnalysisLink>[]), ...legacy];
  });
  return marks;
}

/// إجماليات تحاليل اليوم (كاش/تحويل) من صفوفها المالية المستقلة **حصراً**،
/// بمنع تكرارٍ بالمعرّف الفريد (صفٌّ مكرر بالمزامنة يُحتسب مرة). تحترم
/// نفس مقاييس «إدخال اليوم»: يوم الاحتساب (incomeDate يتقدم على date —
/// وقيمة [kNoIncomeDay] لا تطابق يوماً فتبقى خارج الجدول)، والفترة
/// (صباحية/مسائية بوقت التسجيل)، والعيادة، وطريقة الدفع، والموظف [by]
/// لتقرير الوردية (فارغ = الكل).
({num cash, num transfer}) dayAnalysesTotals(
  List<JMap> records, {
  String? day,
  String nameQuery = '',
  Set<String> clinics = const {},
  Set<String> payments = const {},
  LedgerPeriod? period,
  int cutoffHour = 12,
  String by = '',
}) {
  final today = day ?? getCurrentDate();
  final q = nameQuery.trim();
  var cashC = 0, transferC = 0;
  final seen = <String>{};
  for (final r in records) {
    if (!jsTruthy(r['isAnalysis'])) continue;
    final id = '${r['id'] ?? ''}';
    // منع التكرار: المعرّف الفريد يُحتسب مرة واحدة مهما تكرر الصف.
    if (id.isEmpty || id == 'null' || !seen.add(id)) continue;
    final effDay = jsTruthy(r['incomeDate'])
        ? '${r['incomeDate']}'
        : '${r['date'] ?? ''}';
    if (effDay != today) continue;
    // البحث بالاسم — نفس اصطلاح filterLedgerRows (احتواء خام).
    if (q.isNotEmpty &&
        !revenuePatient(r).contains(q) && !revenueLabel(r).contains(q)) {
      continue;
    }
    if (clinics.isNotEmpty && !clinics.contains('${r['clinic'] ?? ''}')) {
      continue;
    }
    final pay = '${r['payment'] ?? ''}'.trim();
    if (payments.isNotEmpty && !payments.contains(pay)) continue;
    if (period != null) {
      final ms =
          ledgerCreationTime(r);
      if (ledgerPeriodOf(ms, cutoffHour: cutoffHour) != period) continue;
    }
    if (by.isNotEmpty && '${r['createdBy'] ?? ''}' != by) continue;
    final amtC = toCents(r['amount']);
    // مراجعة wave B — المصنِّفُ الموحّد (كان `== 'كاش'` حرفياً).
    if (isCashPayment(pay)) {
      cashC += amtC;
    } else {
      transferC += amtC;
    }
  }
  return (cash: fromCents(cashC), transfer: fromCents(transferC));
}

/// Legacy helper for totals that exclude receipts. [todayLedgerRows] already
/// includes each receipt and must not be passed through this addition.
LedgerTotals totalsWithAnalyses(
  LedgerTotals t,
  ({num cash, num transfer}) a,
) {
  final cashC = toCents(a.cash);
  final transferC = toCents(a.transfer);
  final sumC = cashC + transferC;
  if (sumC == 0) return t;
  final paidByC = <String, int>{
    for (final e in t.paidBy.entries) e.key: toCents(e.value),
  };
  if (cashC != 0) paidByC['كاش'] = (paidByC['كاش'] ?? 0) + cashC;
  if (transferC != 0) {
    paidByC['تحويل'] = (paidByC['تحويل'] ?? 0) + transferC;
  }
  return LedgerTotals(
    count: t.count,
    value: fromCents(toCents(t.value) + sumC),
    paid: fromCents(toCents(t.paid) + sumC),
    remaining: t.remaining,
    expense: t.expense,
    net: fromCents(toCents(t.net) + sumC),
    paidBy: {for (final e in paidByC.entries) e.key: fromCents(e.value)},
    expenseBy: t.expenseBy,
  );
}

/// أوضاع فلاتر التحاليل (تحاليل كاش/تحويل/إجمالي التحاليل): خانات المال
/// الثلاث تعرض قيم التحاليل **وحدها** — لا أي إيرادٍ عادي. عدد الحالات
/// والمتبقي يبقيان من الصفوف الظاهرة، والمصروفات كما هي (الصافي بصيغته:
/// المدفوع − المصروف).
LedgerTotals analysesOnlyTotals(
  LedgerTotals t,
  ({num cash, num transfer}) a,
) {
  final cashC = toCents(a.cash);
  final transferC = toCents(a.transfer);
  final sumC = cashC + transferC;
  final sum = fromCents(sumC);
  return LedgerTotals(
    count: t.count,
    value: sum,
    paid: sum,
    remaining: t.remaining,
    expense: t.expense,
    net: fromCents(sumC - toCents(t.expense)),
    paidBy: {
      if (cashC != 0) 'كاش': fromCents(cashC),
      if (transferC != 0) 'تحويل': fromCents(transferC),
    },
    expenseBy: t.expenseBy,
  );
}

/// أنماط فرز جدول الدخل.
enum LedgerSort { timeAsc, timeDesc, nameAsc, nameDesc, valueDesc, valueAsc }

const ledgerSortLabels = <LedgerSort, String>{
  LedgerSort.timeAsc: 'الساعة (الأقدم)',
  LedgerSort.timeDesc: 'الساعة (الأحدث)',
  LedgerSort.nameAsc: 'الاسم (أ-ي)',
  LedgerSort.nameDesc: 'الاسم (ي-أ)',
  LedgerSort.valueDesc: 'القيمة (الأعلى)',
  LedgerSort.valueAsc: 'القيمة (الأدنى)',
};

/// فلترة صفوف الدخل: اسم (تضمين) + عيادات + طرق دفع (اختيار متعدد؛ فارغ=الكل)
/// + «عليه متبقٍّ فقط».
///
///  م-تكافؤ — فلتر الطريقة يلتقط الصف المختلط عبر أجزائه أيضاً، ثم
///  **يُسقطه على الطريقة المطلوبة وحدها**: فلترة «كاش» تعرض جزء الكاش
///  فقط (قيمةً ومدفوعاً) لا المجموع المدموج — والمتبقي يبقى متبقي الدين
///  الحقيقي. لا دمج بين الطريقتين أثناء الفلترة (قرار المالك).
List<LedgerRow> filterLedgerRows(
  List<LedgerRow> rows, {
  String nameQuery = '',
  Set<String> clinics = const {},
  Set<String> revenueGroups=const {},
  Set<String> payments = const {},
  bool onlyRemaining = false,
  LedgerPeriod? period,
  int cutoffHour = 12,
}) {
  final q = nameQuery.trim();
  LedgerRow project(LedgerRow r) {
    // إسقاط الصف المختلط على الطرق المطلوبة فقط (متى لم تُطابق تسميتُه).
    if (payments.isEmpty || !r.isMixedPay || payments.contains(r.payment)) {
      return r;
    }
    final sub = <String, num>{
      for (final e in r.payParts.entries)
        if (payments.contains(e.key)) e.key: e.value,
    };
    if (sub.isEmpty || sub.length == r.payParts.length) return r;
    var sC = 0;
    sub.forEach((_, v) => sC += toCents(v));
    final s = fromCents(sC);
    return LedgerRow(
      name: r.name,
      clinic: r.clinic,
      service: r.service,
      payment: r.payment,
      method: sub.length == 1 ? sub.keys.first : r.method,
      payParts: sub.length > 1 ? sub : const {},
      id: r.id,
      kind: r.kind,revenueGroup:r.revenueGroup,
      phone: r.phone,
      patientId: r.patientId,
      by: r.by,
      timeMs: r.timeMs,
      isExpense: r.isExpense,
      value: s,
      paid: s,
      remaining: r.remaining,
    );
  }

  bool payMatch(LedgerRow r) =>
      payments.isEmpty ||
      payments.contains(r.payment) ||
      r.effectiveParts.keys.any(payments.contains);

  return [
    for (final r in rows)
      if ((q.isEmpty || r.name.contains(q) || (r.isExtraRevenue && r.service.contains(q))) &&
          (clinics.isEmpty || clinics.contains(r.clinic)) &&
          (revenueGroups.isEmpty || revenueGroups.contains(r.revenueGroup)) &&
          payMatch(r) &&
          (!onlyRemaining || r.remaining > 0) &&
          (period == null ||
              ledgerPeriodOf(r.timeMs, cutoffHour: cutoffHour) == period))
        project(r),
  ];
}

/// خيارات فلتر «الدفع» من الصفوف: تسميات الصفوف + طرق الأجزاء المختلطة
/// (فيظهر «كاش» و«تحويل» كخيارين متى وُجد صفٌّ مختلط) — تستعملها
/// الشاشتان الهاتفية والمكتبية فيتطابق الخياران بالبناء.
List<String> ledgerPayOptions(List<LedgerRow> rows) {
  final s = <String>{};
  for (final r in rows) {
    if (r.payment.isNotEmpty) s.add(r.payment);
    if (r.isMixedPay) s.addAll(r.payParts.keys);
  }
  return s.toList()..sort();
}

/// فرز صفوف الدخل وفق [mode] (نسخة جديدة، لا يمسّ الأصل).
List<LedgerRow> sortLedgerRows(List<LedgerRow> rows, LedgerSort mode) {
  final out = [...rows];
  switch (mode) {
    case LedgerSort.timeAsc:
      out.sort((a, b) => a.timeMs.compareTo(b.timeMs));
    case LedgerSort.timeDesc:
      out.sort((a, b) => b.timeMs.compareTo(a.timeMs));
    case LedgerSort.nameAsc:
      out.sort((a, b) => a.name.compareTo(b.name));
    case LedgerSort.nameDesc:
      out.sort((a, b) => b.name.compareTo(a.name));
    case LedgerSort.valueDesc:
      out.sort((a, b) => b.value.compareTo(a.value));
    case LedgerSort.valueAsc:
      out.sort((a, b) => a.value.compareTo(b.value));
  }
  return out;
}
