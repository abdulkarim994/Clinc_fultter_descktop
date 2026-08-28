#!/usr/bin/env bash
# ============================================================================
#  م241 — تحديث قوالب بريد المصادقة عبر Supabase Management API
#         (تعميمُ سكربت م186: الاستعادة + تأكيد التسجيل بمصدرٍ واحد)
# ============================================================================
#
#  لماذا هذا السكربت
#  ─────────────────
#  قوالب البريد تعيش في طبقة إدارة Supabase (control plane) لا في قاعدة
#  المشروع — فلا يصلها SQL ولا خادم MCP. المسار الوحيد المؤتمت هو
#  Management API بمفتاح شخصي (sbp_…) يُنشأ من:
#      supabase.com/dashboard/account/tokens
#  ويُحفظ في حقل SUPABASE_MGMT_TOKEN في بطاقة مهارة dental-clinic-build.
#
#  لماذا حلَّ محلَّ update_recovery_template.sh
#  ────────────────────────────────────────────
#  صار للمشروع قالبان بالرمز لا قالبٌ واحد. ونسخُ السكربت يعني نسخَ
#  منطقِ التحقق مرتين — فإن تغيّر تحقّقٌ في أحدهما نسيه الآخر. القالبان
#  هنا صفّان في جدولٍ واحد، والتحقق دالّةٌ واحدة.
#
#  ماذا يفعل
#  ─────────
#    ١) يقرأ كلَّ قالبٍ من المستودع (يجرّد ترويسة التعليمات التعليقية).
#    ٢) PATCH واحدٌ لـ/config/auth بالعناوين والمحتويات معاً.
#    ٣) GET للتحقق أن كلَّ قالبٍ مخزَّنٍ صار يحمل {{ .Token }} لا الرابط،
#       وأنه بهوية DENTSHINE.
#
#  🔴 ما لا يفعله عمداً: **لا يمسّ `mailer_autoconfirm`**. تفعيلُ تأكيد
#     البريد قرارٌ تشغيليٌّ للمالك لا أثرٌ جانبيٌّ لتحديث قالب — وبريدُ
#     Supabase المدمج لا يُرسل إلا لعناوين فريق المشروع وبرسالتين في
#     الساعة، فتفعيلُه بلا SMTP مخصَّصٍ يُقفل كلَّ تسجيلٍ جديد.
#
#  الاستعمال (عبر RunWithCredentials حصراً — المفتاح لا يظهر في الأوامر):
#      bash skills/dental-clinic-build/update_auth_templates.sh [مسار الريبو]
#      bash …/update_auth_templates.sh /agent/workspace/repo recovery
#      bash …/update_auth_templates.sh /agent/workspace/repo confirmation
#  بلا وسيطٍ ثانٍ ⇒ القالبان معاً.
# ============================================================================
set -euo pipefail

REPO="${1:-/agent/workspace/repo}"
ONLY="${2:-all}"
REF="qajgqatflmiiwqznxfha"

if [ -z "${SUPABASE_MGMT_TOKEN:-}" ]; then
  echo "❌ حقل SUPABASE_MGMT_TOKEN فارغ في بطاقة المهارة."
  echo "   أنشئ مفتاحاً من supabase.com/dashboard/account/tokens"
  echo "   والصقه في بطاقة مهارة dental-clinic-build ثم أعد التشغيل."
  exit 1
fi

# ── جدولُ القوالب: المفتاح | الملف | العنوان ──
tpl_file() {
  case "$1" in
    recovery)     echo "$REPO/supabase/templates/recovery_email.html" ;;
    confirmation) echo "$REPO/supabase/templates/confirmation_email.html" ;;
  esac
}
tpl_subject() {
  case "$1" in
    recovery)     echo "رمز استعادة كلمة المرور — DENTSHINE" ;;
    confirmation) echo "رمز تأكيد التسجيل — DENTSHINE" ;;
  esac
}

case "$ONLY" in
  all)                   KEYS="recovery confirmation" ;;
  recovery|confirmation) KEYS="$ONLY" ;;
  *) echo "❌ وسيطٌ غير معروف: $ONLY (المسموح: recovery | confirmation | all)"; exit 1 ;;
esac

for k in $KEYS; do
  f="$(tpl_file "$k")"
  [ -f "$f" ] || { echo "❌ القالب غير موجود: $f"; exit 1; }
