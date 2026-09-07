#!/usr/bin/env bash
# م388 — الشواهدُ السالبة: نُسقط كلَّ حراسةٍ عمداً ونتأكّد أنّ الاختبارَ يسقط.
# 🔴 شاهدٌ لا يسقط = ادّعاءٌ خاطئٌ لا اختبارٌ ناجح.
#
# وكلُّ تعديلٍ هنا يُتحقَّق بـ`grep -q` أنّه **طابق فعلاً** — وإلا أُعلن
# «النمطُ لم يطابق» بدل أن يمرّ الشاهدُ صامتاً على ملفٍّ لم يتغيّر.
set -u
cd /agent/workspace/repo
T=test/m388_manual_code_test.dart
PASS=0; FAIL=0

check() {
  if flutter test --no-pub "$T" >/tmp/w388.log 2>&1; then
    echo "  ❌ لم يسقط — $1  🔴 ادّعاءٌ خاطئ"; FAIL=$((FAIL+1))
  else
    echo "  ✅ سقط كما يجب — $1"; PASS=$((PASS+1))
  fi
}
need() { grep -q "$1" "$2" || { echo "  🔴 نمطٌ لم يطابق في $2 — أصلحِ السكربت"; FAIL=$((FAIL+1)); }; }

R=lib/data/repositories/patients_repository.dart
M=lib/features/patients/file_code_manual.dart
D=lib/features/patients/file_code_duplicates.dart
P=lib/features/patients/patient_profile_screen.dart
S=lib/features/settings/settings_screen.dart

echo "══ شواهدُ م388 السالبة ══"

