#!/usr/bin/env bash
# م384 — الشواهدُ السالبة: نُسقط كلَّ إصلاحٍ عمداً ونتأكّد أنّ الاختبارَ يسقط.
# شاهدٌ لا يسقط = ادّعاءٌ خاطئٌ لا اختبارٌ ناجح.
set -u
cd /agent/workspace/repo
T=test/m384_auto_file_code_test.dart
PASS=0; FAIL=0

run() { flutter test --no-pub "$T" >/tmp/w.log 2>&1; }

check() { # اسمُ الشاهد
  if run; then
    echo "  ❌ لم يسقط — $1  🔴 ادّعاءٌ خاطئ"
    FAIL=$((FAIL+1))
  else
    echo "  ✅ سقط كما يجب — $1"
    PASS=$((PASS+1))
  fi
}

echo "══ شواهدُ م384 السالبة ══"

# ① نزعُ ربطِ الاكتساح من بوابة الإقلاع
cp lib/features/auth/post_login_gate.dart /tmp/g.bak
sed -i 's/^    _sweepFileCodes();/    \/\/ NEGWITNESS/' lib/features/auth/post_login_gate.dart
check "① الاكتساحُ غيرُ مربوطٍ بالإقلاع ⇒ الميزةُ بزرٍّ لا تلقائية"
cp /tmp/g.bak lib/features/auth/post_login_gate.dart

# ② نزعُ جدولِ المرضى من التصدير
cp lib/features/settings/settings_actions.dart /tmp/s.bak
sed -i "s/^    'patients': repos.patients.getAll(),//" lib/features/settings/settings_actions.dart
check "② التصديرُ بلا جدولِ المرضى ⇒ الرقمُ يُفقد بالاستعادة"
cp /tmp/s.bak lib/features/settings/settings_actions.dart

# ③ نزعُ استيرادِ المرضى من الاستعادة
cp lib/features/settings/settings_actions.dart /tmp/s.bak
sed -i "s/^  importList(data\['patients'\], repos.patients.upsertLocal);//" lib/features/settings/settings_actions.dart
check "③ الاستعادةُ لا تستورد المرضى ⇒ الرقمُ يُفقد"
cp /tmp/s.bak lib/features/settings/settings_actions.dart

# ④ التسلسلُ لا يُزاد في الحلقة ⇒ رقمٌ واحدٌ للجميع
cp lib/data/repositories/patients_repository.dart /tmp/p.bak
sed -i 's/^      seq = candidate.seq;$/      \/\/ NEGWITNESS/' lib/data/repositories/patients_repository.dart
check "④ التسلسلُ ثابتٌ في الدفعة ⇒ أرقامٌ مكرَّرةٌ تفتح ملفَّ غيرِ صاحبها"
cp /tmp/p.bak lib/data/repositories/patients_repository.dart

# ⑤ الرقمُ يُدرَج عموداً محلياً ⇒ لا يغادر الجهاز
cp lib/data/db/local_tiers.dart /tmp/t.bak
sed -i "s/^  '_dirty',/  '_dirty', 'file_code',/" lib/data/db/local_tiers.dart
check "⑤ الرقمُ لا يسافر ⇒ ما يُمنح على الهاتف لا يصل الكمبيوتر"
cp /tmp/t.bak lib/data/db/local_tiers.dart

# ⑥ رفعُ حراسةِ وضعِ القراءة ⇒ استثناءٌ يمنع الدخول
cp lib/data/repositories/patients_repository.dart /tmp/p.bak
sed -i 's/^      } on SubscriptionReadOnlyException {/      } on _NeverThrown {/' lib/data/repositories/patients_repository.dart
check "⑥ استثناءُ وضعِ القراءة غيرُ ملتقَط ⇒ حجبٌ بلا مخرج"
cp /tmp/p.bak lib/data/repositories/patients_repository.dart




# ═══ المرحلةُ الثانية: شواهدُ ربطِ الواجهة ═══
T=test/m384_file_code_scan_test.dart
echo "══ شواهدُ ربطِ الواجهة ══"

# ⑦ نزعُ الربطِ من الهاتف
cp lib/features/patients/patients_tab.dart /tmp/pt.bak
sed -i 's/handleFileCodeSubmit(/_negWitness(/' lib/features/patients/patients_tab.dart
check "⑦ الهاتف بلا ربط ⇒ الرقمُ لا يفتح ملفاً"
cp /tmp/pt.bak lib/features/patients/patients_tab.dart

# ⑧ نزعُ الربطِ من المكتب
cp lib/features/desktop/screens/records_desktop.dart /tmp/rd.bak
sed -i 's/handleFileCodeSubmit(/_negWitness(/' lib/features/desktop/screens/records_desktop.dart
check "⑧ المكتبُ بلا ربط ⇒ مطلبُ المنصّتين غيرُ محقَّق"
cp /tmp/rd.bak lib/features/desktop/screens/records_desktop.dart

# ⑨ نقلُ الاستقبالِ إلى onChanged ⇒ فتحٌ متكرّر
cp lib/features/patients/patients_tab.dart /tmp/pt.bak
sed -i 's/^                onSubmitted: (v) => handleFileCodeSubmit(/                onEditingComplete: () => handleFileCodeSubmit(/' lib/features/patients/patients_tab.dart
check "⑨ الاستقبالُ ليس على onSubmitted ⇒ الملفُّ يُفتح مرّاتٍ لمسحةٍ واحدة"
cp /tmp/pt.bak lib/features/patients/patients_tab.dart

