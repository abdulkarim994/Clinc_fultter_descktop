#!/usr/bin/env bash
# ============================================================================
#  م258 (خارطةُ الطريق أ-3) — نسخةٌ احتياطيةٌ كاملةٌ **خارج** Supabase
# ============================================================================
#
#  لماذا هذا السكربت موجودٌ أصلاً
#  ──────────────────────────────
#  قِيس على الإنتاج (2026-08-29) عبر واجهة الإدارة:
#
#      GET /v1/projects/{ref}/database/backups
#        pitr_enabled : false
#        backups      : []        <-- صفرُ نسخةٍ متاحة
#
#  والمشروعُ على **الخطة المجانية**. ومعمارُ التطبيق «الخادمُ هو الحقيقة»:
#  جهازٌ جديدٌ يعيد بناءَ كلِّ شيءٍ من `sync_rows`. فضياعُ **الجهاز** آمنٌ
#  تماماً — أما ضياعُ **المشروع** (حذفٌ بالخطأ، فسادُ بيانات، إقفالُ حساب)
#  فيعني ضياعَ 22,383 صفاً و21 مستخدماً **بلا أيِّ مسارِ استعادة**.
#
#  ⚠️ ولا يمكن استعمالُ `pg_dump` من حاوية الوكيل: جدارُ الخروج يسمح
#  بـHTTP/HTTPS فقط، وبروتوكولُ Postgres (المنفذ 5432/6543) محجوبٌ بنيوياً.
#  فالنسخُ يمرّ عبر **واجهةِ الاستعلام الإدارية** (HTTPS) صفحةً صفحة.
#
#  ما يُنسخ
#  ────────
#   • `sync_rows` كاملةً بالترقيم على `server_seq` (المفتاحُ المفهرسُ الوحيد
#     الذي يضمن ألا يُفوَّت صفٌّ ولا يُكرَّر بين الصفحات).
#   • جداولُ الترخيص والحساب: profiles · subscriptions · plans · devices ·
#     activation_codes · storage_usage · admins · user_data ·
#     device_sync_state · applied_ops.
#   • قائمةُ مستخدمي المصادقة (البريد وتواريخ الإنشاء والدخول) — بلا
#     كلماتِ مرورٍ ولا رموزٍ: التجزئةُ لا تُصدَّر ولا تُستعمل في الاستعادة.
#
#  الناتج
#  ──────
#      backup_<تاريخ>/            sync_rows.ndjson.gz · <جدول>.json.gz
#      backup_<تاريخ>/MANIFEST.json   عددُ الصفوف وبصمةُ sha256 لكلِّ ملف
#      backup_<تاريخ>.tar.gz
#
#  🔴 الملفُّ يحتوي **بياناتِ مرضى** (أسماء، تشخيصات، خطط علاج) ⇒ يُسلَّم
#     بـ`SaveFile` حصراً ولا يُنشر علناً أبداً، ويُحفظ خارج Supabase.
#
#  الاستعمال (عبر RunWithCredentials حصراً — يحتاج SUPABASE_MGMT_TOKEN):
#      bash skills/dental-clinic-build/backup_supabase.sh [مجلدُ الإخراج]
#
#  والاستعادة: انظر `docs/DISASTER_RECOVERY_AR.md`.
# ============================================================================
set -uo pipefail

REF="${SUPABASE_PROJECT_REF:-qajgqatflmiiwqznxfha}"
API="https://api.supabase.com/v1/projects/$REF/database/query"
OUT_ROOT="${1:-/agent/workspace/backups}"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
DIR="$OUT_ROOT/backup_$STAMP"
PAGE=2000

[ -z "${SUPABASE_MGMT_TOKEN:-}" ] && {
  echo "❌ SUPABASE_MGMT_TOKEN فارغ في بطاقة المهارة."; exit 1; }

mkdir -p "$DIR" || { echo "❌ تعذّر إنشاء $DIR"; exit 1; }
echo "══ نسخةٌ احتياطية · المشروع $REF · $STAMP ══"

