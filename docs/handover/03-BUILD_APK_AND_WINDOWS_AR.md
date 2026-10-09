# بناءُ APK وويندوز — الأوامرُ الحرفيةُ والتحققات (محدَّثٌ 2026-10-08 · م471 · بناء 2408)

> **ما تغيّر عن نسخة م362/بناء 2304:** رقمُ البناء صار **2408** (`HEAD = eb71f88`
> · 2026-09-29)، وملفاتُ الاختبار **433** (كانت 359)، وهجراتُ الخادم مطبَّقةٌ حتى
> **`0096`** و`0097` (و`0097` **مطبَّقةٌ** — تحقّقٌ حيٌّ 2026-10-08)، وحزمةُ البلوتوث **نُزعت** (م386/ب —
> راجع §٥). الأوامرُ أدناه نفسُها صالحةٌ — بدّل رقمَ البناء فقط.
>
> ⚠️ **الأمثلةُ تستعمل `2409`** (= التالي بعد 2408). دائماً اقرأ
> `tool/build_number.txt` وزدْه، ولا تُعِد رقماً سابقاً.

---

## ٠) قبل أيِّ بناء — البيئة

```bash
# 🔴 مسارٌ ثابتٌ حرفياً (السببُ في §٤ من 04-HOW_TO_CHANGE_AR.md)
export PATH=/agent/flutter/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export ANDROID_HOME=/agent/android-sdk JAVA_HOME=/agent/jdk
cd /agent/workspace/repo
```

⚠️ **الحاويةُ تُعيد ضبطَ مجلد العمل بين الأوامر** — ضع `cd` في **كلِّ** أمر.
⚠️ **رقمُ البناء يتزايد ولا يعود.** مصدرُه الوحيد `tool/build_number.txt`.

---

## ١) بناءُ APK — الترتيبُ إلزاميّ

```bash
# ① تطهيرُ المخبأ: الزرعُ والبناءُ يتنازعان نفسَ المجلد
rm -rf .dart_tool/hooks_runner build && flutter pub get

# ② الأسرارُ في البيئة — و`dev_keystore.env` لازمةٌ **حتى لبناء الإصدار**
#    (Gradle يقيّم كتلةَ توقيع التطوير عند الإعداد فيفشل في 10 ثوانٍ بدونها)
set -a; source tool/cloud.env; source tool/dev_keystore.env; set +a

# ③ البناء — arm64 وحدَه (يوفّر الذاكرة: 4 غ + swap 6 غ) وفي المقدّمة
#    (البناءُ الخلفيُّ يموت مع الجلسة)
timeout 590 flutter build apk --release --split-per-abi \
  --target-platform android-arm64 \
  --build-number=2409 --build-name=1.0.2409 \
  --dart-define=BUILD_DATE="$(date -u +%Y-%m-%d)" \
  --dart-define=SUPABASE_URL="$SUPABASE_URL" \
  --dart-define=SUPABASE_ANON_KEY="$SUPABASE_ANON_KEY" \
  --dart-define=R2_WORKER="${R2_WORKER:-}" \
  --dart-define=PHONE_IDENTITY="${PHONE_IDENTITY:-1}" \
  --dart-define=COLD_FETCH="${COLD_FETCH:-1}" \
  --dart-define=GOOGLE_WEB_CLIENT_ID="${GOOGLE_WEB_CLIENT_ID:-}" \
  --obfuscate --split-debug-info=build/symbols

# ④ أرشفةُ الرموز — إلزاميةٌ مع كلِّ بناء (انظر §٣)
tar -czf build/symbols_2409.tar.gz -C build symbols
```

الناتج: `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk` — نحو **290–400 ثانية**.

**وللنسخة التجريبية** (`com.dental.clinic.debug` بمخزن التطوير) — عبر السكربت الجاهز:
```bash
ORG_GRADLE_PROJECT_trialSuffix=true bash ./tool/build_cloud.sh trial 2409
```
⚠️ `bash` لازمة (بلا صلاحيةِ تنفيذٍ ⇒ الرمز 126).

### 🔴 التحققاتُ الخمسُ الإلزاميةُ قبل أيِّ تسليم

```bash
APK=build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
BT=$(ls -d $ANDROID_HOME/build-tools/* | sort -V | tail -1)
$BT/aapt dump badging $APK | grep -oE "versionCode='[0-9]+' versionName='[^']+'"   # ①
$BT/aapt dump badging $APK | grep -oE "^package: name='[^']+'"                      # ②
$BT/apksigner verify --print-certs $APK | grep -i SHA-1                             # ③
unzip -p $APK lib/arm64-v8a/libsqlcipher.so | dd bs=1 skip=18 count=2 2>/dev/null \
  | od -An -tx1 | tr -d ' \n'                                                       # ④
md5sum $APK ; stat -c%s $APK                                                        # ⑤
git write-tree ; git rev-parse origin/main^{tree}   # ⑥ ما بُني == ما دُمج
```

| # | المتوقَّع |
|---|---|
| ① | `versionName = 1.0.<N>` و`versionCode = 2000 + N` لشريحة arm64 |
| ② | `com.dental.clinic` (إصدار) أو `com.dental.clinic.debug` (تجريبيّ) |
| ③ | SHA-1 `9eef65b8d7fa2de6…` (الإصدار) أو `0177de51…` (التطوير) |
| ④ | **`b700` = AArch64 سليمة** · و`3e00` = x86-64 ⇒ **حزمةٌ معطوبة تُعطي شاشةً رمادية** |
| ⑤ | نُثبت البصمةَ والحجمَ في التقرير |
| ⑥ | الشجرتان **متطابقتان** — وإلا فقد بُنيَ شيءٌ غيرُ المدموج |

