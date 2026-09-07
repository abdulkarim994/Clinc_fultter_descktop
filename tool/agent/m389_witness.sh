#!/usr/bin/env bash
# م389 — الشواهدُ السالبة: نُسقط كلَّ حراسةٍ عمداً ونتأكّد أنّ الاختبارَ يسقط.
# 🔴 شاهدٌ لا يسقط = ادّعاءٌ خاطئٌ لا اختبارٌ ناجح.
set -u
cd /agent/workspace/repo
T=test/m389_merge_test.dart
TA=test/m389_revive_test.dart
TP=test/finance/m389_merge_parity_test.dart
T8=test/m388_manual_code_test.dart
PASS=0; FAIL=0

runcheck() { # $1=ملفُّ الاختبار $2=الوصف
  if flutter test --no-pub "$1" >/tmp/w389.log 2>&1; then
    echo "  ❌ لم يسقط — $2  🔴 ادّعاءٌ خاطئ"; FAIL=$((FAIL+1))
  else
    echo "  ✅ سقط كما يجب — $2"; PASS=$((PASS+1))
  fi
}
need() { grep -q "$1" "$2" || { echo "  🔴 نمطٌ لم يطابق في $2 — أصلحِ السكربت"; FAIL=$((FAIL+1)); }; }

B=lib/data/repositories/base_repository.dart
M=lib/features/patients/patient_merge.dart
U=lib/features/patients/patient_merge_ui.dart
D=lib/features/patients/file_code_duplicates.dart

echo "══ شواهدُ م389 السالبة ══"

