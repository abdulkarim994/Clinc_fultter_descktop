#!/usr/bin/env bash
# مهارة dental-clinic-build — استعادة أسرار المشروع إلى أماكنها
#
# الاستعمال:
#   RunWithCredentials({skillName:'dental-clinic-build',
#     command:'bash skills/dental-clinic-build/restore_secrets.sh /agent/workspace/repo'})
#
# يكتب ثلاثة ملفات ثم يتحقق منها تحققاً حقيقياً (بصمة + أحجام + تغطية gitignore).
# لا يطبع أي قيمة سرّية — الطبع يقتصر على الأحجام والبصمات والحالة.
set -uo pipefail

REPO="${1:-/agent/workspace/repo}"
JKS_SHA1_EXPECTED="01:77:DE:51:F8:65:7A:62:A0:44:A0:B6:51:04:0C:7D:89:0F:B0:EB"
# م332 — بصمةُ مفتاح الإصدار (ليست سرّاً: بها يُتحقَّق أنّ حزمةً موقَّعةٌ به).
RELEASE_JKS_SHA1_EXPECTED="9E:EF:65:B8:D7:FA:2D:E6:6E:9A:D5:22:3F:12:EF:F8:05:8F:DD:18"
RELEASE_JKS_BYTES_EXPECTED=3816
JKS_BYTES_EXPECTED=2616
fail=0

say()  { printf '%s\n' "$*"; }
bad()  { printf '❌ %s\n' "$*"; fail=1; }
good() { printf '✅ %s\n' "$*"; }

[ -d "$REPO" ] || { bad "مجلد المستودع غير موجود: $REPO"; exit 1; }

# ── 0) التأكد من وجود كل الحقول قبل الكتابة (لا نكتب ملفاً نصفه فارغ) ──────
need=(SUPABASE_URL SUPABASE_ANON_KEY R2_WORKER PHONE_IDENTITY COLD_FETCH
      GOOGLE_WEB_CLIENT_ID DENTAL_DEV_STORE_PASSWORD DENTAL_DEV_KEY_PASSWORD
      DENTAL_DEV_JKS_BASE64)
missing=()
for v in "${need[@]}"; do [ -n "${!v:-}" ] || missing+=("$v"); done
if [ ${#missing[@]} -gt 0 ]; then
  bad "حقول اعتماد ناقصة: ${missing[*]}"
  say "   افتح بطاقة المهارة واملأها، ثم أعد التشغيل."
  exit 1
fi
good "كل حقول الاعتماد التسعة موجودة"

# ── 0-ب) 🔴 وشكلُ كلِّ قيمةٍ لا وجودُها فقط ─────────────────────────────
#
# **عطلٌ وقع فعلاً (2026-08-31)**: بُنيت نسخةٌ موقَّعةٌ سليمةُ البصمة تماماً
# (التحققاتُ الخمسُ كلُّها خضراء)، ثم **فشل الدخولُ عبر Supabase وحسابِ غوغل
# عند المالك**. والسبب:
#   • SUPABASE_ANON_KEY = 24 حرفاً بلا بادئة (الحقيقيُّ ~46).
#   • SUPABASE_URL = 53 حرفاً بزوائد (الصحيحُ 40 بالضبط).
#
# وهذا السكربتُ **مرّ خضراءَ** لأنه كان يفحص الوجودَ وحجمَ المخزنِ والبصمةَ
# وحدَها — فأُهدرت ساعتا بناءٍ ونسخةٌ لا تعمل. والدرس: **الوجودُ ليس صحّة.**
#
# ⚠️ ولا تُطبع قيمةٌ ولا جزءٌ منها — الفحصُ على الشكل والطول فقط.
shape_fail=0
shape_bad() { bad "$1"; say "   ↳ $2"; shape_fail=1; }

case "$SUPABASE_URL" in
  https://*.supabase.co) : ;;
  *) shape_bad "SUPABASE_URL شكلُه غير متوقَّع (طول ${#SUPABASE_URL})" \
       "المتوقَّع https://<ref>.supabase.co بلا مسافةٍ ولا / في الآخر" ;;
esac
[ "${#SUPABASE_URL}" -le 45 ] || shape_bad \
  "SUPABASE_URL طويلٌ جداً (${#SUPABASE_URL}) — زائدةٌ أو مسافةٌ أو سطرٌ جديد" \
  "المتوقَّع نحو 40 حرفاً"

case "$SUPABASE_ANON_KEY" in
  sb_publishable_*) : ;;
  eyJ*) shape_bad "SUPABASE_ANON_KEY هو الـJWT القديم" \
          "م84: استعمل المفتاحَ الحديث sb_publishable_…" ;;
  *) shape_bad "SUPABASE_ANON_KEY بادئتُه غير معروفة (طول ${#SUPABASE_ANON_KEY})" \
       "المتوقَّع أن يبدأ بـsb_publishable_" ;;
