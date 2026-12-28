/// ============================================================================
///  م85 — النقود بالقروش الصحيحة: حسابٌ لا ينجرف أبداً
/// ============================================================================
///
///  المشكلة بلغة العيادة
///  ────────────────────
///  الحاسوب يخزّن الأرقام الصحيحة بدقّة مطلقة، لكنه يخزّن الأرقام بفواصل
///  (10.5) **تقريباً** (10.4999999…). في جمعٍ واحد لا يظهر شيء، لكن في
///  تقريرٍ يجمع آلاف الأقساط والدفعات والنِّسب قد يظهر يوماً **فرقُ قرشٍ**
///  لا يُفسَّر — وهو ما يهزّ ثقة المحاسب في منتجٍ يُباع لعيادات.
///
///  العلاج
///  ──────
///  الحساب الداخلي كله يجري على **قروشٍ صحيحة** (int): «10.5 ديناراً» تصير
///  «1050 قرشاً»، فالجمع والطرح والنسب تجري على أعداد صحيحة **لا تنجرف
///  أبداً**، ثم تُقسَم على 100 عند العرض فقط.
///
///  ⚠ لماذا لا نغيّر التخزين والإرسال
///  ─────────────────────────────────
///  هذا التطبيق يشارك صيغة البيانات (مبالغ عشرية) مع خلفية Supabase ومع
///  نسخة الويب Vue. فتغييرُ وحدة **الإرسال** إلى قروش بلا حقل إصدار في
///  البروتوكول يجعل نسخةً قديمة تقرأ 1050 على أنها 1050 ديناراً — فسادُ
///  مبلغٍ بمعامل 100 بين الأجهزة. ولذلك: **الحساب بالقروش، والتخزين والإرسال
///  يبقيان بالدينار العشري كما هو** — لكن مضبوطَين على القرش تماماً عند كل
///  كتابة عبر [quantize]، فلا غبار دون القرش يُخزَّن أبداً.
library;

import 'utils/js_compat.dart' show foldArabicDigits, jsNumOr0;

/// عدد القروش في وحدة العملة. ثنائيُّ المنزلة العشرية معيارُ العملات هنا.
const int kMinorPerUnit = 100;

/// Convert a decimal amount to the v3 ledger unit, rounding ties away from zero.
int toCents(Object? currency) => _scaled(currency, kMinorPerUnit, 1);

// Parse the decimal representation before multiplication. A binary product
// such as 1.005 * 100 is already below the half-cent boundary.
int _scaled(Object? value, int factor, int divisor) {
  if (value == null || factor == 0) return 0;
  if (value is int && divisor == 1 &&
      value.abs() <= 9007199254740991 ~/ factor.abs()) {
    return value * factor;
  }
  final raw = value is String ? foldArabicDigits(value.trim()) : value;
  final n = raw is num ? raw : jsNumOr0(raw);
  if (!n.isFinite || n == 0) return 0;
  if (n.abs() <= 9007199254740991 ~/ factor.abs() && n == n.truncate()) {
    final product = n.toInt() * factor;
    final magnitude = product.abs() ~/ divisor +
        (product.abs() % divisor * 2 >= divisor ? 1 : 0);
    return product < 0 ? -magnitude : magnitude;
  }
  final text = raw is String && raw.length <= 64 && _decimal.hasMatch(raw)
      ? raw
      : n.toString();
  final parts = _decimalFraction(text);
  return _roundRatio(parts.numerator * BigInt.from(factor),
      parts.denominator * BigInt.from(divisor));
}

({BigInt numerator, BigInt denominator}) _decimalFraction(String text) {
  final e = text.toLowerCase().indexOf('e');
  final mantissa = e < 0 ? text : text.substring(0, e);
  final dot = mantissa.indexOf('.');
  final power = (e < 0 ? 0 : int.parse(text.substring(e + 1))) -
      (dot < 0 ? 0 : mantissa.length - dot - 1);
  var numerator = BigInt.parse(mantissa.replaceFirst('.', ''), radix: 10);
  var denominator = BigInt.one;
  if (power > 0) numerator *= BigInt.from(10).pow(power);
  if (power < 0) denominator *= BigInt.from(10).pow(-power);
  return (numerator: numerator, denominator: denominator);
}

/// Inverse of the legacy doctor split for payments without a saved lab cost.
/// Round the difference once. Rounding the quotient first changes half ties.
int inferredLabCents(int full, int doctor, num rate) {
  if (!rate.isFinite) throw ArgumentError.value(rate, 'rate');
  final pct = _decimalFraction(rate == 0 ? '1' : rate.toString());
  final numerator = BigInt.from(full) * pct.numerator -
      BigInt.from(doctor) * BigInt.from(100) * pct.denominator;
  final result = _roundRatio(
      pct.numerator.isNegative ? -numerator : numerator, pct.numerator.abs());
  return result > 0 ? result : 0;
}

final _decimal = RegExp(r'^[+-]?(?:[0-9]+[.]?[0-9]*|[.][0-9]+)(?:[eE][+-]?[0-9]{1,3})?$');

int _roundRatio(BigInt numerator, BigInt denominator) {
  final whole = (numerator.abs() + (denominator >> 1)) ~/ denominator;
  final signed = numerator.isNegative ? -whole : whole;
  if (!signed.isValidInt) throw RangeError('Amount outside ledger range');
  return signed.toInt();
}