# ══════════════════════ أ — عطبُ الشبح ══════════════════════
# ① 🔴 نزعُ الإحياء ⇒ يعود العطبُ الذي بلّغ عنه المالك
cp "$B" /tmp/b.bak
python3 - <<'PY'
p='lib/data/repositories/base_repository.dart'
s=open(p,encoding='utf-8').read()
old="        stamped['_deleted'] = 0;"
assert old in s, 'نمطُ ① لم يطابق'
s=s.replace(old,"        stamped['_mod'] = stamped['_mod'];",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "stamped\['_mod'\] = stamped\['_mod'\]" "$B"
runcheck "$TA" "① لا إحياءَ ⇒ ملفٌّ أُعيد إدخالُه يبقى شبحاً (بلاغُ المالك)"
runcheck "$T8" "①/ب ونفسُ النزعِ يُسقط حارسَ رقمِ الملفِّ في م388"
cp /tmp/b.bak "$B"

# ② 🔴 نزعُ شرطِ «الحمولةُ لا تطلب الحذف» ⇒ لا يثبت حذفٌ أبداً
#
#  🔴 تصحيحُ ادّعاءٍ منّي: أسقطتُ شرطَ شاهدِ القبرِ وحدَه (`if (true)`) ولم
#  يسقط شيء — لأنّ وضعَ `_deleted = 0` على صفٍّ **حيٍّ** لا أثرَ له. والحالةُ
#  التي فيها أثرٌ حقيقيٌّ هي حمولةٌ **تطلب الحذفَ صريحاً**.
cp "$B" /tmp/b.bak
python3 - <<'PY'
p='lib/data/repositories/base_repository.dart'
s=open(p,encoding='utf-8').read()
old="      if (!asksDelete &&"
assert old in s, 'namat2'
s=s.replace(old,"      if (!false &&",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "if (!false &&" "$B"
runcheck "$TA" "② طلبُ حذفٍ صريحٌ يُدهس بالإحياء ⇒ لا يثبت حذفٌ أبداً"
cp /tmp/b.bak "$B"

# ══════════════════════ ب — الدمج ══════════════════════
# ③ 🔴 قبولُ رقمٍ من خارج الملفَّين ⇒ تخطّي كلِّ حرّاسِ م388
cp "$M" /tmp/m.bak
python3 - <<'PY'
p='lib/features/patients/patient_merge.dart'
s=open(p,encoding='utf-8').read()
old="  if (kept.isNotEmpty && kept != codeA && kept != codeB) {"
assert old in s, 'نمطُ ③ لم يطابق'
s=s.replace(old,"  if (false) {",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "if (false) {" "$M"
runcheck "$T" "③ رقمٌ من خارج الملفَّين يُقبل ⇒ يُسلب رقمُ مريضٍ ثالث"
cp /tmp/m.bak "$M"

# ④ 🔴🔴 نزعُ إصلاحِ الإعدادات ⇒ **تُمحى البطاقةُ الطبيةُ للملفِّ الباقي**
cp "$M" /tmp/m.bak
python3 - <<'PY'
p='lib/features/patients/patient_merge.dart'
s=open(p,encoding='utf-8').read()
old="    _restoreConfigAfterMerge(repos, from: a, into: b, slices: slices);"
assert old in s, 'نمطُ ④ لم يطابق'
s=s.replace(old,"    // NEGWITNESS4",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "// NEGWITNESS4" "$M"
runcheck "$T" "④ بطاقةُ الملفِّ الباقي الطبيّةُ تُدهس بالدمج (عطبٌ حقيقيٌّ في clinicScopedRename)"
cp /tmp/m.bak "$M"

# ⑤ 🔴🔴 اللقطةُ بالتطبيعِ وحدَه ⇒ الفكُّ ينقل صفوفَ الملفِّ الباقي
cp "$M" /tmp/m.bak
python3 - <<'PY'
p='lib/features/patients/patient_merge.dart'
s=open(p,encoding='utf-8').read()
old="        .where((r) => _belongsToFrom(r, kFrom, b))"
assert old in s, 'نمطُ ⑤ لم يطابق'
s=s.replace(old,"        .where((r) => _rowIsFor(r, kFrom))",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "where((r) => _rowIsFor(r, kFrom))" "$M"
runcheck "$T" "⑤ اللقطةُ تضمّ صفوفَ الباقي (ي/ى) ⇒ الفكُّ يُفسد حسابَ مريضٍ لم يُدمج"
runcheck "$TP" "⑤/ب ونفسُه يُسقط شاهدَ التكافؤ الماليِّ على ٦٠٠٠ صفّ"
cp /tmp/m.bak "$M"

# ⑥ 🔴 رفضُ ملفَّين يفترقان بـ«ي/ى» ⇒ أشهرُ حالةِ دمجٍ تُمنع
cp "$M" /tmp/m.bak
python3 - <<'PY'
p='lib/features/patients/patient_merge.dart'
s=open(p,encoding='utf-8').read()
old="  if (a.isEmpty || b.isEmpty || a == b) {"
assert old in s, 'نمطُ ⑥ لم يطابق'
s=s.replace(old,"  if (a.isEmpty || b.isEmpty || _nameKey(a) == _nameKey(b)) {",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "_nameKey(a) == _nameKey(b)" "$M"
runcheck "$T" "⑥ «المرزوقي» و«المرزوقى» يُرفضان بحجّةِ «الملفان واحد»"
cp /tmp/m.bak "$M"

# ⑦ 🔴 دهسُ اسمِ المريضِ فوق عنوانِ صورةِ الأشعّة
cp "$M" /tmp/m.bak
python3 - <<'PY'
p='lib/features/patients/patient_merge.dart'
s=open(p,encoding='utf-8').read()
old="  (entity: 'xrays', nameIsPatient: false),"
assert old in s, 'نمطُ ⑦ لم يطابق'
s=s.replace(old,"  (entity: 'xrays', nameIsPatient: true),",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "(entity: 'xrays', nameIsPatient: true)" "$M"
runcheck "$T" "⑦ عنوانُ صورةِ الأشعّةِ يُدهس باسمِ المريض (م355)"
cp /tmp/m.bak "$M"

# ⑧ 🔴 اللقطةُ بعد الكتابةِ ⇒ تحفظ ما بعد الدمج فلا يُفكّ
cp "$M" /tmp/m.bak
python3 - <<'PY'
p='lib/features/patients/patient_merge.dart'
s=open(p,encoding='utf-8').read()
old="""  final rows = ids.values.fold<int>(0, (s, l) => s + l.length);"""
assert old in s, 'نمطُ ⑧ لم يطابق'
s=s.replace(old, old + "\n  repos.patients.updateLocal(a, {'file_code': ''}); // NEGW8",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "// NEGW8" "$M"
runcheck "$T" "⑧ كتابةٌ قبل تمامِ اللقطة ⇒ رقمُ الذاهبِ لا يعود بالفكّ"
cp /tmp/m.bak "$M"

# ⑨ 🔴 سجلُّ الدمجِ قبل تمامِه ⇒ سجلٌّ لعمليّةٍ صُدّت
cp "$M" /tmp/m.bak
python3 - <<'PY'
p='lib/features/patients/patient_merge.dart'
s=open(p,encoding='utf-8').read()
ins = """    repos.db.execute(
      'INSERT OR REPLACE INTO merge_log'
      '(id, created_at, from_name, into_name, kept_code, payload, undone) '
      "VALUES (?, datetime('now'), ?, ?, ?, ?, 0)",
      [mergeId, a, b, kept, payload],
    );"""
assert ins in s, 'نمطُ ⑨ لم يطابق'
s = s.replace(ins, "", 1)
anchor = "    repos.patients.updateLocal(a, {'file_code': ''});"
s = s.replace(anchor, ins + "\n" + anchor, 1)
open(p,'w',encoding='utf-8').write(s)
PY
runcheck "$T" "⑨ يُسجَّل الدمجُ قبل تمامِه ⇒ سجلٌّ لعمليّةٍ لم تحدث (وضعُ القراءة)"
cp /tmp/m.bak "$M"

# ══════════════════════ ج — الفكّ ══════════════════════
# ⑩ 🔴 الفكُّ يُعيد الرقمَ الخطأ ⇒ بطاقةٌ لا تفتح شيئاً
cp "$M" /tmp/m.bak
python3 - <<'PY'
p='lib/features/patients/patient_merge.dart'
s=open(p,encoding='utf-8').read()
old="    revived['file_code'] = '${snap['fromCode'] ?? ''}';"
assert old in s, 'نمطُ ⑩ لم يطابق'
s=s.replace(old,"    revived['file_code'] = '';",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "revived\['file_code'\] = ''" "$M"
runcheck "$T" "⑩ الفكُّ لا يُعيد رقمَ الملفِّ ⇒ بطاقةٌ مطبوعةٌ تصير ورقة"
cp /tmp/m.bak "$M"

# ⑪ 🔴🔴 الفكُّ يخترع صفّاً حُذف بعد الدمج
cp "$M" /tmp/m.bak
python3 - <<'PY'
p='lib/features/patients/patient_merge.dart'
s=open(p,encoding='utf-8').read()
old="        if (cur == null) continue; // حُذف بعد الدمج — لا يُخترع"
assert old in s, 'نمطُ ⑪ لم يطابق'
s=s.replace(old,"        if (cur == null) { repo.upsertLocal({'id': id, 'name': from}); continue; }",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "repo.upsertLocal({'id': id, 'name': from})" "$M"
runcheck "$T" "⑪ الفكُّ يخترع صفّاً حُذف ⇒ سجلٌّ بلا مبلغٍ يظهر في حسابِ مريض"
cp /tmp/m.bak "$M"

# ⑫ 🔴 الفكُّ يمرّ مرّتين ⇒ يكرّر أثرَه
cp "$M" /tmp/m.bak
python3 - <<'PY'
p='lib/features/patients/patient_merge.dart'
s=open(p,encoding='utf-8').read()
old="""  if ('${row['undone'] ?? 0}' == '1') {
    return (outcome: UnmergeOutcome.alreadyUndone, rows: 0);
  }"""
assert old in s, 'نمطُ ⑫ لم يطابق'
s=s.replace(old,"  // NEGWITNESS12",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "// NEGWITNESS12" "$M"
runcheck "$T" "⑫ لا حارسَ لفكٍّ مكرَّر ⇒ يُنفَّذ الفكُّ على حالةٍ مفكوكة"
cp /tmp/m.bak "$M"

# ══════════════════════ د — الواجهة ══════════════════════
# ⑬ 🔴 نزعُ زرِّ الدمجِ من اللوحة ⇒ ميزةٌ مبنيّةٌ لا يراها أحد
cp "$D" /tmp/d.bak
python3 - <<'PY'
p='lib/features/patients/file_code_duplicates.dart'
s=open(p,encoding='utf-8').read()
old="                          onPressed: () => showMergeSheet("
assert old in s, 'نمطُ ⑬ لم يطابق'
s=s.replace(old,"                          onPressed: () => _negWitness13(",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "_negWitness13(" "$D"
runcheck "$T" "⑬ اللوحةُ لا تنادي بطاقةَ الدمج ⇒ لا مسلكَ على أيِّ منصّة"
cp /tmp/d.bak "$D"

# ⑭ 🔴 عرضُ زرِّ الدمجِ لثلاثةِ ملفّاتٍ ⇒ تخمينٌ على بياناتِ مريض
cp "$D" /tmp/d.bak
python3 - <<'PY'
p='lib/features/patients/file_code_duplicates.dart'
s=open(p,encoding='utf-8').read()
old="                    if (e.value.length == 2 &&"
assert old in s, 'نمطُ ⑭ لم يطابق'
s=s.replace(old,"                    if (e.value.length >= 2 &&",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "if (e.value.length >= 2 &&" "$D"
runcheck "$T" "⑭ زرُّ دمجٍ لثلاثةِ ملفّاتٍ ⇒ يُدمج ملفٌّ لم يُقصد"
cp /tmp/d.bak "$D"

# ⑮ 🔴 نزعُ مسلكِ الفكِّ من اللوحة ⇒ الدمجُ فعلٌ لا رجعةَ فيه عملياً
cp "$D" /tmp/d.bak
python3 - <<'PY'
p='lib/features/patients/file_code_duplicates.dart'
s=open(p,encoding='utf-8').read()
old="          if (_merges.isNotEmpty) ...["
assert old in s, 'نمطُ ⑮ لم يطابق'
s=s.replace(old,"          if (false) ...[",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "if (false) ...\[" "$D"
runcheck "$T" "⑮ لا مسلكَ للفكِّ ⇒ الدمجُ بلا رجعةٍ عملياً"
cp /tmp/d.bak "$D"

# ⑯ 🔴 عرضُ زرِّ الدمجِ لسميَّين ⇒ الوجهةُ تُختار بالحظّ
#
#  🔴 تصحيحُ ادّعاءٍ منّي: أسقطتُ نزعَ لصيقةِ الهاتف (`_plainName`) أوّلاً ولم
#  يسقط شيء — لأنّ اللصيقةَ لا تظهر إلا للسميَّين، وتلك الحالةُ لم تكن
#  مُختبَرةً أصلاً. والقياسُ أظهر أنّ العلاجَ أعمقُ من نزعِ لصيقة: الدمجُ
#  يعمل بالاسم فلا يفرّق سميَّين ⇒ **يُحجب الزرُّ ويُقال ما العمل**.
cp "$D" /tmp/d.bak
python3 - <<'PY'
p='lib/features/patients/file_code_duplicates.dart'
s=open(p,encoding='utf-8').read()
old="                    if (e.value.length == 2 &&"
assert old in s, 'namat16'
s=s.replace(old,"                    if (e.value.length == 2 ||",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "if (e.value.length == 2 ||" "$D"
runcheck "$T" "⑯ زرُّ دمجٍ لسميَّين ⇒ الوجهةُ تُختار بالحظّ"
cp /tmp/d.bak "$D"

# ⑰ 🔴 نزعُ حارسِ وضعِ القراءة من واجهةِ الدمج
cp "$U" /tmp/u.bak
python3 - <<'PY'
p='lib/features/patients/patient_merge_ui.dart'
s=open(p,encoding='utf-8').read()
old="  if (blockedByReadOnly(context, ref)) return;\n  final repos = ref.read(reposProvider);"
assert old in s, 'نمطُ ⑰ لم يطابق'
s=s.replace(old,"  // NEGWITNESS17\n  final repos = ref.read(reposProvider);",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "// NEGWITNESS17" "$U"
runcheck "$T" "⑰ لا حارسَ لوضع القراءة قبل بطاقةِ الدمج"
cp /tmp/u.bak "$U"

echo "── الحاصل: $PASS سقطت كما يجب · $FAIL لم تسقط ──"
[ "$FAIL" -eq 0 ] || exit 1
