/// م344 — **تاريخُ الإنشاء بجوار سطر التشخيص والملاحظة الطبية**
///
/// ## طلبُ المالك (2026-09-03)
///
/// «الملاحظات الطبية والتشخيص لازم يكتب جنبها تاريخ الإنشاء عند حفظه لو
/// أردنا الرجوع إليها مستقبلاً بسرعة».
///
/// ## 🔴 لماذا يُلحَق التاريخُ بالسطر نفسِه لا في حقلٍ موازٍ
///
/// `config.patientMedical[الاسم].diagnosis` و`.notes` نصّان بأسطرٍ يقرؤهما
/// **أربعةُ مستهلكين** كما هما: الحوارُ الطبيّ · تقريرُ الأسنان (`reports.dart`
/// موضعان) · حوارُ تقرير السنّ (`tooth_report_dialog.dart` ينسخهما إلى
/// التقرير) · و`home_logic.dart` (وجودٌ فقط). وحقلٌ موازٍ (`diagnosisAt: [...]`)
/// يتباعد عن الأسطر عند الحذف أو الدمج بين جهازين — سطرٌ يُحذف هنا وتاريخٌ
/// يبقى هناك. أمّا التاريخُ **داخلَ السطر** فيسافر معه حيث سافر، ويُدمج معه،
/// ويُحذف معه: لا حالةَ يمكن أن تفترق.
///
/// ## الصيغة
///
/// `نصُّ السطر ⟨2026-09-03⟩` — فاصلٌ لا يظهر في نصٍّ طبّيٍّ عاديّ. السطرُ
/// القديمُ بلا فاصلٍ يبقى كما هو ويُعرض بلا تاريخ (**لا هجرةَ بيانات**)،
/// والمستهلكون يمرّون على [medLineText] فلا يطبعون القوسَين أبداً.
library;

const String kMedDateOpen = '⟨';
const String kMedDateClose = '⟩';

final RegExp _tail = RegExp(r'\s*⟨(\d{4}-\d{2}-\d{2})⟩\s*$');

/// نصُّ السطر بلا تاريخه.
String medLineText(String line) => line.replaceFirst(_tail, '').trimRight();

/// تاريخُ الإنشاء إن وُجد (`YYYY-MM-DD`)، وإلا فارغ.
String medLineDate(String line) => _tail.firstMatch(line)?.group(1) ?? '';

String _today() {
  final d = DateTime.now();
  return '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

/// يختم سطراً جديداً بتاريخ اليوم (أو [date] إن مُرِّر) — ولا يختم فارغاً
/// ولا يُكرّر ختماً موجوداً (إعادةُ الختم تُزوّر تاريخَ الإنشاء).
String stampMedLine(String text, {String? date}) {
  final t = text.trim();
  if (t.isEmpty) return '';
  if (medLineDate(t).isNotEmpty) return t;
  return '$t $kMedDateOpen${date ?? _today()}$kMedDateClose';
}

/// م362 — 🔴 **العودةُ من محرِّرٍ يعرض الأسطرَ مجرَّدةً**: يُعيد ختمَ كلِّ
/// سطرٍ إلى **ختمِه الأصليّ** بمطابقة نصِّه المجرَّد مع [stampedSource].
///
/// الحاجةُ إليها مقيسةٌ: حوارُ تقرير السنّ يجرّد التشخيصَ والملاحظاتِ عند
/// الفتح (صوابٌ — التقريرُ يُطبع للمريض)، وزرُّ «حفظ معلومات المريض» كان
/// يكتب **المجرَّدَ** فوق `config.patientMedical` ⇒ تُمحى تواريخُ إنشاء كلِّ
/// الأسطر بضغطةٍ واحدة، وهي عينُ ما طلبه المالكُ في م344.
///
/// القواعد: السطرُ الموجودُ يستعيد سطرَه الأصليَّ حرفياً (فالقديمُ بلا ختمٍ
/// يبقى بلا ختم — «لا هجرةَ بيانات») · والسطرُ الجديدُ أو المعدَّلُ نصُّه
/// يُختم بـ[date] أو باليوم · والمحذوفُ لا يعود · والترتيبُ ترتيبُ المحرِّر ·
/// وتكرارُ النصِّ نفسِه يستهلك ختماً واحداً لكلِّ سطرٍ لا يُعيد الأوّلَ مرّتين.
String restampMedLines(
  Object? plainMultiline,
  Object? stampedSource, {
  String? date,
}) {
  final originals = <String, List<String>>{};
  for (final l in '${stampedSource ?? ''}'.split('\n')) {
    final key = medLineText(l).trim();
    if (key.isEmpty) continue;
    (originals[key] ??= []).add(l.trim());
  }
  final out = <String>[];
  for (final l in '${plainMultiline ?? ''}'.split('\n')) {
    final key = medLineText(l).trim();
    if (key.isEmpty) continue;
    final pool = originals[key];
    if (pool != null && pool.isNotEmpty) {
      out.add(pool.removeAt(0));
    } else {
      out.add(stampMedLine(l, date: date));
    }
  }
  return out.join('\n');
}

/// نصٌّ متعدّدُ الأسطر → الأسطرُ بلا تواريخها، للطباعة والتقارير.
List<String> medLinesPlain(Object? multiline) {
  final s = '${multiline ?? ''}';
  if (s.trim().isEmpty) return const [];
  return [
    for (final l in s.split('\n'))
      if (medLineText(l).trim().isNotEmpty) medLineText(l).trim(),
  ];
}
