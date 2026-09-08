#!/usr/bin/env bash
# م391 — شواهدُ سالبة. 🔴 شاهدٌ لا يسقط = ادّعاءٌ خاطئ.
set -u
cd /agent/workspace/repo
T=test/m391_suggestion_code_test.dart
PASS=0; FAIL=0
runcheck() {
  if flutter test --no-pub "$1" >/tmp/w391.log 2>&1; then
    echo "  ❌ لم يسقط — $2  🔴 ادّعاءٌ خاطئ"; FAIL=$((FAIL+1))
  else echo "  ✅ سقط كما يجب — $2"; PASS=$((PASS+1)); fi
}
need() { grep -q "$1" "$2" || { echo "  🔴 نمطٌ لم يطابق في $2"; FAIL=$((FAIL+1)); }; }
A=lib/features/records/add_record_screen.dart
F=lib/features/patients/file_code_field.dart
echo "══ شواهدُ م391 السالبة ══"

# ① 🔴 نزعُ التحديثِ عند اختيار الاقتراح ⇒ يعود البلاغُ حرفياً
cp "$A" /tmp/a.bak
python3 - <<'PY'
p='lib/features/records/add_record_screen.dart'
s=open(p,encoding='utf-8').read()
old="    _refreshFileCode(deep: true);\n    _snack('تم الربط بسجل المريض:"
assert old in s, 'n1'
s=s.replace(old,"    _snack('تم الربط بسجل المريض:",1)
open(p,'w',encoding='utf-8').write(s)
PY
runcheck "$T" "① اختيارُ الاقتراحِ لا يُحدّث الرقمَ ⇒ يُستبدل رقمُ بطاقةِ المريض"
cp /tmp/a.bak "$A"

# ② 🔴 التحديثُ رخيصٌ عند الاختيار ⇒ لا يجد صفَّ المريضِ بمفتاحِ الهاتف
cp "$A" /tmp/a.bak
python3 - <<'PY'
p='lib/features/records/add_record_screen.dart'
s=open(p,encoding='utf-8').read()
old="    _refreshFileCode(deep: true);\n    _snack('تم الربط"
assert old in s, 'n2'
s=s.replace(old,"    _refreshFileCode();\n    _snack('تم الربط",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "_refreshFileCode();" "$A"
runcheck "$T" "② التحديثُ رخيصٌ عند الاختيار ⇒ صفٌّ بمفتاحِ هاتفٍ لا يُوجد"

cp /tmp/a.bak "$A"

# ③ 🔴 المرشَّحُ يفوز على رقمِ المريضِ القائم ⇒ بطاقةٌ تُبطل
cp "$F" /tmp/f.bak
python3 - <<'PY'
p='lib/features/patients/file_code_field.dart'
s=open(p,encoding='utf-8').read()
old="""  final existing =
      existingFileCodeFor(repos, name: name, phone: phone, deep: deep);
  if (existing != null) return existing;"""
assert old in s, 'n3'
s=s.replace(old,"""  final existing =
      existingFileCodeFor(repos, name: name, phone: phone, deep: deep);
  if (existing != null && false) return existing;""",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "existing != null && false" "$F"
runcheck "$T" "③ المرشَّحُ يفوز على رقمِ المريضِ القائم ⇒ بطاقتُه تُبطل"
cp /tmp/f.bak "$F"

# ④ 🔴 نزعُ **استعمالِ** المرشَّح المذكَّر ⇒ مسحٌ كاملٌ مع كلِّ حرف
#
#  🔴 تصحيحُ حارسٍ منّي: أسقطتُ **تعريفَ** الحقل أوّلاً ولم يسقط شيء، لأنّ
#  الحارسَ كان يفحص وجودَ الاسمِ لا موضعَ استعمالِه. ⇒ يُنزع الاستعمال.
cp "$A" /tmp/a.bak
python3 - <<'PY'
p='lib/features/records/add_record_screen.dart'
s=open(p,encoding='utf-8').read()
old="      cachedCandidate: _codeCandidate,"
assert old in s, 'n4'
s=s.replace(old,"      cachedCandidate: null,",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "cachedCandidate: null," "$A"
runcheck "$T" "④ لا يُستعمل المرشَّحُ المذكَّر ⇒ مسحُ 1500 ملفٍّ مع كلِّ محرف"
cp /tmp/a.bak "$A"

# ⑤ 🔴 دهسُ رقمٍ كتبه المالكُ بيده عند اختيار الاقتراح
cp "$A" /tmp/a.bak
python3 - <<'PY'
p='lib/features/records/add_record_screen.dart'
s=open(p,encoding='utf-8').read()
old="    if (fileCodeEdited) return;"
assert old in s, 'n5'
s=s.replace(old,"    if (false) return;",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "if (false) return;" "$A"
runcheck "$T" "⑤ رقمٌ كتبه المالكُ بيده يُدهس عند اختيار اقتراح"
cp /tmp/a.bak "$A"

echo "── الحاصل: $PASS سقطت كما يجب · $FAIL لم تسقط ──"
[ "$FAIL" -eq 0 ] || exit 1
