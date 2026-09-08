#!/usr/bin/env bash
# م392 — شواهدُ سالبة. 🔴 شاهدٌ لا يسقط = ادّعاءٌ خاطئ.
set -u
cd /agent/workspace/repo
T=test/m392_ui_polish_test.dart
T1=test/m391_suggestion_code_test.dart
PASS=0; FAIL=0
runcheck() {
  if flutter test --no-pub "$1" >/tmp/w392.log 2>&1; then
    echo "  ❌ لم يسقط — $2  🔴 ادّعاءٌ خاطئ"; FAIL=$((FAIL+1))
  else echo "  ✅ سقط كما يجب — $2"; PASS=$((PASS+1)); fi
}
need() { grep -q "$1" "$2" || { echo "  🔴 نمطٌ لم يطابق في $2"; FAIL=$((FAIL+1)); }; }
A=lib/features/records/add_record_screen.dart
L=lib/features/patients/patients_logic.dart
R=lib/data/repositories/patients_repository.dart
TB=lib/features/patients/patients_tab.dart
SH_=lib/features/shell/app_shell.dart
echo "══ شواهدُ م392 السالبة ══"

# ① 🔴 عودةُ الشرحِ تحت العنوان
cp "$A" /tmp/a.bak
python3 - <<'PY'
p='lib/features/records/add_record_screen.dart'
s=open(p,encoding='utf-8').read()
old="                widget.editEntry != null ? 'تعديل زيارة' : 'زيارة جديدة',"
assert old in s, 'n1'
s=s.replace(old, old + "\n                // ignore: dead_code\n                semanticsLabel: 'كل خيارات الإدخال — تُحفظ فوراً',",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "كل خيارات الإدخال" "$A"
runcheck "$T" "① الشرحُ تحت العنوان يعود ⇒ سطرٌ طلب المالكُ حذفَه"
cp /tmp/a.bak "$A"

# ② 🔴 المربّعُ يخرج من الترويسة
cp "$A" /tmp/a.bak
python3 - <<'PY'
p='lib/features/records/add_record_screen.dart'
s=open(p,encoding='utf-8').read()
i=s.index("              if (widget.editEntry == null)\n                Expanded(\n                  child: Padding(")
j=s.index("              else\n                const Spacer(),", i)
s=s[:i]+"              if (false)\n                const SizedBox.shrink()\n"+s[j:]
open(p,'w',encoding='utf-8').write(s)
PY
runcheck "$T" "② المربّعُ ليس في الترويسة ⇒ لم يُنقل حيث طلب"
cp /tmp/a.bak "$A"

# ③ 🔴 مربّعان في الورقة المضغوطة (المفتاحُ نفسُه مرّتين)
cp "$A" /tmp/a.bak
python3 - <<'PY'
p='lib/features/records/add_record_screen.dart'
s=open(p,encoding='utf-8').read()
old="              if (!widget.compact && widget.editEntry == null) ...["
assert old in s, 'n3'
s=s.replace(old,"              if (widget.editEntry == null) ...[",1)
open(p,'w',encoding='utf-8').write(s)
PY
runcheck "$T1" "③ مربّعان بنفس المفتاح في شاشةٍ واحدة"
cp /tmp/a.bak "$A"

# ④ 🔴 رقمُ الهاتف يُقرأ رقمَ ملفّ ⇒ ضجيجٌ في أكثرِ مسارٍ يومي
cp "$L" /tmp/l.bak
python3 - <<'PY'
p='lib/features/patients/patients_logic.dart'
s=open(p,encoding='utf-8').read()
old="      if (i == 0 && c == 0x30) return false;"
assert old in s, 'n4'
s=s.replace(old,"      // NEGWITNESS4",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "// NEGWITNESS4" "$L"
runcheck "$T" "④ «09…» يُقرأ بدايةَ رقمِ ملفّ ⇒ اقتراحاتٌ خاطئةٌ لكلِّ هاتف"
cp /tmp/l.bak "$L"

# ⑤ 🔴🔴 توحيدُ المكرَّرات ⇒ يُفتح ملفٌّ ويُظنّ الوحيد
cp "$L" /tmp/l.bak
python3 - <<'PY'
p='lib/features/patients/patients_logic.dart'
s=open(p,encoding='utf-8').read()
old="      final key = '${a.name}|${a.identity}|${a.clinic}';"
assert old in s, 'n5'
s=s.replace(old,"      final key = 'ONE';",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "final key = 'ONE';" "$L"
runcheck "$T" "⑤ المكرَّرُ يُوحَّد ⇒ يُفتح ملفٌّ ويُظنّ الوحيد"
cp /tmp/l.bak "$L"

# ⑥ 🔴 البادئةُ الفارغةُ تُرجع كلَّ الملفات
cp "$R" /tmp/r.bak
python3 - <<'PY'
p='lib/data/repositories/patients_repository.dart'
s=open(p,encoding='utf-8').read()
old="    if (pfx.isEmpty) return const [];"
assert old in s, 'n6'
s=s.replace(old,"    // NEGWITNESS6",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "// NEGWITNESS6" "$R"
runcheck "$T" "⑥ بادئةٌ فارغةٌ ⇒ قائمةٌ بكلِّ المرضى على محرفٍ يُمحى"
cp /tmp/r.bak "$R"

# ⑦ 🔴 المحذوفون في اقتراحات الرقم
cp "$R" /tmp/r.bak
python3 - <<'PY'
p='lib/data/repositories/patients_repository.dart'
s=open(p,encoding='utf-8').read()
i=s.index('List<Row> byFileCodePrefix(')
old="AND _deleted = 0$ownerSql "
j=s.index(old, i)
s=s[:j]+"AND 1=1$ownerSql "+s[j+len(old):]
open(p,'w',encoding='utf-8').write(s)
PY
need "AND 1=1\$ownerSql " "$R"
runcheck "$T" "⑦ محذوفٌ يظهر في اقتراحات الرقم ⇒ يُفتح ملفٌّ حُذف"
cp /tmp/r.bak "$R"

# ⑧ 🔴 نزعُ الاقتراحات من الشاشة ⇒ منطقٌ لا يبلغه المستخدم
cp "$TB" /tmp/t.bak
python3 - <<'PY'
p='lib/features/patients/patients_tab.dart'
s=open(p,encoding='utf-8').read()
old="    final codeResults = (!phoneMode && looksLikeFileCodePrefix(query))"
assert old in s, 'n8'
s=s.replace(old,"    final codeResults = (false)",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "final codeResults = (false)" "$TB"
runcheck "$T" "⑧ الاقتراحاتُ غيرُ مركَّبةٍ في الشاشة ⇒ ميزةٌ لا تُرى"
cp /tmp/t.bak "$TB"

# ⑨ 🔴 عودةُ `IconButton` ⇒ رمزٌ صغيرٌ في مربّعٍ أوسع (بلاغُ المالك)
#
#  🔴 تصحيحُ شاهدٍ منّي: أدخلتُ **تعليقاً** أوّلاً ولم يسقط شيء — لأنّ
#  `liveCode` **تنزع التعليقات** قبل الفحص (وهو صحيحٌ ومقصود). ⇒ يُغيَّر
#  البناءُ نفسُه لا تعليقٌ حوله.
cp "$TB" /tmp/t.bak
python3 - <<'PY'
p='lib/features/patients/patients_tab.dart'
s=open(p,encoding='utf-8').read()
old="            child: InkWell(\n              key: const Key('scan-file-code'),\n              borderRadius: BorderRadius.circular(10),"
assert old in s, 'n9'
s=s.replace(old,"            child: InkWell(\n              key: const Key('scan-file-code'),\n              customBorder: const CircleBorder(),",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "customBorder: const CircleBorder()" "$TB"
runcheck "$T" "⑨ بنيةُ زرِّ QR تختلف عن زرِّ الفلتر"
cp /tmp/t.bak "$TB"

# ⑩ 🔴 مغادرةُ التبويب لا تمسح البحث
cp "$SH_" /tmp/s.bak
python3 - <<'PY'
p='lib/features/shell/app_shell.dart'
s=open(p,encoding='utf-8').read()
old="                    ref.read(patientSearchProvider.notifier).state = '';"
assert old in s, 'n10'
s=s.replace(old,"                    // NEGWITNESS10",1)
open(p,'w',encoding='utf-8').write(s)
PY
need "// NEGWITNESS10" "$SH_"
runcheck "$T" "⑩ البحثُ يبقى بعد مغادرة التبويب"
cp /tmp/s.bak "$SH_"

echo "── الحاصل: $PASS سقطت كما يجب · $FAIL لم تسقط ──"
[ "$FAIL" -eq 0 ] || exit 1
