#!/usr/bin/env bash
# ============================================================================
#  م245 — ضبطُ SMTP المخصَّص وتفعيلُ تأكيد البريد (Supabase Management API)
# ============================================================================
#
#  لماذا هذا السكربت
#  ─────────────────
#  بريدُ Supabase المدمج **لا يُرسل إلا لعناوين أعضاء فريق المشروع** (وغيرُها
#  يفشل بـ«Email address not authorized») وبحدِّ **رسالتين في الساعة**. فتفعيلُ
#  تأكيد البريد قبل ضبطِ SMTP مخصَّصٍ **يُقفل كلَّ تسجيلٍ جديد خارجَ التطبيق**:
#  لا يصل المستخدمَ رمزٌ، ولا يستطيع الدخولَ لأن بريدَه غيرُ مؤكَّد.
#
#  وشاهدُ الخطر مقيسٌ لا مفترَض: في تاريخ المشروع كلِّه **رسالةُ استعادةٍ
#  واحدة** — إلى بريد المالك نفسِه. فمسارُ البريد لم يُجرَّب قطُّ على عنوانٍ
#  خارج الفريق.
#
#  فهذا السكربت يفعل الاثنين **بالترتيب الآمن**: يضبط SMTP أولاً، يتحقّق،
#  ثم — وبطلبٍ صريحٍ فقط — يقلب `mailer_autoconfirm`.
#
#  حقولُ الاعتماد المطلوبة (بطاقة مهارة dental-clinic-build):
#      SUPABASE_MGMT_TOKEN   sbp_… (موجودٌ سلفاً)
#      SMTP_HOST             مثال: smtp.resend.com
#      SMTP_PORT             465 أو 587
#      SMTP_USER             اسمُ المستخدم لدى المزوّد
#      SMTP_PASS             مفتاحُ المزوّد
#      SMTP_SENDER_EMAIL     العنوانُ المُرسِل (نطاقٌ مُتحقَّقٌ منه)
#      SMTP_SENDER_NAME      الاسمُ الظاهر — الافتراض «DENTSHINE»
#
#  🔴 لا يُطبع أيُّ سرٍّ ولا جزءٌ منه — أعلامٌ ونطاقاتٌ فقط.
#
#  الاستعمال (عبر RunWithCredentials حصراً):
#      bash skills/dental-clinic-build/configure_smtp.sh            # ضبطٌ وتحقق
#      bash skills/dental-clinic-build/configure_smtp.sh --enable-confirm
#      bash skills/dental-clinic-build/configure_smtp.sh --status   # قراءةٌ فقط
# ============================================================================
set -uo pipefail

REF="qajgqatflmiiwqznxfha"
API="https://api.supabase.com/v1/projects/$REF/config/auth"
MODE="${1:---configure}"

[ -z "${SUPABASE_MGMT_TOKEN:-}" ] && {
  echo "❌ SUPABASE_MGMT_TOKEN فارغ في بطاقة المهارة."; exit 1; }

show_status() {
  curl -sS "$API" -H "Authorization: Bearer $SUPABASE_MGMT_TOKEN" > /tmp/smtp_cfg.json
  python3 - <<'PY'
import json
c = json.load(open('/tmp/smtp_cfg.json'))
host = c.get('smtp_host') or ''
print('══ الحالة ══')
print('SMTP مخصَّص      :', ('✅ ' + host) if host else '❌ لا (المدمج: عناوينُ الفريق فقط · رسالتان/ساعة)')
print('المُرسِل          :', c.get('smtp_admin_email') or '(غير مضبوط)', '·', c.get('smtp_sender_name') or '')
print('حدُّ الرسائل/ساعة :', c.get('rate_limit_email_sent'))
print('تأكيدُ البريد     :', 'معطَّل (دخولٌ فوريّ)' if c.get('mailer_autoconfirm') else '✅ مفعَّل (يلزم الرمز)')
print('طولُ الرمز        :', c.get('mailer_otp_length'), '· صلاحيته (ث):', c.get('mailer_otp_exp'))
PY
  rm -f /tmp/smtp_cfg.json
}

