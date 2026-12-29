#!/usr/bin/env bash
# بناء APK لوحة التحكم — الطريقة الوحيدة المعتمدة للبناء.
#
# لماذا سكربت؟ البناء اليدوي نسي مرة تمرير مفاتيح السحابة (v1.0.7 الأولى
# خرجت «بناءً بلا إعداد سحابي») — هذا السكربت يجعل النسيان مستحيلاً:
# يرفض العمل إن غاب أي متغير، ويجمع التوقيع والمفاتيح والبناء في أمر واحد.
#
# الاستخدام:  tool/build_apk.sh
# البيئة (اختياري):
#   CLOUD_ENV     مسار ملف مفاتيح السحابة   (افتراضي: ../tool/cloud.env)
#   KEYSTORE_ENV  مسار ملف مخزن التوقيع     (افتراضي: ../tool/dev_keystore.env)
# الملفان خارج المستودع عمداً — لا أسرار في أي ZIP.
set -euo pipefail
cd "$(dirname "$0")/.."

CLOUD_ENV="${CLOUD_ENV:-../tool/cloud.env}"
KEYSTORE_ENV="${KEYSTORE_ENV:-../tool/dev_keystore.env}"

for f in "$CLOUD_ENV" "$KEYSTORE_ENV"; do
  [[ -f "$f" ]] || { echo "✗ ملف البيئة غير موجود: $f" >&2; exit 1; }
done

set -a
# shellcheck disable=SC1090
source "$CLOUD_ENV"
# shellcheck disable=SC1090
source "$KEYSTORE_ENV"
set +a

: "${SUPABASE_URL:?SUPABASE_URL غائب في $CLOUD_ENV}"
: "${SUPABASE_ANON_KEY:?SUPABASE_ANON_KEY غائب في $CLOUD_ENV}"
: "${DENTAL_DEV_STORE_PASSWORD:?DENTAL_DEV_STORE_PASSWORD غائب في $KEYSTORE_ENV}"

flutter build apk --release \
  --target-platform android-arm64 --split-per-abi \
  --dart-define=SUPABASE_URL="$SUPABASE_URL" \
  --dart-define=SUPABASE_ANON_KEY="$SUPABASE_ANON_KEY"

APK=build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
# فحص ذاتي: عنوان السحابة مُضمَّن فعلاً في ثنائية Dart (وإلا فالبناء أعمى).
# (grep -c لا -q: القطع المبكر يرسل SIGPIPE لـ unzip فيكذب pipefail علينا.)
HOST="${SUPABASE_URL#https://}"; HOST="${HOST%%/*}"
unzip -p "$APK" lib/arm64-v8a/libapp.so | grep -c "$HOST" >/dev/null \
  || { echo "✗ البناء خرج بلا إعداد سحابي — راجع cloud.env" >&2; exit 1; }
echo "✓ بناء موقَّع ومتصل بالسحابة: $APK"
