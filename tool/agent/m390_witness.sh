#!/usr/bin/env bash
# م390 — الشواهدُ السالبة: نُسقط كلَّ إصلاحٍ عمداً ونتأكّد أنّ الاختبارَ يسقط.
# 🔴 شاهدٌ لا يسقط = ادّعاءٌ خاطئٌ لا اختبارٌ ناجح.
set -u
cd /agent/workspace/repo
T=test/m390_code_on_add_test.dart
PASS=0; FAIL=0
runcheck() {
  if flutter test --no-pub "$1" >/tmp/w390.log 2>&1; then
    echo "  ❌ لم يسقط — $2  🔴 ادّعاءٌ خاطئ"; FAIL=$((FAIL+1))
  else
    echo "  ✅ سقط كما يجب — $2"; PASS=$((PASS+1))
  fi
}
need() { grep -q "$1" "$2" || { echo "  🔴 نمطٌ لم يطابق في $2 — أصلحِ السكربت"; FAIL=$((FAIL+1)); }; }

F=lib/features/patients/file_code_field.dart
P=lib/features/patients/patient_profile_screen.dart
A=lib/features/records/add_record_screen.dart
Q=lib/features/patients/quick_visit_sheet.dart
D=lib/features/patients/file_code_duplicates.dart
Rp=lib/data/repositories/patients_repository.dart

echo "══ شواهدُ م390 السالبة ══"

# ① 🔴 عودةُ القراءةِ بالاسمِ وحدَه ⇒ يختفي سطرُ الرقم (بلاغُ المالك)
cp "$F" /tmp/f.bak
python3 - <<'PY'
p='lib/features/patients/file_code_field.dart'
s=open(p,encoding='utf-8').read()
i=s.index('Map<String, Object?>? patientRowFor(')
j=s.index('/// رقمُ الملفِّ القائمُ لهذا المريض', i)
body="""Map<String, Object?>? patientRowFor(
  dynamic repos, {
  required String name,
  String phone = '',
}) {
  final n = name.trim();
  if (n.isEmpty) return null;
  final byName = repos.patients.getById(n);
  return byName is Map ? Map<String, Object?>.from(byName) : null;
}

"""
open(p,'w',encoding='utf-8').write(s[:i]+body+s[j:])
PY
need "final byName = repos.patients.getById(n);" "$F"
runcheck "$T" "① القراءةُ بالاسمِ وحدَه ⇒ ملفٌّ بهاتفٍ بلا سطرِ رقم (بلاغُ المالك)"
cp /tmp/f.bak "$F"