# ── مُنفِّذُ استعلامٍ واحد: يكتب الناتجَ JSON في ملف ──
q() { # q "<sql>" "<ملف الإخراج>"
  local sql="$1" out="$2" code
  python3 - "$sql" > /tmp/bk_req.json <<'PY'
import json, sys
print(json.dumps({'query': sys.argv[1]}))
PY
  code=$(curl -sS -X POST "$API" \
    -H "Authorization: Bearer $SUPABASE_MGMT_TOKEN" \
    -H "Content-Type: application/json" \
    --data @/tmp/bk_req.json -o "$out" -w '%{http_code}')
  rm -f /tmp/bk_req.json
  if [ "$code" != "200" ] && [ "$code" != "201" ]; then
    echo "  ❌ استعلامٌ فشل (HTTP $code)"
    python3 -c "
import json,sys
try: print('    ', str(json.load(open('$out')))[:200])
except Exception: pass"
    return 1
  fi
  return 0
}

# ═══ ① sync_rows صفحةً صفحةً على server_seq ═══
echo "── sync_rows (ترقيمٌ على server_seq) ──"
if ! q "select count(*) n, coalesce(min(server_seq),0) lo, coalesce(max(server_seq),0) hi from sync_rows" /tmp/bk_meta.json; then
  echo "❌ تعذّر قياسُ الجدول"; exit 1
fi
read -r TOTAL LO HI <<<"$(python3 -c "
import json;d=json.load(open('/tmp/bk_meta.json'))[0]
print(d['n'], d['lo'], d['hi'])")"
rm -f /tmp/bk_meta.json
echo "   المتوقَّع: $TOTAL صفاً · النطاق [$LO..$HI]"

: > "$DIR/sync_rows.ndjson"
CURSOR="$((LO - 1))"
GOT=0
PAGES=0
while :; do
  if ! q "select user_id,entity,id,payload,clinic_id,_hlc,_deleted,_origin,server_seq,updated_at,txid from sync_rows where server_seq > $CURSOR order by server_seq limit $PAGE" /tmp/bk_page.json; then
    echo "❌ فشلت صفحةٌ عند المؤشر $CURSOR — النسخةُ غيرُ مكتملة"; exit 1
  fi
  read -r N NEXT <<<"$(python3 - <<'PY'
import json
rows = json.load(open('/tmp/bk_page.json'))
if not rows:
    print(0, 0)
else:
    with open('/tmp/bk_page.ndjson', 'w', encoding='utf-8') as f:
        for r in rows:
            f.write(json.dumps(r, ensure_ascii=False, separators=(',', ':')) + '\n')
    print(len(rows), max(r['server_seq'] for r in rows))
PY
)"
  [ "$N" = "0" ] && break
  cat /tmp/bk_page.ndjson >> "$DIR/sync_rows.ndjson"
  rm -f /tmp/bk_page.ndjson /tmp/bk_page.json
  GOT=$((GOT + N)); PAGES=$((PAGES + 1)); CURSOR="$NEXT"
  printf "\r   %d / %d صفاً (%d صفحة)" "$GOT" "$TOTAL" "$PAGES"
done
echo ""
rm -f /tmp/bk_page.json

# 🔴 حارسُ الاكتمال: نسخةٌ ناقصةٌ أسوأُ من لا نسخة، لأنها تُطمئن كاذبةً.
LINES=$(wc -l < "$DIR/sync_rows.ndjson")
if [ "$LINES" != "$TOTAL" ]; then
  echo "❌ عددٌ غيرُ مطابق: نُسخ $LINES والمتوقَّع $TOTAL — تُرفض النسخة."
  exit 1
fi
echo "   ✅ $LINES = $TOTAL صفاً"
gzip -f "$DIR/sync_rows.ndjson"

