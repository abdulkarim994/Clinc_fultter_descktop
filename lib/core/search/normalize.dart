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
///       ٣) حذف التطويل وطي الفراغات المتكررة وقص الفراغ العادي عند الطرفين.
///       ٤) التحويل إلى أحرف صغيرة مع الحفاظ على التبويب والأسطر الجديدة.
///
//////   • `normalizeSearchPhone` ⇐ `public.norm_phone(p)` (نسخة م417 الحيّة):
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
  // A single pass over UTF-16 also preserves surrogate pairs. PostgreSQL
  // trims only ASCII spaces. Do not turn tabs or NBSP into word boundaries.
  StringBuffer? out;
  var space = true;
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    final mark = (c >= 0x064B && c <= 0x065F) || c == 0x0670 || c == 0x0640;
    final skip = mark || (c == 32 && space);
    final next = switch (c) {
      0x623 || 0x625 || 0x622 || 0x671 => 0x627,
      0x629 => 0x647,
      0x649 || 0x626 => 0x64a,
      0x624 => 0x648,
      _ => c,
    };
    if (skip || next != c) out ??= StringBuffer(s.substring(0, i));
    if (skip) continue;
    out?.writeCharCode(next);
    space = c == 32;
  }
  final text = out?.toString() ?? s;
  return (space && text.isNotEmpty ? text.substring(0, text.length - 1) : text)
      .toLowerCase();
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
String normalizeSearchFileCode(String? s) => _trimSpaces(s ?? '').toUpperCase();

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
