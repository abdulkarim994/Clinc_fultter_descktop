#!/usr/bin/env bash
# م387 — الشواهدُ السالبة: نُسقط كلَّ إصلاحٍ عمداً ونتأكّد أنّ الاختبارَ يسقط.
# شاهدٌ لا يسقط = ادّعاءٌ خاطئٌ لا اختبارٌ ناجح.
set -u
cd /agent/workspace/repo
T=test/m387_code_fixes_test.dart
PASS=0; FAIL=0

check() {
  if flutter test --no-pub "$T" >/tmp/w387.log 2>&1; then
    echo "  ❌ لم يسقط — $1  🔴 ادّعاءٌ خاطئ"; FAIL=$((FAIL+1))
  else
    echo "  ✅ سقط كما يجب — $1"; PASS=$((PASS+1))
  fi
}

echo "══ شواهدُ م387 السالبة ══"

# ① نزعُ ترحيلِ صفِّ المريض ⇒ الرقمُ يضيع بتصحيح الاسم (العطبُ الأصليّ)
cp lib/features/patients/patients_logic.dart /tmp/pl.bak
python3 - <<'PY'
p='lib/features/patients/patients_logic.dart'
s=open(p,encoding='utf-8').read()
s=s.replace("          repos.patients.upsertLocal(moved);","          // NEGWITNESS")
open(p,'w',encoding='utf-8').write(s)
PY
check "① لا ترحيلَ لصفِّ المريض ⇒ الرقمُ يضيع وبطاقةُ المريض تصير ورقة"
cp /tmp/pl.bak lib/features/patients/patients_logic.dart

# ② حذفٌ صلبٌ بدل شاهدِ القبر ⇒ الصفُّ يعود بالمزامنة
cp lib/features/patients/patients_logic.dart /tmp/pl.bak
python3 - <<'PY'
p='lib/features/patients/patients_logic.dart'
s=open(p,encoding='utf-8').read()
s=s.replace("          repos.patients.delete(origName);",
            "          repos.patients.db.execute('DELETE FROM patients WHERE id = ?', [origName]);")
open(p,'w',encoding='utf-8').write(s)
PY
check "② حذفٌ صلبٌ للصفِّ القديم ⇒ يعود من أوّل مزامنة"
cp /tmp/pl.bak lib/features/patients/patients_logic.dart

# ③ 🔴 دمجٌ ضمنيٌّ عند تصادمِ رقمَين ⇒ إهدارُ بطاقةٍ مطبوعة
cp lib/features/patients/patients_logic.dart /tmp/pl.bak
python3 - <<'PY'
p='lib/features/patients/patients_logic.dart'
s=open(p,encoding='utf-8').read()
s=s.replace("if (target != null && targetCode.isNotEmpty && oldCode.isNotEmpty) {",
            "if (false) {")
open(p,'w',encoding='utf-8').write(s)
PY
check "③ دمجٌ ضمنيٌّ عند تصادمِ رقمَين ⇒ يُهدر رقمٌ بلا علمِ المالك"
cp /tmp/pl.bak lib/features/patients/patients_logic.dart

# ④ نقلُ الرقمِ وحدَه بلا الهاتفِ والملاحظات
cp lib/features/patients/patients_logic.dart /tmp/pl.bak
python3 - <<'PY'
p='lib/features/patients/patients_logic.dart'
s=open(p,encoding='utf-8').read()
s=s.replace("          for (final k in const ['phone', 'phone2', 'notes', 'last_visit']) {",
            "          for (final k in const <String>[]) {")
open(p,'w',encoding='utf-8').write(s)
PY
check "④ الهاتفُ والملاحظاتُ لا تُنقل ⇒ ملاحظةٌ طبيّةٌ تضيع بتصحيح اسم"
cp /tmp/pl.bak lib/features/patients/patients_logic.dart

# ⑤ 🔴 عودةُ سقفِ الـ200 ⇒ ثمانيةُ جلساتٍ لترقيم 1580
cp lib/data/repositories/patients_repository.dart /tmp/pr.bak
sed -i 's/^    int limit = 5000,$/    int limit = 200,/' lib/data/repositories/patients_repository.dart
check "⑤ سقفُ 200 ⇒ يبقى 1400 ملفٍّ بلا رقمٍ في الجلسة الواحدة"
cp /tmp/pr.bak lib/data/repositories/patients_repository.dart

# ⑥ تكرارُ الأرقام: التسلسلُ لا يُزاد في الحلقة
cp lib/data/repositories/patients_repository.dart /tmp/pr.bak
sed -i 's/^      seq = candidate.seq;$/      \/\/ NEGWITNESS/' lib/data/repositories/patients_repository.dart
check "⑥ أرقامٌ مكرَّرةٌ في الدفعة ⇒ رقمٌ يفتح ملفَّ غيرِ صاحبه"
cp /tmp/pr.bak lib/data/repositories/patients_repository.dart