# ② 🔴 حجزُ الرقمِ عند العرض ⇒ أرقامٌ تتقطّع بلا سبب
cp "$F" /tmp/f.bak
python3 - <<'PY'
p='lib/features/patients/file_code_field.dart'
s=open(p,encoding='utf-8').read()
old="    return candidate.code;"
assert old in s, 'namat2'
s=s.replace(old,"    repos.patients.upsertLocal({'id': '__hold__', 'name': '__hold__',\n"
                "        'file_code': candidate.code});\n"
                "    return candidate.code;",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "__hold__" "$F"
runcheck "$T" "② الرقمُ يُحجز بمجرّد العرض ⇒ يضيع كلَّما أُغلق النموذجُ بلا حفظ"
cp /tmp/f.bak "$F"

# ③ 🔴 دهسُ رقمٍ قائمٍ بمرشَّحٍ جديد ⇒ بطاقةُ المريض تُبطل
cp "$F" /tmp/f.bak
python3 - <<'PY'
p='lib/features/patients/file_code_field.dart'
s=open(p,encoding='utf-8').read()
old="""  final existing = existingFileCodeFor(repos, name: name, phone: phone);
  if (existing != null) return existing;"""
assert old in s, 'namat3'
s=s.replace(old,"  // NEGWITNESS3",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "// NEGWITNESS3" "$F"
runcheck "$T" "③ مَن له رقمٌ يُعرض له مرشَّحٌ جديد ⇒ رقمُه يُستبدل بلا علمِه"
cp /tmp/f.bak "$F"

# ④ 🔴 استبدالُ رقمٍ **كتبه بيده** في صمت ⇒ يظنّ أنّ رقمَه ثبت
cp "$F" /tmp/f.bak
python3 - <<'PY'
p='lib/features/patients/file_code_field.dart'
s=open(p,encoding='utf-8').read()
old="  if (out == SetFileCodeOutcome.taken && !edited) {"
assert old in s, 'namat4'
s=s.replace(old,"  if (out == SetFileCodeOutcome.taken) {",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "if (out == SetFileCodeOutcome.taken) {" "$F"
runcheck "$T" "④ رقمٌ كتبه بيده يُبدَّل صمتاً ⇒ بطاقةٌ مطبوعةٌ لا تفتح شيئاً"
cp /tmp/f.bak "$F"

# ⑤ 🔴 كتابةُ رقمٍ مأخوذٍ فوق ملفٍّ آخر
cp "$Rp" /tmp/r.bak
python3 - <<'PY'
p='lib/data/repositories/patients_repository.dart'
s=open(p,encoding='utf-8').read()
old="      if (!onlySelf) return SetFileCodeOutcome.taken;"
assert old in s, 'namat5'
s=s.replace(old,"      if (false) return SetFileCodeOutcome.taken;",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "if (false) return SetFileCodeOutcome.taken" "$Rp"
runcheck "$T" "⑤ رقمٌ مأخوذٌ يُكتب من نموذج الإضافة ⇒ رقمٌ يفتح ملفَّين"
cp /tmp/r.bak "$Rp"

# ⑥ 🔴 عودةُ رسالةِ «لا شيء ينتظر» على المنع (تناقضُ الصورة)
cp "$D" /tmp/d.bak
python3 - <<'PY'
p='lib/features/patients/file_code_duplicates.dart'
s=open(p,encoding='utf-8').read()
i=s.index('String sweepMessage(FileCodeSweep out, {required int remaining}) {')
j=s.index('/// لوحةُ أرقام الملفّات', i)
body=("String sweepMessage(FileCodeSweep out, {required int remaining}) {\n"
      "  return out.granted == 0\n"
      "      ? 'كل الملفات لها أرقام — لا شيء ينتظر'\n"
      "      : 'مُنح رقم لـ${out.granted} ملفاً';\n}\n\n")
open(p,'w',encoding='utf-8').write(s[:i]+body+s[j:])
PY
need "كل الملفات لها أرقام — لا شيء ينتظر" "$D"
runcheck "$T" "⑥ «مُنع» يُقال «لا شيء ينتظر» ⇒ الشاشةُ تناقض عدّادَها"
cp /tmp/d.bak "$D"

# ⑦ 🔴 الحصيلةُ تبتلع وضعَ القراءة
cp "$Rp" /tmp/r.bak
python3 - <<'PY'
p='lib/data/repositories/patients_repository.dart'
s=open(p,encoding='utf-8').read()
old="""        return (granted: granted, blocked: pending.length - granted,
            readOnly: true);"""
assert old in s, 'namat7'
s=s.replace(old,"        return (granted: granted, blocked: 0, readOnly: false);",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "blocked: 0, readOnly: false)" "$Rp"
runcheck "$T" "⑦ وضعُ القراءة يُبتلع في الحصيلة ⇒ يُقال «تمّ» ولم يتمّ"
cp /tmp/r.bak "$Rp"

# ⑧ 🔴 والصفوفُ العصيّةُ لا تُعدّ ⇒ صفرٌ يبدو «لا شيء ينتظر»
cp "$Rp" /tmp/r.bak
python3 - <<'PY'
p='lib/data/repositories/patients_repository.dart'
s=open(p,encoding='utf-8').read()
old="        blocked++;\n        continue;"
assert old in s, 'namat8'
s=s.replace(old,"        continue; // NEGW8",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "// NEGW8" "$Rp"
runcheck "$T" "⑧ العصيُّ لا يُعدّ ⇒ صفرُ ممنوحٍ يُقرأ «تمّ»"
cp /tmp/r.bak "$Rp"

# ⑨ 🔴 عودةُ رسالةِ «مساحة الجهاز» الكاذبة
cp "$P" /tmp/p.bak
python3 - <<'PY'
p='lib/features/patients/patient_profile_screen.dart'
s=open(p,encoding='utf-8').read()
old="      _snackMsg('تعذّر حفظ رقم الملف — أعد المحاولة، وإن تكرر فأبلغ الدعم');"
assert old in s, 'namat9'
s=s.replace(old,"      _snackMsg('تعذّر حفظ رقم الملف — تحقق من مساحة الجهاز ثم أعد المحاولة');",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "تحقق من مساحة الجهاز" "$P"
runcheck "$T" "⑨ رسالةُ «تحقق من مساحة الجهاز» الكاذبةُ تعود (بلاغُ الصورة)"
cp /tmp/p.bak "$P"

# ⑩ 🔴 نزعُ المربّعِ من تخطيط الهاتف ⇒ ميزةٌ على منصّةٍ واحدة
cp "$A" /tmp/a.bak
python3 - <<'PY'
p='lib/features/records/add_record_screen.dart'
s=open(p,encoding='utf-8').read()
old="""                FileCodeBox(
                  controller: fileCodeCtl,
                  fieldKey: const Key('rec-file-code'),
                  onChanged: (_) => fileCodeEdited = true,
                ),"""
assert old in s, 'namat10'
s=s.replace(old,"                const SizedBox.shrink(),",1)
open(p,'w',encoding='utf-8').write(s)
PY
runcheck "$T" "⑩ المربّعُ ناقصٌ في تخطيطِ الهاتف ⇒ تحقّقُ م240 يسقط"
cp /tmp/a.bak "$A"

# ⑪ 🔴 نزعُ التثبيتِ بعد الحفظ في نموذج الإضافة
cp "$A" /tmp/a.bak
python3 - <<'PY'
p='lib/features/records/add_record_screen.dart'
s=open(p,encoding='utf-8').read()
old="      final codeOut = applyFileCodeAfterSave("
assert old in s, 'namat11'
s=s.replace(old,"      final codeOut = _negWitness11(",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "_negWitness11(" "$A"
runcheck "$T" "⑪ لا تثبيتَ للرقمِ بعد الحفظ ⇒ المربّعُ زينةٌ لا أثرَ له"
cp /tmp/a.bak "$A"

# ⑫ 🔴 ومثلُه في الزيارة السريعة
cp "$Q" /tmp/q.bak
python3 - <<'PY'
p='lib/features/patients/quick_visit_sheet.dart'
s=open(p,encoding='utf-8').read()
old="    final codeOut = applyFileCodeAfterSave("
assert old in s, 'namat12'
s=s.replace(old,"    final codeOut = _negWitness12(",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "_negWitness12(" "$Q"
runcheck "$T" "⑫ الزيارةُ السريعةُ بلا تثبيتٍ للرقم"
cp /tmp/q.bak "$Q"

# ⑬ 🔴 التثبيتُ **قبل** الحفظ ⇒ رقمٌ لزيارةٍ قد لا تُحفظ
cp "$Q" /tmp/q.bak
python3 - <<'PY'
p='lib/features/patients/quick_visit_sheet.dart'
s=open(p,encoding='utf-8').read()
i=s.index('    final codeOut = applyFileCodeAfterSave(')
j=s.index('    );', i)+len('    );\n')
block=s[i:j]
s=s[:i]+s[j:]
anchor="    final ip = isProsthetic(service);"
assert anchor in s, 'namat13'
s=s.replace(anchor, block+anchor,1)
open(p,'w',encoding='utf-8').write(s)
PY
runcheck "$T" "⑬ يُثبَّت الرقمُ قبل حفظِ الزيارة ⇒ رقمٌ لزيارةٍ لم تُحفظ"
cp /tmp/q.bak "$Q"

# ⑭ 🔴 عرضُ المربّعِ عند تعديلِ سجلٍّ قائم
cp "$A" /tmp/a.bak
python3 - <<'PY'
p='lib/features/records/add_record_screen.dart'
s=open(p,encoding='utf-8').read()
old="if (widget.editEntry == null) ...["
assert old in s, 'namat14'
s=s.replace(old,"if (true) ...[")
open(p,'w',encoding='utf-8').write(s)
PY
need "if (true) ...\[" "$A"
runcheck "$T" "⑭ المربّعُ يظهر عند تعديلِ سجلٍّ ⇒ يوهم بترقيمٍ جديد"
cp /tmp/a.bak "$A"

echo "── الحاصل: $PASS سقطت كما يجب · $FAIL لم تسقط ──"
[ "$FAIL" -eq 0 ] || exit 1