int wholeFromCents(int cents) =>
    _roundRatio(BigInt.from(cents), BigInt.from(kMinorPerUnit));

/// قروش صحيحة ⇒ دينار عشري للعرض والتخزين والإرسال.
///
/// يعيد `int` حين يكون المبلغ دنانير كاملة كي يبقى تمثيل JSON مطابقاً
/// للسابق (`5` لا `5.0`)، وإلا `double`. هذا يحفظ تكافؤ حمولة المزامنة.
num fromCents(int cents) =>
    cents % kMinorPerUnit == 0 ? cents ~/ kMinorPerUnit : cents / kMinorPerUnit;

/// يضبط مبلغاً عشرياً على القرش: يحوّله قروشاً ثم يعيده عشرياً. يُستعمَل
/// عند **حدود الكتابة** فلا يُخزَّن غبارٌ دون القرش أبداً. عديم الأثر على
/// مبلغٍ مضبوطٍ أصلاً.
num quantize(Object? currency) => fromCents(toCents(currency));

/// يجمع حقلاً من صفوفٍ **بالقروش الصحيحة** ثم يعيد الدينار العشري.
///
/// هذا قلب الإصلاح: `fold` على `double` يراكم غبار التقريب عبر آلاف
/// الصفوف؛ والجمع بالقروش الصحيحة **يستحيل أن ينجرف**.
num sumMoney(Iterable<Map<String, Object?>> rows, String key) {
  var cents = 0;
  for (final r in rows) {
    cents += toCents(r[key]);
  }
  return fromCents(cents);
}

/// نصيبٌ بنسبةٍ مئوية، محسوبٌ بالقروش الصحيحة ومقرَّبٌ لأقرب قرش.
int shareCents(int baseCents, num pct) => _scaled(pct, baseCents, 100);

const Set<String> _threeDecimalCurrencies = {
  'د.ل',
  'LYD',
  'TND',
  'BHD',
  'KWD',
  'OMR',
  'JOD',
  'IQD',
};

/// عدد الوحدات الصغرى (1000 للعملات ذات الثلاث خانات العشرية، و100 لغيرها).
int minorScaleForCurrency(String? currency) {
  final cur = (currency ?? '').trim();
  if (cur.isEmpty) return kMinorPerUnit;
  if (_threeDecimalCurrencies.contains(cur) ||
      _threeDecimalCurrencies.contains(cur.toUpperCase())) {
    return 1000;
  }
  return kMinorPerUnit;
}

/// تحويل مبلغ إلى وحدات صغرى صحيحة وفق معامل [scale] (افتراضياً 100).
int toMinor(num amount, {int scale = kMinorPerUnit}) {
  final s = scale <= 0 ? kMinorPerUnit : scale;
  return _scaled(amount, s, 1);
}

/// إعادة الوحدات الصغرى الصحيحة إلى مبلغٍ عشريّ وفق [scale].
num fromMinor(int minor, {int scale = kMinorPerUnit}) {
  final s = scale <= 0 ? kMinorPerUnit : scale;
  return minor % s == 0 ? minor ~/ s : minor / s;
}

/// جمع حقلٍ مالي عبر الصفوف بوحداتٍ صغرى صحيحة وفق [scale].
num sumMinor(
  Iterable<Map<String, Object?>> rows,
  String key, {
  int scale = kMinorPerUnit,
}) {
  final s = scale <= 0 ? kMinorPerUnit : scale;
  var total = 0;
  for (final r in rows) {
    total += toMinor(jsNumOr0(r[key]), scale: s);
  }
  return fromMinor(total, scale: s);
}

/// تنسيق مبلغٍ لحقول التحرير: عدد صحيح إن خلا من الكسر، وإلا كسر مقلَّم حتى 3 خانات.
String formatEditableAmount(num v) {
  if (!v.isFinite) return '0';
  final m = toMinor(v, scale: 1000);
  if (m == 0) return '0';
  final neg = m < 0;
  final absM = m.abs();
  final whole = absM ~/ 1000;
  final frac = absM % 1000;
  final prefix = neg ? '-' : '';
  if (frac == 0) return '$prefix$whole';
  final fracStr = frac.toString().padLeft(3, '0').replaceFirst(RegExp(r'0+$'), '');
  return '$prefix$whole.$fracStr';
}

const moneyInputError =
    'أدخل مبلغًا بمنزلتين عشريتين كحد أقصى مثل 12.50 أو ١٢٫٥٠. لم يتم الحفظ.';

// Verify the original text before double parsing can erase trailing digits.
// Blank optional fields keep their existing required/zero semantics.
final _enteredMoney = RegExp(r'^[+-]?(?:[0-9]+(?:\.[0-9]{0,2}0*)?|\.[0-9]{1,2}0*)$');
bool validMoneyInput(String input) {
  final raw = input.trim();
  if (raw.isEmpty) return true;
  if (raw.length > 64 || raw.contains(RegExp('[,،٬]'))) return false;
  final value = foldArabicDigits(raw);
  if (!_enteredMoney.hasMatch(value)) return false;
  final parts = _decimalFraction(value);
  final cents = parts.numerator * BigInt.from(100) ~/ parts.denominator;
  if (cents.abs() > BigInt.from(9007199254740991)) return false;
  return toCents(double.parse(value)) == cents.toInt() &&
      toCents(fromCents(cents.toInt())) == cents.toInt();
}

bool isLedgerAmount(num value) =>
    value.isFinite && validMoneyInput(value.toString());