# ⑦ 🔴 نزعُ الترقيمِ من نبضةِ ما بعد المزامنة ⇒ تركيبٌ جديدٌ بلا أرقام
cp lib/app/providers.dart /tmp/pv.bak
sed -i 's/^        ref.read(reposProvider).patients.assignMissingFileCodes($/        _negWitness7(/' lib/app/providers.dart
grep -q '_negWitness7' lib/app/providers.dart || { echo "  🔴 نمطُ ⑦ لم يطابق — أصلحِ السكربت"; FAIL=$((FAIL+1)); }
check "⑦ لا ترقيمَ بعد المزامنة ⇒ لا رقمَ على تركيبٍ جديدٍ (بلاغُ المالك)"
cp /tmp/pv.bak lib/app/providers.dart

# ⑧ نزعُ الحمايةِ (try) من داخلِ التأجيل ⇒ استثناءٌ يُعطّل الدورة
cp lib/app/providers.dart /tmp/pv.bak
python3 - <<'PY'
p = 'lib/app/providers.dart'
s = open(p, encoding='utf-8').read()
old = "    Future.microtask(() {\n      try {\n"
assert old in s, 'نمطُ ⑧ لم يطابق'
s = s.replace(old, "    Future.microtask(() {\n      if (true) {\n", 1)
open(p, 'w', encoding='utf-8').write(s)
PY
check "⑧ الترقيمُ بلا حمايةٍ ⇒ استثناءٌ منه يُعطّل دورةَ المزامنة كلَّها"
cp /tmp/pv.bak lib/app/providers.dart

# ⑨ 🔴 عودةُ رسالةِ الطباعة الكاذبة
T2=test/m386_printer_picker_test.dart
cp lib/features/printing/printer_picker.dart /tmp/pp.bak
python3 - <<'PY'
p = 'lib/features/printing/printer_picker.dart'
s = open(p, encoding='utf-8').read()
i = s.index("'الطباعة المباشرة بالبلوتوث معلَّقة")
j = s.index("النظام أو PDF» — وكلاهما يعمل مع أي طابعة.'")
end = j + len("النظام أو PDF» — وكلاهما يعمل مع أي طابعة.'")
s = s[:i] + "'الطباعة المباشرة بالبلوتوث متاحة على الهاتف فقط.'" + s[end:]
open(p, 'w', encoding='utf-8').write(s)
PY
if flutter test --no-pub "$T2" >/tmp/w387b.log 2>&1; then
  echo "  ❌ لم يسقط — ⑨ رسالةٌ تقول «على الهاتف» لمن هو على الهاتف  🔴 ادّعاءٌ خاطئ"
  FAIL=$((FAIL+1))
else
  echo "  ✅ سقط كما يجب — ⑨ رسالةٌ تقول «على الهاتف» لمن هو على الهاتف ⇒ مخرجٌ زائف"
  PASS=$((PASS+1))
fi
cp /tmp/pp.bak lib/features/printing/printer_picker.dart

# ⑩ 🔴 القيمةُ الاحتياطيةُ تخترع رقمَ نسخة
#
#  🔴 والثابتُ في `app_version.dart` لا `app_build.dart`: تصحيحُ موضعٍ منّي —
#  `kAppStage` له وظيفةٌ ثانيةٌ (لصيقةُ بطاقةِ البناء) يحرسها اختبارُ م78،
#  فخلطُ الوظيفتَين أسقط اختباراً لا علاقةَ له بالبلاغ.
cp lib/core/app_version.dart /tmp/av.bak
sed -i "s/^const String kUnknownAppVersion = '(غير معروف)';/const String kUnknownAppVersion = 'v78';/" lib/core/app_version.dart
grep -q "kUnknownAppVersion = 'v78'" lib/core/app_version.dart || { echo "  🔴 نمطُ ⑩ لم يطابق"; FAIL=$((FAIL+1)); }
check "⑩ القيمةُ الاحتياطيةُ تخترع رقمَ نسخةٍ يبدو حقيقياً"
cp /tmp/av.bak lib/core/app_version.dart

# ⑪ 🔴 الاحتياطُ يسقط إلى لصيقةِ البناء ⇒ يعود v78 من بابٍ آخر
cp lib/core/app_version.dart /tmp/av.bak
sed -i 's/    _installed.isEmpty ? kUnknownAppVersion : _installed;/    _installed.isEmpty ? kAppStage : _installed;/' lib/core/app_version.dart
check "⑪ الاحتياطُ لصيقةُ البناء ⇒ يعود v78 من بابٍ آخر"
cp /tmp/av.bak lib/core/app_version.dart

echo "── الحاصل: $PASS سقطت كما يجب · $FAIL لم تسقط ──"
[ "$FAIL" -eq 0 ] || exit 1
