#!/usr/bin/env bash
# ============================================================================
#  م247 — دفعٌ مباشرٌ بـgit: الثنائياتُ وملفاتُ workflows معاً
# ============================================================================
#
#  لماذا هذا السكربت
#  ─────────────────
#  GitHub MCP يعجز عن أمرين، وكلاهما **مُجرَّبٌ في هذا المشروع لا منقول**:
#
#    ١) **الثنائيات** — وسيطُ `content` نصٌّ والخادمُ يرمّزه base64 بنفسه
#       (وصفُ الأداة صريح: «Do not base64-encode it»). فأيقونةٌ من 1,895
#       بايت رُفعت 2,528 بايتاً بترميزٍ مزدوج، و2,853 بايتاً بتمدُّد UTF-8.
#       ⇒ كلُّ صورةٍ أو `.ico` أو `.jks` تفسد.
#
#    ٢) **`.github/workflows/`** — 403 «Resource not accessible by
#       integration» من `create_or_update_file` **و**`push_files` معاً
#       (صلاحياتُ التطبيق لا الأداة). فبقي `BUILD_NUM` عالقاً على 2149
#       بينما وصل الأندرويد 2251.
#
#  والشبكةُ مفتوحةٌ من الحاوية عبر HTTPS (مقيس: `api.github.com` ⇒ 200)،
#  فرمزٌ واحدٌ في بطاقة المهارة يُسقط القيدين معاً.
#
#  حقلُ الاعتماد المطلوب (بطاقة مهارة dental-clinic-build):
#      GITHUB_TOKEN   رمزٌ شخصيّ بصلاحية `repo` (وأضف `workflow` إن أردتَ
#                     تعديلَ ملفات الـCI). من github.com/settings/tokens
#
#  🔴 الرمزُ **لا يظهر في سطرِ أمرٍ ولا في سجلٍّ ولا في `ps`**: يُمرَّر عبر
#     `GIT_ASKPASS` — ملفٌّ مؤقّتٌ بصلاحية 700 يُحذف في `trap` مهما كانت
#     نهايةُ السكربت. ولا يُطبع ولا جزءٌ منه.
#
#  الاستعمال (عبر RunWithCredentials حصراً):
#      bash skills/dental-clinic-build/agent_push.sh <فرع> "<رسالة>" [مسارات…]
#
#  بلا مساراتٍ ⇒ يُرحّل **كلَّ** تغييرات نسخة العمل المتتبَّعة والجديدة.
#  ومع مساراتٍ ⇒ تلك وحدَها (أدقُّ وأأمن).
#
#  ولا يدمج ولا يدفع إلى `main` مباشرةً — يُنشئ فرعاً، والدمجُ يبقى بـPR
#  عبر MCP كما ينصّ عقدُ المالك (§10).
# ============================================================================
set -uo pipefail

BRANCH="${1:-}"
MSG="${2:-}"
shift 2 2>/dev/null || true
PATHS=("$@")

REPO_DIR="${REPO_DIR:-/agent/workspace/repo}"
OWNER="abdulkarim994"
NAME="Clinc_fultter_descktop"

[ -z "$BRANCH" ] || [ -z "$MSG" ] && {
  echo "✖ الاستعمال: $0 <فرع> \"<رسالة>\" [مسارات…]" >&2; exit 1; }

if [ -z "${GITHUB_TOKEN:-}" ]; then
  echo "❌ حقل GITHUB_TOKEN فارغ في بطاقة مهارة dental-clinic-build."
  echo "   أنشئ رمزاً من github.com/settings/tokens بصلاحية repo"
  echo "   (و workflow إن أردت تعديل ملفات CI) والصقه في البطاقة."
  echo "   🔴 لا تكتبه في المحادثة — البطاقةُ هي القناةُ الوحيدة."
  exit 1
fi

cd "$REPO_DIR" || { echo "❌ لا مستودع في $REPO_DIR"; exit 1; }

# ── مُمرِّرُ الرمز: لا يظهر في سطرِ أمرٍ ولا في ps ──
ASKPASS="$(mktemp)"
trap 'rm -f "$ASKPASS"' EXIT INT TERM
chmod 700 "$ASKPASS"
{
  echo '#!/usr/bin/env bash'
  echo 'case "$1" in *Username*) echo "x-access-token";; *) echo "$GITHUB_TOKEN";; esac'
} > "$ASKPASS"
export GIT_ASKPASS="$ASKPASS" GIT_TERMINAL_PROMPT=0

REMOTE="https://github.com/$OWNER/$NAME.git"

# ── هويةُ الالتزام: محلّيةٌ لهذا المستودع فقط ──
git config user.name  "$(git log -1 --format=%an 2>/dev/null || echo agent)" >/dev/null
git config user.email "$(git log -1 --format=%ae 2>/dev/null || echo agent@local)" >/dev/null

echo "── قبل الدفع ──"
git fetch "$REMOTE" main -q 2>&1 | sed 's/[A-Za-z0-9_]\{20,\}/[محجوب]/g'
BASE="$(git rev-parse FETCH_HEAD)"
echo "قاعدةُ الفرع (origin/main): $(git rev-parse --short FETCH_HEAD)"

