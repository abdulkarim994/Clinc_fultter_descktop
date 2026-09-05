# تركيبُ المعرفة على وكيلٍ جديد — DENTSHINE

## ١) ما تحتاجه المهارةُ لتعمل

المهارةُ اسمُها **`dental-clinic-build`** ومعها **٨ سكربتات** (في `scripts/` بهذه الحزمة، ونسختُها المتتبَّعةُ في المستودع تحت `tool/agent/`) و**بطاقةُ بيانات اعتمادٍ بواحدٍ وعشرين حقلاً** (`02-SECRETS_AR.md`).

| السكربت | وظيفته |
|---|---|
| `setup_toolchain.sh` | تهيئةُ حاويةٍ جديدة (~10 د): JDK 17 · Flutter 3.44.8 · Android SDK 36 · بناءُ sqlcipher |
| `restore_secrets.sh` | يستعيد الأسرارَ إلى أماكنها ويتحقّق حقيقةً **بلا طبع قيمة** |
| `seed_sqlcipher.sh` | 🔴 يزرع مكتبةَ لينكس للاختبارات — يقرأ معماريةَ ELF فلا يلمس مكتباتِ أندرويد |
| `build_sqlcipher.sh` | يبني sqlcipher 4.7.0 من المصدر |
| `agent_push.sh` | دفعٌ مباشرٌ بـgit لما يعجز عنه MCP (الثنائيات · `.github/workflows/`) |
| `backup_supabase.sh` | نسخةٌ احتياطيةٌ كاملةٌ مُختبَرةُ الاستعادة (الحمايةُ الوحيدة مع إطفاء PITR) |
| `update_auth_templates.sh` · `configure_smtp.sh` | قوالبُ البريد وضبطُ SMTP |

⚠️ **مجلدُ سكربتات المهارة يختفي بين الجولات** ⇒ اجلبْه في **كلِّ** جولةٍ قبل الاستعمال.
⚠️ السكربتاتُ **بلا أيِّ قيمةٍ سرّية** (تقرأ متغيّراتِ بيئةٍ فقط) — وتحقّقْ بـ`md5sum` أنّ نسخةَ المهارة تطابق نسخةَ المستودع.

## ٢) الترتيبُ الأوّل في حاويةٍ جديدة

```bash
bash skills/dental-clinic-build/setup_toolchain.sh
git clone https://github.com/abdulkarim994/Clinc_fultter_descktop.git repo
export PATH=/agent/flutter/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export ANDROID_HOME=/agent/android-sdk JAVA_HOME=/agent/jdk
cd repo && flutter pub get
bash skills/dental-clinic-build/restore_secrets.sh      # ✅ بصمةٌ مطابقة
flutter test --no-pub test/<أيُّ اختبارِ قاعدة>          # سيفشل — مقصود
bash tool/agent/seed_sqlcipher.sh .                     # 🟢 زُرعت
flutter test --no-pub $(tr '\n' ' ' < /tmp/shard_1.txt)  # يجب أن تكون خضراء
```

## ٣) ما يجب أن يُحفظ في ذاكرة الوكيل (لا في محادثة)

اقرأ `02-MEMORIES_AR.md` واحفظ منه — بحدٍّ أدنى — هذه السبعة:

1. العقدُ التسعُ خطوات + القواعدُ الثلاث (`04-HOW_TO_CHANGE_AR.md` §١).
2. اللغةُ العربيةُ وأسلوبُ التسليم (خلاصةُ ثلاثةِ أسطر · ذكرُ أخطائك).
3. قواعدُ الأسرار الستّ (`02-SECRETS_AR.md` §٦).
4. قراراتُ المال الثابتة (م111 · م360 · م253 · حارسا الصفر).
5. فخُّ sqlcipher **وبصمةُ `PATH`**.
6. قنابلُ التاريخ في الاختبارات + الحاويةُ على EET.
7. قاعدةُ المنصّتين (م240) وأنواعُ التوأمين.

## ٤) ما لا يحتاجه الوكيلُ الجديد

* لا يحتاج أن يبني ويندوز محلياً (CI فقط).
* لا يحتاج أن يقرأ صفوفَ الخادم — التعريفاتُ والأعدادُ تكفي كلَّ حكمٍ اتُّخذ حتى اليوم.
* لا يحتاج `dart format` — ولا يجوز له تشغيلُه.