# ⑩ نزعُ حوارِ التعارض ⇒ يُحسم بلا علمِ المستخدم
cp lib/features/patients/file_code_scan.dart /tmp/fs.bak
sed -i 's/      _showConflict(context, ref, res);//' lib/features/patients/file_code_scan.dart
check "⑩ التعارضُ بلا حوار ⇒ يُفتح ملفُّ غيرِ صاحبه بصمت"
cp /tmp/fs.bak lib/features/patients/file_code_scan.dart

# ⑪ نزعُ فحصِ الاسمِ القائم ⇒ كتابةٌ فوق ملفِّ مريض
cp lib/features/patients/file_code_scan.dart /tmp/fs.bak
sed -i 's/  if (repos.patients.getById(name) != null) {/  if (false) {/' lib/features/patients/file_code_scan.dart
check "⑪ الإنشاءُ يكتب فوق ملفٍّ قائم ⇒ خلطُ مريضَين"
cp /tmp/fs.bak lib/features/patients/file_code_scan.dart

# ⑫ نزعُ حراسةِ وضعِ القراءة من الإنشاء
cp lib/features/patients/file_code_scan.dart /tmp/fs.bak
sed -i 's/  if (blockedByReadOnly(context, ref)) return;//' lib/features/patients/file_code_scan.dart
check "⑫ الإنشاءُ بلا حراسةِ قراءةٍ ⇒ زرٌّ يُضغط فلا يحدث شيء"
cp /tmp/fs.bak lib/features/patients/file_code_scan.dart


# ═══ المرحلةُ الثالثة: شواهدُ المسار السحابيّ ═══
T=test/m384_cloud_file_code_test.dart
echo "══ شواهدُ البحثِ السحابيّ ══"

# ⑬ 🔴 خلطُ «تعذّر الاتصال» بـ«لا يوجد» — عطبُ المالكِ بعينه
cp lib/features/patients/file_code_lookup.dart /tmp/fl.bak
python3 - <<'PY'
p='lib/features/patients/file_code_lookup.dart'
s=open(p,encoding='utf-8').read()
s=s.replace("""    return FileCodeLookupResult(
      FileCodeLookupKind.unreachable,
      code: local.code,
    );""","    return local;")
open(p,'w',encoding='utf-8').write(s)
PY
check "⑬ انقطاعُ الشبكة يُقال «لا يوجد» ⇒ ملفٌّ ثانٍ لمريضٍ له ملفّ"
cp /tmp/fl.bak lib/features/patients/file_code_lookup.dart

# ⑭ نزعُ سؤالِ الخادمِ كلِّه ⇒ محليٌّ فقط (ما رفضه المالك)
cp lib/features/patients/file_code_lookup.dart /tmp/fl.bak
sed -i 's/^  if (transport is! FileCodeSearchTransport) return local;/  return local;/' lib/features/patients/file_code_lookup.dart
check "⑭ لا سؤالَ للخادم ⇒ «اكتفى بالبحث المحليّ»"
cp /tmp/fl.bak lib/features/patients/file_code_lookup.dart

# ⑮ الرقمُ يُرسل خامّاً لا مطبَّعاً ⇒ لا يطابق شيئاً على الخادم
cp lib/features/patients/file_code_lookup.dart /tmp/fl.bak
sed -i 's/await transport.searchPatientsByFileCode(local.code!)/await transport.searchPatientsByFileCode(query ?? "")/' lib/features/patients/file_code_lookup.dart
check "⑮ رقمٌ غيرُ مطبَّعٍ يُرسل ⇒ بحثٌ سحابيٌّ لا يجد شيئاً أبداً"
cp /tmp/fl.bak lib/features/patients/file_code_lookup.dart

# ⑯ نزعُ ربطِ النقلِ من الواجهة ⇒ خطّافٌ ميّتٌ (الدرسُ المدفوعُ ثمنُه)
cp lib/features/patients/file_code_scan.dart /tmp/fs.bak
sed -i 's/transport = ref.read(transportProvider);/transport = null;/' lib/features/patients/file_code_scan.dart
check "⑯ النقلُ لا يُقرأ من المزوّد ⇒ المسارُ يبدو موجوداً وهو ميّت"
cp /tmp/fs.bak lib/features/patients/file_code_scan.dart

# ⑰ NoImplement: نزعُ الواجهةِ من النقل الحقيقيّ
cp lib/data/cloud/supabase_transport.dart /tmp/st.bak
sed -i 's/^        FileCodeSearchTransport {/        {/' lib/data/cloud/supabase_transport.dart
check "⑰ SupabaseTransport لا يُنفّذ الواجهةَ ⇒ فحصُ is يفشل دائماً"
cp /tmp/st.bak lib/data/cloud/supabase_transport.dart

# ⑱ إضافةُ زرِّ إنشاءٍ في حالةِ «موجودٌ على الخادم» ⇒ ملفٌّ مكرَّر
cp lib/features/patients/file_code_scan.dart /tmp/fs.bak
sed -i "s/          key: const Key('file-code-info-close'),/          key: const Key('file-code-create'),/" lib/features/patients/file_code_scan.dart
check "⑱ زرُّ إنشاءٍ مع ملفٍّ موجودٍ على الخادم ⇒ صاحبان للرقم الواحد"
cp /tmp/fs.bak lib/features/patients/file_code_scan.dart

echo "── الحاصلُ النهائيّ: $PASS سقطت كما يجب · $FAIL لم تسقط ──"
[ "$FAIL" -eq 0 ] || exit 1