# ═══ ② جداولُ الترخيص والحساب (صغيرةٌ — كلٌّ في استعلامٍ واحد) ═══
echo "── جداولُ الترخيص والحساب ──"
for t in profiles subscriptions plans devices activation_codes \
         storage_usage admins user_data device_sync_state applied_ops; do
  if q "select coalesce(json_agg(t), '[]'::json) from public.$t t" "/tmp/bk_$t.json"; then
    python3 - "$t" "$DIR" <<'PY'
import json, sys, gzip
t, d = sys.argv[1], sys.argv[2]
raw = json.load(open(f'/tmp/bk_{t}.json'))
rows = raw[0][list(raw[0].keys())[0]] if raw else []
with gzip.open(f'{d}/{t}.json.gz', 'wt', encoding='utf-8') as f:
    json.dump(rows, f, ensure_ascii=False)
print(f'   {t}: {len(rows)} صفاً')
PY
    rm -f "/tmp/bk_$t.json"
  else
    echo "   ⚠️  $t: تُخطّى"
  fi
done

# ═══ ③ مستخدمو المصادقة — بلا أيِّ سرّ ═══
echo "── مستخدمو المصادقة (بلا كلماتِ مرور) ──"
if q "select coalesce(json_agg(x), '[]'::json) from (select id, email, created_at, last_sign_in_at, email_confirmed_at, raw_user_meta_data from auth.users order by created_at) x" /tmp/bk_users.json; then
  python3 - "$DIR" <<'PY'
import json, sys, gzip
raw = json.load(open('/tmp/bk_users.json'))
rows = raw[0][list(raw[0].keys())[0]] if raw else []
with gzip.open(f'{sys.argv[1]}/auth_users.json.gz', 'wt', encoding='utf-8') as f:
    json.dump(rows, f, ensure_ascii=False)
print(f'   auth_users: {len(rows)} مستخدماً')
PY
  rm -f /tmp/bk_users.json
fi

# ═══ ④ بيانُ المحتويات ببصماتٍ — كي تُكشف أيُّ نسخةٍ فاسدة ═══
python3 - "$DIR" "$STAMP" "$REF" "$TOTAL" <<'PY'
import hashlib, json, os, sys, gzip
d, stamp, ref, total = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
files = {}
for name in sorted(os.listdir(d)):
    if name == 'MANIFEST.json':
        continue
    p = os.path.join(d, name)
    h = hashlib.sha256()
    with open(p, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    rows = None
    try:
        if name.endswith('.ndjson.gz'):
            with gzip.open(p, 'rt', encoding='utf-8') as g:
                rows = sum(1 for _ in g)
        elif name.endswith('.json.gz'):
            with gzip.open(p, 'rt', encoding='utf-8') as g:
                rows = len(json.load(g))
    except Exception:
        pass
    files[name] = {'bytes': os.path.getsize(p), 'sha256': h.hexdigest(), 'rows': rows}
man = {
    'created_utc': stamp,
    'project_ref': ref,
    'sync_rows_expected': total,
    'sync_rows_backed_up': files.get('sync_rows.ndjson.gz', {}).get('rows'),
    'note': 'نسخةٌ عبر واجهة الإدارة (HTTPS) — pg_dump محجوبٌ من الحاوية. '
            'تحتوي بياناتِ مرضى: لا تُنشر علناً.',
    'files': files,
}
with open(os.path.join(d, 'MANIFEST.json'), 'w', encoding='utf-8') as f:
    json.dump(man, f, ensure_ascii=False, indent=2)
print(f'   البيان: {len(files)} ملفاً')
PY

# ═══ ⑤ حزمةٌ واحدة ═══
TAR="$OUT_ROOT/backup_$STAMP.tar.gz"
tar -czf "$TAR" -C "$OUT_ROOT" "backup_$STAMP" || { echo "❌ تعذّرت الحزم"; exit 1; }
echo "══ ✅ تمّت: $TAR ($(stat -c%s "$TAR") بايت) ══"
echo "   🔴 سلّمها بـSaveFile فقط — فيها بياناتُ مرضى."