done

# ── ١) الحمولة: تجريد ترويسة التعليمات (تعليق HTML الأول) ثم JSON آمن ──
{
  for k in $KEYS; do
    printf '%s\n%s\n%s\n' "$k" "$(tpl_file "$k")" "$(tpl_subject "$k")"
  done
} > /tmp/tpl_list.txt

python3 - /tmp/tpl_list.txt > /tmp/auth_patch.json <<'PY'
import json, re, sys
lines = [l.rstrip('\n') for l in open(sys.argv[1], encoding='utf-8') if l.strip()]
patch = {}
for i in range(0, len(lines), 3):
    key, path, subject = lines[i], lines[i+1], lines[i+2]
    html = open(path, encoding='utf-8').read()
    # القالب الفعلي يبدأ من أول <div — ما قبله تعليمات للمشغّل البشري.
    m = re.search(r'<div\b', html)
    body = html[m.start():] if m else html
    patch[f'mailer_subjects_{key}'] = subject
    patch[f'mailer_templates_{key}_content'] = body
print(json.dumps(patch, ensure_ascii=False))
PY
echo "ℹ️  القوالب: $KEYS · حجم الحمولة: $(wc -c < /tmp/auth_patch.json) بايت"

# ── ٢) التطبيق ──
HTTP=$(curl -sS -o /tmp/auth_patch_res.json -w '%{http_code}' \
  -X PATCH "https://api.supabase.com/v1/projects/$REF/config/auth" \
  -H "Authorization: Bearer $SUPABASE_MGMT_TOKEN" \
  -H "Content-Type: application/json" \
  --data @/tmp/auth_patch.json)
if [ "$HTTP" != "200" ]; then
  echo "❌ فشل التطبيق (HTTP $HTTP):"
  head -c 400 /tmp/auth_patch_res.json; echo
  exit 1
fi
echo "✅ طُبّقت القوالب (HTTP 200)"

# ── ٣) تحقق القراءة الراجعة ──
curl -sS "https://api.supabase.com/v1/projects/$REF/config/auth" \
  -H "Authorization: Bearer $SUPABASE_MGMT_TOKEN" > /tmp/auth_cfg.json
KEYS="$KEYS" python3 - <<'PY'
import json, os
cfg = json.load(open('/tmp/auth_cfg.json'))
allok = True
for k in os.environ['KEYS'].split():
    subj = cfg.get(f'mailer_subjects_{k}') or ''
    body = cfg.get(f'mailer_templates_{k}_content') or ''
    ok_token = '{{ .Token }}' in body
    ok_link  = '{{ .ConfirmationURL }}' not in body
    ok_brand = 'DENTSHINE' in body
    allok = allok and ok_token and ok_link and ok_brand
    print(f"── {k}")
    print(f"   العنوان: {subj}")
    print(f"   يعرض الرمز {{{{ .Token }}}}: {'✅' if ok_token else '❌'}")
    print(f"   بلا رابط قديم: {'✅' if ok_link else '❌'}")
    print(f"   بهوية DENTSHINE: {'✅' if ok_brand else '❌'}")
# تذكيرٌ تشغيليّ — لا يُفشل السكربت.
print()
print(f"ℹ️  mailer_autoconfirm = {cfg.get('mailer_autoconfirm')}"
      f"  ({'التأكيد معطَّل — التسجيل يدخل فوراً' if cfg.get('mailer_autoconfirm') else 'التأكيد مفعَّل — يلزم الرمز'})")
print(f"ℹ️  mailer_otp_length  = {cfg.get('mailer_otp_length')}"
      f"   ← حقولُ إدخال الرمز في التطبيق يجب أن تتسع لهذا الطول")
print(f"ℹ️  SMTP مخصَّص        = {'نعم — ' + cfg['smtp_host'] if cfg.get('smtp_host') else 'لا (المدمج: عناوينُ الفريق فقط، رسالتان/ساعة)'}")
raise SystemExit(0 if allok else 1)
PY
rm -f /tmp/auth_patch.json /tmp/auth_cfg.json /tmp/auth_patch_res.json /tmp/tpl_list.txt
echo "🟢 القوالب مطبَّقةٌ ومتحقَّقٌ منها."