esac
[ "${#SUPABASE_ANON_KEY}" -ge 30 ] || shape_bad \
  "SUPABASE_ANON_KEY قصيرٌ جداً (${#SUPABASE_ANON_KEY})" \
  "الحقيقيُّ نحو 46 حرفاً — تأكّدْ أنك نسختَه كاملاً"

case "$GOOGLE_WEB_CLIENT_ID" in
  *.apps.googleusercontent.com) : ;;
  *) shape_bad "GOOGLE_WEB_CLIENT_ID لا ينتهي بـ.apps.googleusercontent.com" \
       "من Google Cloud ← Credentials ← OAuth Web client" ;;
esac

case "$R2_WORKER" in
  https://*) : ;;
  *) shape_bad "R2_WORKER ليس رابطاً يبدأ بـhttps://" \
       "عاملُ الأشعة على workers.dev" ;;
esac

for v in PHONE_IDENTITY COLD_FETCH; do
  case "${!v}" in
    0|1) : ;;
    *) shape_bad "$v يجب أن يكون 0 أو 1" \
         "⚠️ ويطابقُ الإنتاج — تغييرُه يفصم هويةَ المرضى" ;;
  esac
done

if [ "$shape_fail" -eq 1 ]; then
  say ""
  say "🔴 قيمةٌ أو أكثرُ شكلُها خاطئ — **لا تبنِ**."
  say "   نسخةٌ تُبنى بمفتاحٍ خاطئٍ تُوقَّع بنجاحٍ (البصمةُ سليمة!) ثم **يفشل"
  say "   الدخولُ عند المالك**، فتُهدَر ساعتا بناءٍ ولا يظهر السببُ في أيِّ سجلّ."
  say "   صحّحِ القيمَ في بطاقة المهارة ثم أعد التشغيل."
  exit 1
fi
good "شكلُ كلِّ القيم صحيح (بلا طبعِ أيِّ قيمة)"

mkdir -p "$REPO/tool" "$REPO/android/app"

# ── 1) tool/cloud.env — بتعليقاته الأصلية (توثيق قرارات لا ضجيج) ───────────
cat > "$REPO/tool/cloud.env" <<EOF
# tool/cloud.env — مستخرَج من .env.production لنسخة Vue (م74)
# ⚠ مستثنى من git. لا يُشارك ولا يُرفع.
SUPABASE_URL=${SUPABASE_URL}
# م84 — بُدّل المفتاح القديم (legacy anon JWT) بمفتاح publishable حديث.
#
#   القديم كان JWT صالحاً حتى 2036 لا يُبطَل إلا بإبطال **كل** المفاتيح
#   القديمة دفعةً واحدة، وقد سافر مع أرشيف المشروع. والحديث يُبطَل وحده
#   من اللوحة بلا مساس بغيره — وهذا هو الفرق العملي كله.
#
#   وقد تُحقِّق أنه بديلٌ مطابق على: تسجيل الدخول، والتسجيل، وPostgREST،
#   واستدعاء الدوال بجلسة وبلا جلسة — سلوكٌ واحد في الحالات الخمس.
SUPABASE_ANON_KEY=${SUPABASE_ANON_KEY}
R2_WORKER=${R2_WORKER}
# الأعلام تطابق الخلفية الإنتاجية — تغييرها يفصم هوية المرضى
PHONE_IDENTITY=${PHONE_IDENTITY}
COLD_FETCH=${COLD_FETCH}
GOOGLE_WEB_CLIENT_ID=${GOOGLE_WEB_CLIENT_ID}
EOF
chmod 600 "$REPO/tool/cloud.env"

# ── 2) tool/dev_keystore.env ───────────────────────────────────────────────
cat > "$REPO/tool/dev_keystore.env" <<EOF
# مخزن توقيع التطوير الجديد (وُلّد 2026-07-31 بعد تنحية المسرَّب)
# ⚠ مستثنى من git — لا يُشارك.
DENTAL_DEV_STORE_PASSWORD=${DENTAL_DEV_STORE_PASSWORD}
DENTAL_DEV_KEY_PASSWORD=${DENTAL_DEV_KEY_PASSWORD}
EOF
chmod 600 "$REPO/tool/dev_keystore.env"

# ── 3) android/app/dental_dev.jks من base64 ────────────────────────────────
printf '%s' "$DENTAL_DEV_JKS_BASE64" | tr -d '[:space:]' | base64 -d > "$REPO/android/app/dental_dev.jks" 2>/dev/null \
  || bad "فشل فك base64 للمخزن — الحقل DENTAL_DEV_JKS_BASE64 تالف؟"
