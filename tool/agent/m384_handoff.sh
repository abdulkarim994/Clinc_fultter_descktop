#!/usr/bin/env bash
# ============================================================================
#  م384 — نسخةٌ خاصّةٌ قابلةٌ للاستعادة من العمل
# ============================================================================
#
#  مطلبُ المالك: «احفظ نسخةً خاصّةً محدَّثةً وقابلةً للاستعادة من العمل،
#  **خاليةً من الأسرار وبيانات المرضى**».
#
#  🔴 والطريقةُ تُحدّد الأمان: تُبنى الحزمةُ من **`git archive` للالتزامات**
#  لا من مسحِ مجلَّدِ العمل. فمجلَّدُ العمل قد يحوي `tool/cloud.env` أو
#  `.db` أو `build/` — و`git archive` يُخرج **ما هو متتبَّعٌ فقط**، والأسرارُ
#  كلُّها في `.gitignore` أصلاً ⇒ استحالةُ تسريبٍ بنيويةٌ لا حرصٌ يدويّ.
#
#  ويُضاف فحصٌ صريحٌ بعد البناء (حزامٌ وحمّالة) يُسقط الحزمةَ إن ظهر فيها
#  أيُّ نمطِ سرٍّ أو قاعدةِ بيانات.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

BR="${1:-HEAD}"
OUT="${2:-/agent/workspace/DENTSHINE-m384-handoff.tar.gz}"
BASE="$(git merge-base origin/main "$BR" 2>/dev/null || echo origin/main)"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/tree"

# ① الشجرةُ المتتبَّعةُ كاملةً (بلا أسرارٍ بحكم .gitignore)
git archive "$BR" | tar -x -C "$TMP/tree"

# ② رقعةُ الفرقِ عن main — تُطبَّق بـ`git apply` على أيِّ نسخةٍ نظيفة
git diff "$BASE" "$BR" > "$TMP/m384.patch"

# ③ بطاقةُ استعادةٍ تُقرأ بلا سياقِ محادثة
{
  echo "# استعادةُ عملِ م384"
  echo
  echo "الفرع: $BR"
  echo "أساسُ الفرق: $BASE"
  echo "التزاماتٌ فوق الأساس:"
  git log --oneline "$BASE".."$BR" | sed 's/^/  - /'
  echo
  echo "## الاستعادةُ على حاويةٍ جديدة"
  echo '```'
  echo "git clone <المستودع> repo && cd repo"
  echo "git checkout -b $(git rev-parse --abbrev-ref "$BR" 2>/dev/null || echo feat/m384) origin/main"
  echo "git apply /path/to/m384.patch"
  echo '```'
  echo
  echo "أو انسخ \`tree/\` كما هي — فهي الشجرةُ الكاملةُ بعد التغيير."
  echo
  echo "## ما ليس في هذه الحزمة — عمداً"
  echo "- لا أسرارَ ولا مفاتيحَ ولا \`cloud.env\` ولا \`.jks\`"
  echo "- لا بياناتِ مرضى ولا أيَّ \`.db\`"
  echo "- لا \`build/\` ولا \`.dart_tool/\`"
} > "$TMP/README-استعادة.md"

tar -czf "$OUT" -C "$TMP" tree m384.patch "README-استعادة.md"

# ④ 🔴 فحصُ تسريبٍ صريحٌ — يُسقط الحزمةَ لا يحذّر منها
LEAK=0
while read -r f; do
  case "$f" in
    # 🔴 حمولاتٌ لا أسماء: أوّلُ صياغةٍ حجبت `*secrets*` فأسقطت
    #  `tool/agent/restore_secrets.sh` — وهو **سكربتٌ متتبَّعٌ** لا سرّ.
    #  ⇒ الفحصُ على الامتداداتِ الحاملةِ للأسرار، وعلى ملفاتِ البيئةِ
    #  والمفاتيحِ بأيِّ اسم. (والضمانُ الأوّلُ يبقى `git archive`: المتتبَّعُ
    #  وحدَه، والأسرارُ في `.gitignore`.)
    *.db|*.db-wal|*.db-shm|*.jks|*.pfx|*.p12|*.keystore|*.pem|*.key)
      echo "🔴 امتدادٌ محظورٌ في الحزمة: $f"; LEAK=1 ;;
    # قالبٌ متتبَّعٌ بقيمٍ نائبةٍ — لا سرّ. (إيجابٌ كاذبٌ ثانٍ أسقط الحزمةَ:
    #  `tool/cloud.env.example`. وأُبقي الاستثناءَ ضيّقاً على `.example`
    #  وحدَه، فلا يفتح باباً لملفِّ بيئةٍ حقيقيّ.)
    *.example) ;;
    *.env|*.env.*)
      echo "🔴 ملفُّ بيئةٍ في الحزمة: $f"; LEAK=1 ;;
  esac
done < <(tar -tzf "$OUT")

# نصوصُ أسرارٍ محتملةٌ داخل المحتوى (بلا طبعِ أيِّ قيمة)
if tar -xzOf "$OUT" 2>/dev/null | grep -qE 'xkeysib-|xsmtpsib-|SUPABASE_SERVICE_ROLE|BEGIN [A-Z ]*PRIVATE KEY'; then
  echo "🔴 نمطُ سرٍّ ظهر في محتوى الحزمة"
  LEAK=1
fi

if [ "$LEAK" -ne 0 ]; then
  rm -f "$OUT"
  echo "❌ أُسقطت الحزمةُ ولم تُسلَّم."
  exit 1
fi

echo "✅ $OUT"
echo "   الحجم: $(stat -c %s "$OUT") بايت"
echo "   md5:   $(md5sum "$OUT" | cut -d' ' -f1)"
echo "   ملفات: $(tar -tzf "$OUT" | wc -l)"
