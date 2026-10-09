# المهارة `dental-clinic-build` — الثوابتُ والمصائد (خلاصةٌ محدَّثة 2026-09-05)

> ⚠️ **نسخةٌ مبكّرة عند م362/بناء 2304.** النسخةُ المحدَّثة حتى **م471/بناء 2408**
> هي `docs/agent-brain/01-SKILL_dental-clinic-build_AR.md`. اقرأ تلك.

> هذا ملخَّصُ المعرفة المتراكمة كما تعيش في مهارة الوكيل. التفصيلُ العمليُّ
> موزَّعٌ على: `../03-BUILD_APK_AND_WINDOWS_AR.md` (البناء) ·
> `../04-HOW_TO_CHANGE_AR.md` (التعديلُ والمصائد) · `02-MEMORIES_AR.md` (القرارات).

---

## ١) الثوابت

| البند | القيمة |
|---|---|
| المستودع | `abdulkarim994/Clinc_fultter_descktop` (**عامّ**) · فرع `main` |
| Flutter | **3.44.8 stable** (Dart 3.12.2) — مثبَّتٌ بنفس الرقم في `ci.yml` |
| الحزم | Riverpod 3 · SQLite **sqlcipher** · camera · gal · share_plus · supabase |
| Supabase | `Dentaldk` · ref `qajgqatflmiiwqznxfha` · eu-central-1 · PG 17 |
| جدولُ المزامنة | `sync_rows(user_id, entity, id, payload jsonb, clinic_id, _hlc, _deleted, _origin, server_seq, updated_at, txid)` |
| الحزمُ | `com.dental.clinic` · `.debug` · ولوحةُ التحكّم `com.dental.control` |

⚠️ `pubspec` hooks تستعمل `source: sqlcipher` — **ممنوع تغييرها** (يحرسها اختبار م83/ز)، وأيُّ تعديلٍ على `pubspec.yaml` يُعيد تشغيلَ الهوك **فيمحو زرعَ المكتبة**.

## ٢) بلا أسرارٍ يعمل كلُّ شيء — إلا ثلاثة

يعمل: التهيئةُ والتحليلُ وكاملُ الحزمة وكتابةُ الكود.
**يتعطّل فقط**: بناءُ APK الموقَّع · قوالبُ بريد Supabase · الدفعُ المباشرُ بـgit.

## ٣) الاختباراتُ على ثلاثة أثلاث · وفخُّ sqlcipher

انظر `../04-HOW_TO_CHANGE_AR.md` §٢ و§٣ — وفيهما **الجذرُ الذي اكتُشف في 2026-09-05**: الهوكُ يبصم `PATH` فيعيد تنزيلَ المكتبة عند أيِّ تغيّرٍ فيه ⇒ 455 سقوطاً كاذباً. المسارُ الثابتُ حرفياً هو العلاج.

## ٤) الرفعُ — قيدان مُجرَّبان لا منقولان

| ما يعجز عنه GitHub MCP | الدليلُ المقيس |
|---|---|
| **الثنائيات** | أيقونةٌ من 1,895 بايت رُفعت 2,528 بـbase64 و2,853 خاماً — الخادمُ يرمّز بنفسه |
| **`.github/workflows/`** | **403** من `create_or_update_file` **و**`push_files` معاً |

⇒ الثنائياتُ وملفاتُ CI عبر `agent_push.sh`. والنصوصُ العاديةُ تعمل بأيِّهما.
🔴 **لا تُشغّل `git reset --hard origin/main`** — أيقوناتٌ محلّيةٌ غيرُ مرفوعةٍ تُمحى.
**وبعد كلِّ دمج**: تحقّقُ md5 وتحقّقُ أنّ شجرةَ ما بُني تطابق شجرةَ المدموج.

## ٥) البريد — الدرسُ الذي كلّف جولتين

🔴 `PATCH /config/auth` يرجع **200** ولو كان المُرسِلُ نطاقاً لا وجودَ له ⇒ «✅ ضُبط SMTP» **ليس دليلَ وصول**.
* `POST /auth/v1/recover` يرجع **200 صامتاً** لعنوانٍ لا مستخدمَ له؛ القراءةُ المفيدةُ الوحيدة: **200 مقابل 500 لمستخدمٍ قائمٍ فعلاً**.
* مفاتيحُ Brevo ثلاثةٌ لا تتبادل: `xsmtpsib-` (SMTP) · `xkeysib-` (REST) · كلمةُ الحساب (لا شيء).
* الدليلُ المقبولُ الوحيد: سجلُّ أحداث Brevo يُظهر `delivered`.
* **الترتيبُ الإلزاميّ**: اضبط ← أرسل لعنوانٍ **خارج** صندوق المالك وأثبت الوصول ← عندها فقط `--enable-confirm`. وعكسُه **يُقفل كلَّ تسجيلٍ جديد**.

## ٦) مصائدُ الأدوات

* 🔴 **`diff` غيرُ مثبَّتة** ⇒ استعمل `md5sum`.
* 🔴 **المنفذ 587 محجوب** (خروجٌ HTTP/HTTPS فقط) — التشخيصُ عبر REST.
* **`supabase__get_advisors`** يرجع ~170 ألف حرفٍ يُحفظ في ملف — حلّلْه بـpython لا بالقراءة.
* **أدواتُ MCP تنقطع أحياناً جولةً كاملة** — أعد المحاولة.
* بياناتُ م222 على الخادم: `payload->>'test_run_id' = 'm222'` (ليست عموداً).

## ٧) لوحةُ التحكّم — تختلف عن التطبيق

لا مستودعَ لها على GitHub؛ تصل وتُسلَّم ملفاً مضغوطاً. البناء:
```bash
CLOUD_ENV=/agent/workspace/panel_secrets/cloud.env \
KEYSTORE_ENV=/agent/workspace/panel_secrets/dev_keystore.env \
bash tool/build_apk.sh
```
والتحققات: `package=com.dental.control` · `versionName` · `native-code arm64-v8a` فقط · md5 · و`unzip -l` للـzip **بلا** `.jks/.pfx/cloud.env`. وإشعاراتُها كلُّها عبر `lib/toast.dart` على الـOverlay الجذري (حارسُ مصدرٍ يمنع `showSnackBar`).