chmod 600 "$REPO/android/app/dental_dev.jks"

# ── 4) م332 — مفتاحُ الإصدار (اختياريّ حتى يملأه المالك) ───────────────────
#
#  🔴 الفرقُ عن مخزن التطوير: هذا يوقّع الحزمةَ التي يثبّتها **الأصدقاءُ في
#  عياداتهم**، واسمُ حزمتها `com.dental.clinic` بلا لاحقة. ومَن يملكه يستطيع
#  صناعةَ تحديثٍ تقبله أجهزتُهم — ومَن يفقده لا يستطيع تحديثَها أبداً.
#
#  والحقولُ الثلاثةُ **اختياريةٌ**: غيابُها لا يُفشل الاستعادة، فبناءُ
#  `trial` لا يحتاجها. وغيابُ `android/key.properties` وحدَه هو ما يجعل
#  Gradle يسقط عند `release` — برسالةٍ صريحةٍ لا بصمت.
if [ -n "${DENTAL_RELEASE_JKS_BASE64:-}" ] \
   && [ -n "${DENTAL_RELEASE_STORE_PASSWORD:-}" ] \
   && [ -n "${DENTAL_RELEASE_KEY_PASSWORD:-}" ]; then
  printf '%s' "$DENTAL_RELEASE_JKS_BASE64" | tr -d '[:space:]' | base64 -d \
    > "$REPO/android/app/dental_release.jks" 2>/dev/null \
    || bad "فشل فك base64 لمخزن الإصدار — الحقل DENTAL_RELEASE_JKS_BASE64 تالف؟"
  chmod 600 "$REPO/android/app/dental_release.jks"
  cat > "$REPO/android/key.properties" <<KP
# م332 — مفتاح توقيع الإصدار. ⚠ مستثنى من git — لا يُشارك ولا يُرفع.
storeFile=dental_release.jks
storePassword=${DENTAL_RELEASE_STORE_PASSWORD}
keyAlias=dental
keyPassword=${DENTAL_RELEASE_KEY_PASSWORD}
KP
  chmod 600 "$REPO/android/key.properties"
  say "ℹ️  حقولُ مفتاح الإصدار حاضرة — التحقّقُ من البصمة أدناه هو الفصل"
else
  say "ℹ️  حقولُ مفتاح الإصدار غائبة — بناءُ trial وحدَه متاح (طبيعيٌّ قبل إعدادها)"
fi

say ""
say "── التحقق ─────────────────────────────────────────────────────────────"

# أحجام
for f in tool/cloud.env tool/dev_keystore.env android/app/dental_dev.jks $( [ -f "$REPO/android/key.properties" ] && echo "android/key.properties android/app/dental_release.jks" ); do
  n=$(wc -c < "$REPO/$f" 2>/dev/null || echo 0)
  if [ "$n" -gt 100 ]; then good "$f — $n بايت";
  elif [ "$n" -gt 0 ]; then bad "$f — $n بايت فقط (محتوىً مبتورٌ أو خاطئ)";
  else bad "$f فارغ أو غير موجود"; fi
done

# حجم المخزن يجب أن يطابق المعروف بالبايت
jks_bytes=$(wc -c < "$REPO/android/app/dental_dev.jks" 2>/dev/null || echo 0)
if [ "$jks_bytes" = "$JKS_BYTES_EXPECTED" ]; then
  good "حجم المخزن مطابق ($JKS_BYTES_EXPECTED بايت)"
else
  bad "حجم المخزن $jks_bytes ≠ المتوقع $JKS_BYTES_EXPECTED"
fi

# بصمة SHA-1 عبر keytool — الفحص الحقيقي الوحيد لصحة المخزن وكلمة مروره
KT=""
for cand in "${JAVA_HOME:-}/bin/keytool" /agent/jdk/bin/keytool "$(command -v keytool 2>/dev/null)"; do
  [ -n "$cand" ] && [ -x "$cand" ] && { KT="$cand"; break; }
done
if [ -n "$KT" ]; then
  got=$("$KT" -list -v -keystore "$REPO/android/app/dental_dev.jks" \
        -storepass "$DENTAL_DEV_STORE_PASSWORD" 2>/dev/null \
        | grep -oE 'SHA1: [0-9A-F:]+' | head -1 | sed 's/SHA1: //')
  if [ -z "$got" ]; then
    bad "keytool لم يقرأ المخزن — كلمة مرور المخزن خاطئة أو الملف تالف"
  elif [ "$got" = "$JKS_SHA1_EXPECTED" ]; then
    good "بصمة SHA-1 مطابقة: $got"
  else
    bad "بصمة SHA-1 مختلفة!"
    say "   المتوقع: $JKS_SHA1_EXPECTED"
    say "   الموجود: $got"
    say "   ⚠️ مخزن مختلف ⇒ التحديث فوق نسخ التجربة سيُرفَض على الأجهزة."
  fi
