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


# ═══ المرحلةُ الرابعة (م385): شواهدُ كاميرا الهاتف ═══
echo "══ شواهدُ كاميرا الهاتف ══"

# ⑲ نزعُ زرِّ المسحِ من الواجهة ⇒ الكاميرا كودٌ لا يبلغه المستخدم
T=test/m385_camera_screen_test.dart
cp lib/features/patients/patients_tab.dart /tmp/pt.bak
sed -i "s/              key: const Key('scan-file-code'),/              key: const Key('x-removed'),/" lib/features/patients/patients_tab.dart
check "⑲ لا زرَّ مسحٍ ⇒ الكاميرا ميّتةٌ وهي تبدو موجودة"
cp /tmp/pt.bak lib/features/patients/patients_tab.dart

# ⑳ نزعُ تركيزِ الحقلِ عند طلبِ الكتابةِ اليدويّة ⇒ وعدٌ لا يُنفَّذ
cp lib/features/patients/patients_tab.dart /tmp/pt.bak
sed -i 's/onManualEntry: () => searchFocus.requestFocus(),//' lib/features/patients/patients_tab.dart
check "⑳ «أكتب الرقم بيدي» لا يُركّز حقلاً ⇒ لا يعرف المستخدمُ أين يكتب"
cp /tmp/pt.bak lib/features/patients/patients_tab.dart

# ㉑ 🔴 رفعُ الحارسِ **الفعليّ** — تعطيلُ الزرِّ في أثناء القراءة
#
#  تصحيحُ شاهد: استهدفتُ أوّلاً القفلَ داخل `_shoot` فلم يسقط الاختبار،
#  لأنّ الزرَّ **مُعطَّلٌ أصلاً** عند `_busy` فلا تصل الضغطةُ الثانيةُ
#  إلى الدالّة. فالحارسُ الذي يمنع الفتحَ المتكرّر هو تعطيلُ الزرّ،
#  والقفلُ الداخليُّ طبقةٌ ثانيةٌ لا تُقاس من الواجهة. ⇒ يُستهدف الفعليّ.
cp lib/features/patients/file_code_camera_screen.dart /tmp/cs.bak
sed -i 's/                        onPressed: (_busy || _error != null) ? null : _shoot,/                        onPressed: _shoot,/' lib/features/patients/file_code_camera_screen.dart
check "㉑ الزرُّ لا يُعطَّل في أثناء القراءة ⇒ ضغطتان تفتحان الملفَّ مرّتين"
cp /tmp/cs.bak lib/features/patients/file_code_camera_screen.dart

# ㉒ عدمُ تمييزِ «اكتب بيدي» عن «أُغلقت»
cp lib/features/patients/file_code_camera_screen.dart /tmp/cs.bak
python3 - <<'PY'
p='lib/features/patients/file_code_camera_screen.dart'
s=open(p,encoding='utf-8').read()
s=s.replace("""    Navigator.of(context)
        .pop(const FileCodeCameraResult.exit(FileCodeCameraExit.manualEntry));""",
"""    Navigator.of(context).pop();""")
open(p,'w',encoding='utf-8').write(s)
PY
check "㉒ الخروجُ لا يُميَّز ⇒ زرُّ الكتابةِ اليدويّةِ مخرجٌ زائف"
cp /tmp/cs.bak lib/features/patients/file_code_camera_screen.dart

# ㉓ 🔴 قبولُ أيِّ رمزٍ بلا التحقّقِ أنّه رقمُ ملفّ
T=test/m385_qr_decode_test.dart
cp lib/features/patients/file_code_qr_decode.dart /tmp/qd.bak
python3 - <<'PY'
p='lib/features/patients/file_code_qr_decode.dart'
s=open(p,encoding='utf-8').read()
s=s.replace("""    final code = normalizeFileCode(text);
    if (code != null) {""","""    final code = text;
    if (code != null) {""")
open(p,'w',encoding='utf-8').write(s)
PY
check "㉓ أيُّ رمزٍ يُقبل كرقمِ ملفّ ⇒ رابطٌ يفتح ملفاً عشوائياً"
cp /tmp/qd.bak lib/features/patients/file_code_qr_decode.dart

# ㉔ 🔴 قلبُ ترتيبِ المحاولات ⇒ تُقرأ بطاقةُ الحاشيةِ لا بطاقةُ المستخدم
#
#  تصحيحُ شاهد: استهدفتُ أوّلاً **نزعَ** القصّ بادّعاءِ أنّ الخلفيةَ الداكنةَ
#  تُفسد حدَّ السواد — فلم يسقط الاختبار، والقياسُ كذّب الادّعاء. ثمّ أظهر
#  القياسُ العطبَ الحقيقيّ: **ترتيبُ** المحاولات هو ما يحدّد أيَّ بطاقةٍ
#  تُقرأ حين تكون في الإطار بطاقتان. ⇒ الشاهدُ يقلب الترتيبَ.
cp lib/features/patients/file_code_qr_decode.dart /tmp/qd.bak
sed -i 's/  for (final candidate in \[_centerCrop(prepared), prepared\]) {/  for (final candidate in [prepared, _centerCrop(prepared)]) {/' lib/features/patients/file_code_qr_decode.dart
check "㉔ الإطارُ الكاملُ أوّلاً ⇒ بطاقتان في المشهد تفتحان ملفَّ غيرِ المقصود"
cp /tmp/qd.bak lib/features/patients/file_code_qr_decode.dart

echo "── الحاصلُ الشامل: $PASS سقطت كما يجب · $FAIL لم تسقط ──"
[ "$FAIL" -eq 0 ] || exit 1