**سابقةٌ محفورة**: حزمةُ 2180 شُحنت بمكتبة x86-64 ⇒ شاشةٌ رمادية عند الإقلاع. التحقّقُ ④ وُلد من تلك الحادثة.

### فخُّ أوّلِ بناءٍ في حاويةٍ جديدة (مقيس)
أوّلُ `assembleRelease` ينزّل **NDK 28.2 (2.2 غ.ب)** وCMake، وقد سقط الـdaemon بعد **7,260 ثانية** برسالةٍ مضلِّلة «Gradle build daemon disappeared». **ليس خطأَ كود** — إعادةُ التشغيل بعد اكتمال التنزيل انتهت في 350 ثانية. لا تُعدّل `gradle.properties`.

---

## ٢) بناءُ ويندوز

🔴 **لا يُبنى في حاوية الوكيل أبداً** — الحاويةُ لينكس، وويندوز يستلزم MSVC. المسارُ الوحيد:

| البند | القيمة |
|---|---|
| الملف | `.github/workflows/windows-build.yml` |
| الزناد | دفعٌ إلى `main` (أو تشغيلٌ يدويّ) |
| الناتج | أثريُّ `dental-windows-release` (يُحفظ 30 يوماً) |
| التصليب | `--obfuscate --split-debug-info` مثلَ الأندرويد + أرشفةُ `symbols_windows_<N>.tar.gz` |

```bash
# محلياً على جهاز ويندوز (إن أردتَ بلا CI)
set -a && . tool/cloud.env && set +a
bash ./tool/build_cloud.sh windows 2409
```

⚠️ **CI مجمَّدٌ حالياً**: علامةُ «Artifact storage quota has been hit» تبقى **6–12 ساعة** بعد تحرير المساحة (يُعاد الحساب دورياً) — رفعُ الأثريات يفشل وإن كانت المساحةُ فارغة. لا إصلاحَ سوى الانتظار ثم إعادة التشغيل. ولذلك تُدمج الأبوابُ يدوياً اليومَ بموافقة المالك مع التحقّق ⑥ أعلاه.

⚠️ **وعند قراءة نتيجة CI**: اقرأ خلاصةَ **كلِّ خطوةٍ** لا لونَ التشغيل — `cancelled` و`skipped` ليستا `success`، وكلتاهما تمرّ صامتةً إن نظرتَ إلى الرأس وحدَه (وقعت فعلاً: الحزمةُ أُلغيت بمهلة 25 دقيقة فتُخطّي البناءان تبعاً لها وبدا التشغيلُ ماضياً بلا فحص).

---

## ٣) 🔴 أرشفةُ رموز التعمية — إلزاميةٌ مع كلِّ بناء

`--obfuscate` يستبدل أسماءَ الدوالِّ برموزٍ قصيرة، و`build/symbols` يحمل خريطةَ العكس — **وهي خاصّةٌ ببناءٍ واحدٍ والبناءُ التالي يدهسها**. فخريطةٌ ضاعت ⇒ أخطاءُ ذلك البناء تصل بمواضعَ طلاسمَ إلى الأبد.

```bash
flutter symbolize -i <ملف_الأثر> -d build/symbols_<N>/app.android-arm64.symbols
```

---

## ٤) نسختا الإصدار والتجريب — الفرقُ العمليّ

| | `trial` | `release` |
|---|---|---|
| اسمُ الحزمة | `com.dental.clinic.debug` | `com.dental.clinic` |
| المفتاح | مخزنُ التطوير | مفتاحُ الإصدار |
| لمن | الاختبارُ الداخلي | الأصدقاء/المستخدمون |

الانتقالُ بينهما يستلزم **حذفَ التطبيق وإعادةَ تثبيته** (اسمُ حزمةٍ مختلف)، والبياناتُ تعود من الخادم بتسجيل الدخول.

---

## ٥) 🔴 لا تُضِف حزمةً فيها كودٌ أصليٌّ بلا بناء APK (م386/ب)

`flutter_reactive_ble` (طباعةٌ بلوتوث) **نُزعت** لأنّ وحدتَها `reactive_ble_mobile`
مُصرَّفةٌ على **SDK 33** والـAndroidX المشحون يشترط **34+** ⇒ Gradle يُسقط البناءَ
كلَّه، وتجاوزُ `compileSdk` للملحق وحدَه جُرِّب وفشل.

> 🔴 **القاعدة**: `analyze = 0` والحزمةُ الاختباريةُ خضراءُ **لا تعنيان** أنّ
> الحزمةَ مقبولة — الفشلُ في طبقة **Gradle لا Dart**. أيُّ حزمةٍ فيها كودٌ
> أصليٌّ **تُبنى بها APK** قبل قبولها.

وميزةُ فكِّ QR تستعمل `zxing2` (**Dart نقيّةٌ بلا كودٍ أصليّ**، تُختبر داخل
`flutter test`) بدل `mobile_scanner` الأصلية التي لا تُختبر في الحاوية.

⚠️ وأيُّ تعديلٍ على `pubspec.yaml` يُعيد تشغيلَ هوك `sqlite3` **فيمحو زرعَ
`libsqlcipher`** ⇒ أعِد الزرعَ بعده (`tool/agent/seed_sqlcipher.sh`).