else
  say "⚠️  keytool غير متاح — تُخطّى بصمة SHA-1 (شغّل setup_toolchain.sh لتثبيت JDK)"
fi

# ── م332 — 🔴 تحقّقٌ حقيقيٌّ من مفتاح الإصدار ─────────────────────────────
#
#  الصياغةُ الأولى اكتفت بـ`[ -s ]` (غيرُ فارغ) فطبعت ✅ على مخزنٍ **بايتُه
#  واحد**: قيمةُ base64 كانت ملصوقةً خطأً، و`base64 -d` أنتج بايتاً واحداً.
#  «حاجزٌ يُتجاهل أسوأُ من لا حاجز» — فالفحصُ الآن حجمٌ وبصمةٌ كنظيره.
if [ -f "$REPO/android/app/dental_release.jks" ]; then
  rel_bytes=$(wc -c < "$REPO/android/app/dental_release.jks" 2>/dev/null || echo 0)
  if [ "$rel_bytes" -lt 1000 ]; then
    bad "مخزنُ الإصدار $rel_bytes بايت — القيمةُ الملصوقةُ في DENTAL_RELEASE_JKS_BASE64 ليست المخزن"
    say "   المتوقع: ~$RELEASE_JKS_BYTES_EXPECTED بايت (base64 نحو 5,088 حرفاً)"
    say "   الصحيح: **كامل** محتوى dental_release.jks.base64.txt — سطرٌ واحدٌ طويلٌ بلا نقطتين"
  elif [ -n "$KT" ]; then
    rgot=$("$KT" -list -v -keystore "$REPO/android/app/dental_release.jks" \
           -storepass "${DENTAL_RELEASE_STORE_PASSWORD:-}" 2>/dev/null \
           | grep -oE 'SHA1: [0-9A-F:]+' | head -1 | sed 's/SHA1: //')
    if [ -z "$rgot" ]; then
      bad "keytool لم يقرأ مخزنَ الإصدار — كلمةُ المرور خاطئة أو الملف تالف"
    elif [ "$rgot" = "$RELEASE_JKS_SHA1_EXPECTED" ]; then
      good "بصمةُ مفتاح الإصدار مطابقة: $rgot"
    else
      bad "بصمةُ مفتاح الإصدار مختلفة!"
      say "   المتوقع: $RELEASE_JKS_SHA1_EXPECTED"
      say "   الموجود: $rgot"
      say "   ⚠️ مفتاحٌ مختلفٌ ⇒ أجهزةُ الأصدقاء ترفض التحديثَ فوق نسختها."
    fi
  fi
fi

# ── 4) حارس: الثلاثة يجب أن يكونوا مستثنين من git ──────────────────────────
if git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1; then
  for f in tool/cloud.env tool/dev_keystore.env android/app/dental_dev.jks; do
    if git -C "$REPO" check-ignore -q "$f"; then
      good "مستثنى من git: $f"
    else
      bad "غير مستثنى من git: $f — لا ترفع شيئاً حتى تصلح .gitignore!"
    fi
  done
  # حارس إضافي: ألا يكون أيٌّ منها متتبَّعاً فعلاً
  if git -C "$REPO" ls-files --error-unmatch tool/cloud.env >/dev/null 2>&1; then
    bad "tool/cloud.env متتبَّع في git — أزله بـ git rm --cached فوراً"
  fi
  dirty=$(git -C "$REPO" status --porcelain | wc -l)
  [ "$dirty" -eq 0 ] && good "شجرة العمل نظيفة" || say "ℹ️  في الشجرة $dirty تغييراً غير مُلتزَم (طبيعي أثناء العمل)"
else
  say "⚠️  $REPO ليس مستودع git — تُخطّى حراس gitignore"
fi

say ""
if [ "$fail" -eq 0 ]; then
  say "🟢 الأسرار مستعادة ومتحقَّق منها. أمر البناء:"
  say "   set -a; source tool/dev_keystore.env; source tool/cloud.env; set +a"
  say "   ORG_GRADLE_PROJECT_trialSuffix=true ./tool/build_cloud.sh trial <BUILD_NUM>"
  exit 0
else
  say "🔴 فشل التحقق — راجع ❌ أعلاه ولا تبنِ قبل إصلاحها."
  exit 1
fi