# ① 🔴 نزعُ رفضِ الرقمِ المأخوذ ⇒ رقمٌ واحدٌ يفتح ملفَّين
cp "$R" /tmp/r.bak
python3 - <<'PY'
p='lib/data/repositories/patients_repository.dart'
s=open(p,encoding='utf-8').read()
old="      if (!onlySelf) return SetFileCodeOutcome.taken;"
assert old in s, 'نمطُ ① لم يطابق'
s=s.replace(old,"      if (false) return SetFileCodeOutcome.taken;",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "if (false) return SetFileCodeOutcome.taken" "$R"
check "① رقمٌ مأخوذٌ يُمنح لمريضٍ ثانٍ ⇒ بطاقةٌ تفتح ملفَّ غيرِ صاحبها"
cp /tmp/r.bak "$R"

# ② 🔴 قصرُ الفحصِ على الأحياء ⇒ يُعاد منحُ رقمِ ملفٍّ محذوفٍ بطاقتُه بيدِ أحد
cp "$R" /tmp/r.bak
python3 - <<'PY'
p='lib/data/repositories/patients_repository.dart'
s=open(p,encoding='utf-8').read()
old="    if (fileCodeTaken(code)) {"
i=s.index("  SetFileCodeOutcome setFileCodeManually")
j=s.index(old, i)
s=s[:j]+"    if (byFileCode(code).isNotEmpty) {"+s[j+len(old):]
open(p,'w',encoding='utf-8').write(s)
PY
need "if (byFileCode(code).isNotEmpty)" "$R"
check "② المحذوفُ لا يُفحص ⇒ رقمُه يُمنح لمريضٍ آخر"
cp /tmp/r.bak "$R"

# ③ 🔴 توحيدٌ بالاسمِ بدل المعرّفِ ⇒ يُخفي تعارضَ سميَّين ببطاقةٍ واحدة
cp "$R" /tmp/r.bak
python3 - <<'PYX'
p='lib/data/repositories/patients_repository.dart'
s=open(p,encoding='utf-8').read()
old="        (byCode[c] ??= {})[id] ="
assert old in s, 'نمطُ ③ لم يطابق'
s=s.replace(old,"        (byCode[c] ??= {})[n] =",1)
open(p,'w',encoding='utf-8').write(s)
PYX
need "(byCode\[c\] ??= {})\[n\] =" "$R"
check "③ توحيدٌ بالاسم ⇒ شخصان مختلفان ببطاقةٍ واحدةٍ لا يُريان"
cp /tmp/r.bak "$R"

# ④ 🔴 الأرقامُ الفارغة — **طبقتان تكفي كلٌّ منهما وحدَها** (قياسٌ لا تخمين)
#
#  🔴 تصحيحُ ادّعاءٍ منّي مرّتين:
#   • أسقطتُ شرطَ SQL وحدَه ⇒ لم يسقط شيء (التطبيعُ يُرشّح الفارغَ في الحلقة).
#   • ثمّ أسقطتُ التطبيعَ وحدَه ⇒ لم يسقط شيء (SQL يُرشّحه قبل الحلقة).
#  ⇒ الخلاصةُ المقيسة: **دفاعٌ في طبقتين**، ولا نزعُ طبقةٍ واحدةٍ يُرى.
#  والشاهدُ الصادقُ يُسقطهما معاً — فيُثبت أنّ الخاصّيّةَ محروسةٌ فعلاً،
#  ويُصرَّح أنّ أيَّ طبقةٍ منهما تكفي وحدَها.
cp "$R" /tmp/r.bak
python3 - <<'PYX'
p='lib/data/repositories/patients_repository.dart'
s=open(p,encoding='utf-8').read()
i=s.index('Map<String, List<String>> duplicateFileCodes()')
a="""        "WHERE file_code IS NOT NULL AND file_code <> '' "
        'AND _deleted = 0$ownerSql',"""
assert a in s, 'نمطُ ④/أ لم يطابق'
s=s.replace(a,"""        'WHERE 1=1 '
        'AND _deleted = 0$ownerSql',""",1)
b="        if (c == null) continue;"
j=s.index(b, s.index('Map<String, List<String>> duplicateFileCodes()'))
s=s[:j]+"        final c2 = c ?? 'EMPTY';"+s[j+len(b):]
s=s[:j]+s[j:].replace("(byCode[c] ??= {})[id] =","(byCode[c2] ??= {})[id] =",1)
open(p,'w',encoding='utf-8').write(s)
PYX
need "WHERE 1=1" "$R"
need "final c2 = c ?? 'EMPTY'" "$R"
check "④ الطبقتان معاً ⇒ تنبيهٌ كاذبٌ عن كلِّ ملفٍّ بلا رقم"
cp /tmp/r.bak "$R"

# ⑤ إدخالُ المحذوفين في الكشف ⇒ تعارضٌ لا وجودَ له
cp "$R" /tmp/r.bak
python3 - <<'PY'
p='lib/data/repositories/patients_repository.dart'
s=open(p,encoding='utf-8').read()
i=s.index('Map<String, List<String>> duplicateFileCodes()')
old="        'AND _deleted = 0$ownerSql',"
j=s.index(old, i)
s=s[:j]+"        'AND 1=1$ownerSql',"+s[j+len(old):]
open(p,'w',encoding='utf-8').write(s)
PY
need "AND 1=1\$ownerSql" "$R"
check "⑤ المحذوفون في الكشف ⇒ تعارضٌ يُعرض ولا وجودَ له"
cp /tmp/r.bak "$R"

# ⑥ 🔴 نزعُ التأكيدِ قبل استبدالِ رقمٍ قائم ⇒ بطاقةٌ تُبطل في صمت
cp "$M" /tmp/m.bak
python3 - <<'PY'
p='lib/features/patients/file_code_manual.dart'
s=open(p,encoding='utf-8').read()
old="  if (current != null) {\n    final ok = await showDialog<bool>("
assert old in s, 'نمطُ ⑥ لم يطابق'
s=s.replace(old,"  if (false) {\n    final ok = await showDialog<bool>(",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "if (false) {" "$M"
check "⑥ استبدالٌ بلا تأكيد ⇒ بطاقةُ المريض المطبوعةُ تُبطل بلا علمِه"
cp /tmp/m.bak "$M"

# ⑦ 🔴 كتابةٌ قبل التأكيد ⇒ التأكيدُ زينةٌ لا حماية
cp "$M" /tmp/m.bak
python3 - <<'PY'
p='lib/features/patients/file_code_manual.dart'
s=open(p,encoding='utf-8').read()
old="    if (ok != true || !context.mounted) return;"
assert old in s, 'نمطُ ⑦ لم يطابق'
s=s.replace(old,"    repos.patients.setFileCodeManually(patientId, code);\n"
                "    if (ok != true || !context.mounted) return;",1)
open(p,'w',encoding='utf-8').write(s)
PY
check "⑦ يُكتب ثمّ يُسأل ⇒ «تراجع» لا يتراجع عن شيء"
cp /tmp/m.bak "$M"

# ⑧ 🔴 نزعُ حارسِ وضعِ القراءة ⇒ يكتب ثمّ يعتذر
cp "$M" /tmp/m.bak
python3 - <<'PY'
p='lib/features/patients/file_code_manual.dart'
s=open(p,encoding='utf-8').read()
old="  if (blockedByReadOnly(context, ref)) return;"
assert old in s, 'نمطُ ⑧ لم يطابق'
s=s.replace(old,"  // NEGWITNESS",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "// NEGWITNESS" "$M"
check "⑧ لا حارسَ لوضع القراءة قبل الكتابة (مصدراً وسلوكاً)"
cp /tmp/m.bak "$M"

# ⑨ 🔴 نزعُ تنبيهِ التكرارِ من البطاقة ⇒ المالكُ يغيّر رقماً وهو أعمى
cp "$M" /tmp/m.bak
python3 - <<'PY'
p='lib/features/patients/file_code_manual.dart'
s=open(p,encoding='utf-8').read()
old="            if (others.isNotEmpty)"
assert old in s, 'نمطُ ⑨ لم يطابق'
s=s.replace(old,"            if (false)",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "if (false)" "$M"
check "⑨ لا تنبيهَ تكرارٍ في البطاقة ⇒ لا يعرف أنّ رقمَه مشترك"
cp /tmp/m.bak "$M"

# ⑩ 🔴 نزعُ الربطِ من ترويسةِ الملفّ ⇒ ميزةٌ مبنيّةٌ لا يراها أحد
cp "$P" /tmp/p.bak
python3 - <<'PY'
p='lib/features/patients/patient_profile_screen.dart'
s=open(p,encoding='utf-8').read()
old="  void _editFileCodeManually() {\n    showManualFileCodeSheet("
assert old in s, 'نمطُ ⑩ لم يطابق'
s=s.replace(old,"  void _editFileCodeManually() {\n    _negWitness10(",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "_negWitness10(" "$P"
check "⑩ الترويسةُ لا تنادي البطاقةَ ⇒ لا مسلكَ إليها على أيِّ منصّة"
cp /tmp/p.bak "$P"

# ⑪ 🔴 نزعُ اللوحةِ من الإعدادات ⇒ لا مكانَ يرى فيه التكرار
cp "$S" /tmp/s.bak
python3 - <<'PY'
p='lib/features/settings/settings_screen.dart'
s=open(p,encoding='utf-8').read()
old="      id: 'filecodes',"
assert old in s, 'نمطُ ⑪ لم يطابق'
s=s.replace(old,"      id: 'filecodes_off',",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "filecodes_off" "$S"
check "⑪ اللوحةُ غيرُ مركَّبةٍ في الإعدادات ⇒ التنبيهُ لا يُرى"
cp /tmp/s.bak "$S"

# ⑫ 🔴 نزعُ جملةِ الطمأنةِ ⇒ المالكُ يرى تعارضاً ويظنّ حسابَه اختلط
cp "$D" /tmp/d.bak
python3 - <<'PY'
p='lib/features/patients/file_code_duplicates.dart'
s=open(p,encoding='utf-8').read()
old="'لم يُدمج شيء ولن يُدمج تلقائياً. افتح أحد الملفين وغيّر رقمه '"
assert old in s, 'نمطُ ⑫ لم يطابق'
s=s.replace(old,"'حالة تحتاج مراجعة. افتح أحد الملفين وغيّر رقمه '",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "حالة تحتاج مراجعة" "$D"
check "⑫ لا طمأنةَ «لا يُدمج شيء» ⇒ قلقٌ على المالِ بلا سبب"
cp /tmp/d.bak "$D"

# ⑬ 🔴 نقلُ الكشفِ إلى build ⇒ مسحُ 1500 صفٍّ مع كلِّ إطار
cp "$D" /tmp/d.bak
python3 - <<'PY'
p='lib/features/patients/file_code_duplicates.dart'
s=open(p,encoding='utf-8').read()
old="    final t = TextStyle(fontSize: 12.5, height: 1.7, color: BrandColors.ink);"
assert old in s, 'نمطُ ⑬ لم يطابق'
s=s.replace(old, old+"\n    final _ = duplicateFileCodes();",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "final _ = duplicateFileCodes()" "$D"
check "⑬ الكشفُ داخلَ build ⇒ شاشةُ الإعدادات تتلجلج عند المالك"
cp /tmp/d.bak "$D"

# ⑭ 🔴 خلطُ الطباعةِ بالتعديل في لمسةٍ واحدة ⇒ فعلٌ خطيرٌ يقع سهواً
cp "$P" /tmp/p.bak
python3 - <<'PY'
p='lib/features/patients/patient_profile_screen.dart'
s=open(p,encoding='utf-8').read()
old="              key: const Key('pp-file-code-manual'),\n              onTap: _editFileCodeManually,"
assert old in s, 'نمطُ ⑭ لم يطابق'
s=s.replace(old,"              key: const Key('pp-file-code-manual-x'),\n              onTap: _editFileCodeManually,",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "pp-file-code-manual-x" "$P"
check "⑭ مفتاحُ الزرِّ تغيّر ⇒ الحارسُ يمسك انزلاقَ الربط"
cp /tmp/p.bak "$P"

echo "── الحاصل: $PASS سقطت كما يجب · $FAIL لم تسقط ──"
[ "$FAIL" -eq 0 ] || exit 1