# ── تهيئةُ الفرع على قاعدة origin/main ──
#
# فخٌّ مُجرَّب: `git switch` يرفض حين يكون في نسخة العمل تعديلٌ على ملفٍ
# **يختلف بين HEAD والقاعدة** — ولو كان محتوى نسخة العمل مطابقاً للقاعدة
# حرفياً (يحدث حين يكون الرأسُ المحليُّ متأخراً عن `main` وقد كتبنا نحن
# القيمةَ الجديدةَ سلفاً). فنُسوّي تلك الملفاتَ من HEAD أولاً: لا فقدَ
# بيانات، لأن ما نتركه هو نفسُ ما ستأتي به القاعدة.
if ! git switch -c "$BRANCH" "$BASE" 2>/tmp/sw.err; then
  # ملفٌّ مؤقّتٌ لا استبدالَ عمليات: `/dev/fd` غيرُ متاحٍ في هذه الحاوية
  # (مُجرَّب: «/dev/fd/63: No such file or directory») — والملفُّ أمتنُ عموماً.
  git diff --name-only > /tmp/ap_dirty.txt
  while IFS= read -r f; do
    [ -f "$f" ] || continue
    wt="$(md5sum "$f" | cut -d' ' -f1)"
    bs="$(git show "$BASE:$f" 2>/dev/null | md5sum | cut -d' ' -f1)"
    if [ "$wt" = "$bs" ]; then
      echo "ℹ️  تسويةُ $f (محتواه مطابقٌ للقاعدة سلفاً)"
      git checkout HEAD -- "$f" 2>/dev/null || true
    fi
  done < /tmp/ap_dirty.txt
  if ! git switch -c "$BRANCH" "$BASE" 2>>/tmp/sw.err; then
    if ! git switch "$BRANCH" 2>>/tmp/sw.err; then
      echo "❌ تعذّر تهيئة الفرع $BRANCH — السببُ من git:"
      sed 's/^/   /' /tmp/sw.err
      rm -f /tmp/sw.err; exit 1
    fi
  fi
fi
rm -f /tmp/sw.err /tmp/ap_dirty.txt

if [ ${#PATHS[@]} -gt 0 ]; then
  git add -- "${PATHS[@]}" || { echo "❌ تعذّر تجهيز المسارات"; exit 1; }
else
  git add -A
fi

if git diff --cached --quiet; then
  echo "ℹ️  لا تغييرَ مُجهَّزاً — لا شيءَ يُدفع."; exit 0
fi

echo "── الملفاتُ في هذا الالتزام ──"
# 🔴 `core.quotePath=false`: بدونها يهرّب git أسماءَ الملفات غير اللاتينية
# إلى ثمانياتٍ (`"\330\247…"`) — فيبدو الاسمُ العربيُّ طلاسمَ في التقرير،
# **ويعجز التحققُ الراجعُ أدناه عن إيجاد الملف فيُعلنه فاسداً وهو سليم.**
# (وقع فعلاً على `الدليل_الشامل.md`: md5 متطابقٌ والحارسُ يقول «مختلف».)
git -c core.quotePath=false diff --cached --name-status | sed 's/^/   /'

git commit -q -m "$MSG" || { echo "❌ تعذّر الالتزام"; exit 1; }

# ── الدفع: مخرجاتٌ منقّاةٌ من أيِّ رمزٍ محتمَل ──
if git push -q "$REMOTE" "HEAD:refs/heads/$BRANCH" 2>&1 \
     | sed 's/gh[pousr]_[A-Za-z0-9]\{10,\}/[محجوب]/g; s/x-access-token:[^@]*/[محجوب]/g'; then
  echo "✅ دُفع الفرع: $BRANCH"
  echo "   الالتزام: $(git rev-parse --short HEAD)"
else
  echo "❌ فشل الدفع — تحقّق أن للرمز صلاحيةَ repo (و workflow للـCI)."
  exit 1
fi

# ── تحققٌ راجعٌ إلزاميّ: استنساخٌ ومقارنةُ md5 لكلِّ ملفٍ في الالتزام ──
echo "── تحققُ md5 على الفرع البعيد ──"
VDIR="$(mktemp -d)"
trap 'rm -f "$ASKPASS" /tmp/ap_changed.txt /tmp/ap_dirty.txt /tmp/sw.err; rm -rf "$VDIR"' EXIT INT TERM
if git clone --depth 1 --branch "$BRANCH" -q "$REMOTE" "$VDIR" 2>&1 \
     | sed 's/gh[pousr]_[A-Za-z0-9]\{10,\}/[محجوب]/g'; then
  ok=0; bad=0
  git -c core.quotePath=false diff --name-status HEAD~1 HEAD > /tmp/ap_changed.txt
  while IFS=$'\t' read -r st f rest; do
    case "$st" in D*) continue;; esac
    [ -n "$rest" ] && f="$rest"   # إعادةُ تسمية: المسارُ الجديد
    a="$(md5sum "$f" 2>/dev/null | cut -d' ' -f1)"
    b="$(md5sum "$VDIR/$f" 2>/dev/null | cut -d' ' -f1)"
    if [ "$a" = "$b" ] && [ -n "$a" ]; then ok=$((ok+1));
    else bad=$((bad+1)); echo "   ★ مختلف: $f"; fi
  done < /tmp/ap_changed.txt
  echo "   متطابق: $ok · مختلف: $bad"
  [ "$bad" -gt 0 ] && { echo "❌ الرفعُ أفسد ملفاً — لا تدمج."; exit 1; }
  echo "🟢 كلُّ ملفٍ سليمٌ بايتاً ببايت. افتح PR وادمج بـsquash عبر MCP."
else
  echo "⚠️  تعذّر الاستنساخ للتحقق — تحقّقْ يدوياً قبل الدمج."
fi