if [ "$MODE" = "--status" ]; then show_status; exit 0; fi

# ── تحقّقٌ من اكتمال الحقول قبل أيِّ كتابة ──
missing=""
for v in SMTP_HOST SMTP_PORT SMTP_USER SMTP_PASS SMTP_SENDER_EMAIL; do
  [ -z "${!v:-}" ] && missing="$missing $v"
done
if [ -n "$missing" ]; then
  echo "❌ حقولٌ ناقصةٌ في بطاقة المهارة:$missing"
  echo "   أضفها ثم أعد التشغيل. ولا تكتبها في المحادثة — البطاقةُ هي القناةُ الوحيدة."
  exit 1
fi

SENDER_NAME="${SMTP_SENDER_NAME:-DENTSHINE}"
echo "ℹ️  سيُضبط: ${SMTP_HOST}:${SMTP_PORT} · المُرسِل ${SMTP_SENDER_EMAIL} (${SENDER_NAME})"

python3 - > /tmp/smtp_patch.json <<'PY'
import json, os
print(json.dumps({
    'smtp_host': os.environ['SMTP_HOST'],
    'smtp_port': str(os.environ['SMTP_PORT']),
    'smtp_user': os.environ['SMTP_USER'],
    'smtp_pass': os.environ['SMTP_PASS'],
    'smtp_admin_email': os.environ['SMTP_SENDER_EMAIL'],
    'smtp_sender_name': os.environ.get('SMTP_SENDER_NAME') or 'DENTSHINE',
}, ensure_ascii=False))
PY

HTTP=$(curl -sS -o /tmp/smtp_res.json -w '%{http_code}' -X PATCH "$API" \
  -H "Authorization: Bearer $SUPABASE_MGMT_TOKEN" \
  -H "Content-Type: application/json" --data @/tmp/smtp_patch.json)
rm -f /tmp/smtp_patch.json
if [ "$HTTP" != "200" ]; then
  echo "❌ فشل ضبط SMTP (HTTP $HTTP):"
  # لا نطبع الردَّ خاماً — قد يردّد الحمولة بما فيها المفتاح.
  python3 -c "import json;d=json.load(open('/tmp/smtp_res.json'));print('  ',str(d.get('message') or d)[:200])" 2>/dev/null
  rm -f /tmp/smtp_res.json; exit 1
fi
rm -f /tmp/smtp_res.json
echo "✅ ضُبط SMTP (HTTP 200)"
show_status

if [ "$MODE" = "--enable-confirm" ]; then
  echo
  echo "── تفعيلُ تأكيد البريد ──"
  HTTP=$(curl -sS -o /dev/null -w '%{http_code}' -X PATCH "$API" \
    -H "Authorization: Bearer $SUPABASE_MGMT_TOKEN" \
    -H "Content-Type: application/json" \
    --data '{"mailer_autoconfirm": false}')
  [ "$HTTP" != "200" ] && { echo "❌ فشل التفعيل (HTTP $HTTP)"; exit 1; }
  echo "✅ mailer_autoconfirm = false — التسجيلُ صار يطلب رمزاً"
  show_status
  echo
  echo "🔴 الخطوةُ الأخيرة **لا تُختصر**: سجّل بحسابٍ تجريبيٍّ بعنوانٍ"
  echo "   **خارج فريق المشروع** وتأكّد أن الرمزَ وصل فعلاً. بلا هذا"
  echo "   الاختبار يبقى الخطرُ قائماً: كلُّ تسجيلٍ جديدٍ يُقفل صامتاً."
else
  echo
  echo "ℹ️  لم يُفعَّل تأكيدُ البريد بعد (مقصود)."
  echo "   جرّب الإرسالَ أولاً بـ«نسيت كلمة المرور؟» إلى عنوانٍ خارج الفريق،"
  echo "   فإن وصل الرمزُ أعد التشغيل بـ--enable-confirm."
fi
