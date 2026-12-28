/// ============================================================================
///  البحث الموحّد — **المُطبِّع المركزي** (توأمُ `norm_name`/`norm_phone` الخادميّين)
/// ============================================================================
///
///  مصدرٌ واحدٌ لتطبيع الاستعلام في Dart يطابق **حرفاً بحرف** ما تفعله الدالتان
///  الخادميتان في `supabase/migrations/0110_search_patients_v2.sql`:
///
///   • `normalizeSearchName` ⇐ `public.norm_name(p)`:
///       ١) نزعُ التشكيل U+064B..U+065F و U+0670
///       ٢) طيُّ الهمزات/التاء/الياء: أ إ آ ٱ ⇒ ا · ة ⇒ ه · ى ئ ⇒ ي · ؤ ⇒ و
///       ٣) `TRIM` — 🔴 **فراغاتٌ فقط** (' ') كـ PostgreSQL، لا كلُّ البياض كـ
///          `String.trim()` في Dart. (فرقٌ مقيسٌ: سطرٌ جديدٌ حول الاسم.)
///       ٤) `LOWER`
///       ٥) حذفُ التطويل ـ (U+0640) — **بعد** القصّ كما في SQL حرفياً، فتطويلٌ
///          بادئٌ يتبعه فراغٌ يُبقي الفراغ (حالةٌ مثبتةٌ في اختبار التكافؤ).
///     ⚠️ والفراغان الداخليان **لا يُطويان** في الطبقتين معاً (norm_name الحيّة
///     لا تطويهما، وتغييرُها يُبطل فهرس trigram القائم عليها).
///
///   • `normalizeSearchPhone` ⇐ `public.norm_phone(p)` (نسخة م417 الحيّة):
///       طيُّ الأرقام العربية/الفارسية ⇒ أرقامٌ فقط ⇒ نزعُ `00` ⇒ نزعُ `218` ⇒
///       نزعُ الأصفار البادئة — وهي `normPhone` نفسُها (المصدرُ الموثَّق).
///
///  ولماذا ملفٌّ مستقلٌّ لا `arNorm`: `arNorm` توأمُ فهرسِ FTS المحليّ
///  (`arNormSql`) وفيه قصُّ كلِّ البياض ولا حذفَ للتطويل — وتغييرُه يمسّ فهارسَ
///  محليةً قائمة. فالبحثُ الخادميُّ يأخذ توأمَه هنا، والمحليُّ يبقى كما هو.
library;

import '../utils/ar_normalize.dart' show normPhone;

/// تطويلُ الكلمة (U+0640).
const String kTatweel = '\u0640';

const Map<String, String> _nameFold = {
  'أ': 'ا',
  'إ': 'ا',
  'آ': 'ا',
  'ٱ': 'ا',
  'ة': 'ه',
  'ى': 'ي',
  'ئ': 'ي',
  'ؤ': 'و',
};

/// قصُّ الفراغات (' ') وحدَها من الطرفين — توأمُ `TRIM(x)`/`btrim(x)` في
/// PostgreSQL (لا تقصّ \t ولا \n، على عكس `String.trim()`).
String sqlTrim(String s) => _trimSpaces(s);

String _trimSpaces(String s) {
  var start = 0;
  var end = s.length;
  while (start < end && s.codeUnitAt(start) == 0x20) {
    start++;
  }
  while (end > start && s.codeUnitAt(end - 1) == 0x20) {
    end--;
  }
  return s.substring(start, end);
}

/// توأمُ `public.norm_name(p)` الخادميّ (مع نزع التطويل وطيّ الفراغات المتكررة).
String normalizeSearchName(String? s) {
  if (s == null || s.isEmpty) return '';
  final out = StringBuffer();
  for (final rune in s.runes) {
    // ١) التشكيل والتطويل (U+0640) يُنزعان.
    if ((rune >= 0x064B && rune <= 0x065F) ||
        rune == 0x0670 ||
        rune == 0x0640) {
      continue;
    }
    final ch = String.fromCharCode(rune);
    // ٢) الطيّ.
    out.write(_nameFold[ch] ?? ch);
  }
  // ٣+٤) طيّ الفراغات المتكررة، TRIM (فراغات فقط)، ثم LOWER.
  return _trimSpaces(
    out.toString().replaceAll(RegExp(r' +'), ' '),
  ).toLowerCase();
}

/// توأمُ `public.norm_phone(p)` — `normPhone` نفسُها (لا نسخةَ ثانية).
String normalizeSearchPhone(Object? s) => normPhone(s);

final RegExp _phoneShape = RegExp(r'^[0-9٠-٩۰-۹ +().\-/]+$');

/// هل الاستعلامُ «رقمُ هاتف» (أرقامٌ وفواصلُ فقط، وثلاثةُ أرقامٍ فأكثر بعد
/// التطبيع)؟ توأمُ شرط `is_phone` في `search_patients_v2`.
bool isPhoneLikeQuery(String? q) {
  final t = _trimSpaces(q ?? '');
  if (t.isEmpty || !_phoneShape.hasMatch(t)) return false;
  return normalizeSearchPhone(t).length >= 3;
}

/// تطبيعُ رقم الملف للمطابقة التامّة/البادئة: `upper(btrim(x))` (قصُّ فراغات).
String normalizeSearchFileCode(String? s) =>
    _trimSpaces(s ?? '').toUpperCase();

/// أدنى طولٍ لاستعلامٍ يُرسَل للخادم (بعد القصّ) — حرفٌ واحدٌ يطابق الآلاف.
const int kMinServerQueryLength = 2;

/// تهريبُ محارف LIKE (`\` ثم `%` ثم `_`) — توأمُ `replace(replace(replace(...)))`.
String escapeLikePattern(String s) =>
    s.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

final RegExp _trgmWord = RegExp(r'[\p{L}\p{N}]+', unicode: true);

// A Unicode scalar uses at most 21 bits. A triple fits exactly in a
// native 63-bit positive integer, without allocating substrings per triple.
// JS bitwise operations truncate at 32 bits. Use the literal triple there.
Object _triple(int a, int b, int c) => identical(1, 1.0)
    ? String.fromCharCodes([a, b, c])
    : (a << 42) | (b << 21) | c;

Set<Object> _trigrams(String s) {
  final out = <Object>{};
  for (final m in _trgmWord.allMatches(s.toLowerCase())) {
    var a = 32, b = 32;
    for (final c in m.group(0)!.runes) {
      out.add(_triple(a, b, c));
      a = b;
      b = c;
    }
    out.add(_triple(a, b, 32));
  }
  return out;
}

class SearchTrigrams {
  SearchTrigrams(String query) : _query = _trigrams(query);
  final Set<Object> _query;
  double similarity(String name) {
    if (_query.isEmpty) return 0;
    final terms = _trigrams(name);
    var shared = 0;
    for (final term in terms) {
      if (_query.contains(term)) shared++;
    }
    return shared / (terms.length + _query.length - shared);
  }
}

/// تقريبُ `similarity(a, b)` في pg_trgm: ثلاثياتُ كلِّ كلمةٍ (محارفُ حرفية/
/// رقمية) مُبطَّنةً بفراغين قبلها وفراغٍ بعدها، ثم |A∩B| / |A∪B|.
/// يُستعمل في توأم الاختبار (FakeSyncServer) للدلو 3 «مشابه» وحدَه.
double trigramSimilarity(String a, String b) => SearchTrigrams(b).similarity(a);
