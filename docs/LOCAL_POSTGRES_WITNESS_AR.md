# PostgreSQL المحلي لشاهد المرحلة4

## الحالة المثبتة

بإذن المالك «هيئ البيئة»، نُزّل PostgreSQL **17.12، Windows x64** من EDB عبر
الرابط المشار إليه في موقع PostgreSQL الرسمي. طابقت بصمة الأرشيف SHA-256
المنشورة:

`6AE2465747D38647B156AD2465B16A3E463E88E4B22BD8E154333144C7B04EF4`

أُنشئت قاعدة اختبار منفصلة، ونجح اتصال SQL فعلي وفحص UTF-8 العربي ومعاملة
إنشاء/إدراج ثم `ROLLBACK` مع إثبات غياب جدول الفحص بعدها. رُفض اتصال بلا كلمة
مرور، exit2؛ ونجح فحص SQL، exit0. **هذا فحص للبنية المحلية فقط، لا نجاح لشاهد
0136 ولا إثبات لتكافؤ Supabase.**

| الإعداد | القيمة |
|---|---|
| المضيف | `127.0.0.1` فقط |
| المنفذ | `55436` |
| قاعدة البيانات | `phase4_witness` |
| المصادقة | `scram-sha-256` |
| خدمة Windows / تعديل PATH العام | لم يحدث أي منهما |
| البيانات | لا بيانات مرضى، ولا نسخة بيانات من الإنتاج |

التثبيت المحمول وملفات القاعدة تحت:

`%LOCALAPPDATA%\Temp\opencode\postgresql-17.12-local`

هذا مجلد محلي مؤقت، وليس تثبيتاً إنتاجياً دائماً؛ قد تزيله أدوات تنظيف الجهاز.
كلمة المرور مولّدة عشوائياً ومحفوظة في `pgpass.private` خارج المستودع، بصلاحية
المستخدم الحالي وSYSTEM فقط. لا تطبعها أو تضمّنها في Git. أُزيل ملف كلمة مرور
التهيئة المؤقت بعد `initdb`.

## أوامر الإدارة على هذا الجهاز

من جذر مساحة العمل، تستخدم الأوامر سكربتاً محلياً تحت مجلد أدلة التحقق؛ هذه
الملفات محلية ولم تُنشر أو تُضمّن في commit:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .superpowers/phase4-verification/local-postgres-control.ps1 -Action Status
powershell -NoProfile -ExecutionPolicy Bypass -File .superpowers/phase4-verification/local-postgres-control.ps1 -Action Verify
powershell -NoProfile -ExecutionPolicy Bypass -File .superpowers/phase4-verification/local-postgres-control.ps1 -Action Stop
powershell -NoProfile -ExecutionPolicy Bypass -File .superpowers/phase4-verification/local-postgres-control.ps1 -Action Start
```

لا تُعد تشغيل سكربت التهيئة على مجلد بيانات قائم. لا تستخدم رابط إنتاج أو
خدمة اتصال سابقة؛ فحص الاتصال يحدد المضيف والمنفذ والقاعدة صراحةً ويمسح
متغيرات PostgreSQL الموروثة داخل عملية الفحص فقط.

لم يُظهر جرد مقابس Windows منفذ الخادم في هذه البيئة رغم نجاح الاتصال
الموثق. لذلك يفحص السكربت الإعدادات الفعلية داخل PostgreSQL: عنوان الاتصال،
`listen_addresses`، المنفذ، قواعد `pg_hba_file_rules` ومصادقة SCRAM؛ ولا يتجاوز
فحص الأمان بسبب نقص رؤية أداة جرد النظام.

## المتبقي لتشغيل الشاهد الأصيل

**زال عائق غياب برنامج PostgreSQL، لكن مخطط التطبيق الأساسي ما زال ناقصاً.**
يوثق `docs/MIGRATIONS_AUDIT_AR.md:13-21` غياب تعريفات التأسيس القديمة وحزمة
التراخيص0032–0048 عن المستودع، ومنها أساس `sync_rows` ومحفز تسلسله،
`applied_ops`، وأجزاء config/subscriptions/admins و`is_admin()`.

يلزم ملف SQL أصيل للمخطط فقط، بلا بيانات، من أرشيف موثوق. لا تكفي إعادة
ترتيب الهجرات الموجودة؛ وملف `tests/sql/phase1_bootstrap.sql` يعلن أنه بديل
اختباري، فلا يُقدَّم على أنه المخطط الحقيقي. لم يُختلق أساس بديل، ولم تُعطّل
RLS أو الحراس، ولم يُتصل بالإنتاج لجلب مخططه.

بعد توفير الأساس الأصيل، تتبع خطة الاعتماديات المحلية الموثقة في
`.superpowers/phase4-verification/local-postgres-schema-plan.md`، ثم تحقق
الأدوار وRLS والدالة قبل تشغيل شاهد0136 غير المعدل على القاعدة المحلية وحدها.

## الأدلة المحلية

- `local-postgres-download-provenance.json`: مصدر الأرشيف وبصمته، بلا أسرار.
- `local-postgres-verification.json`: نتائج SQL ورفض كلمة المرور الغائبة، مع
  `applicationSchemaReady:false` و`applicationWitnessExecuted:false` صراحةً.
- `local-postgres-smoke-*.log`: SQL الفعلي ونتيجة التراجع.

الأدلة أعلاه تحت `.superpowers/phase4-verification/`. لا ترفع المجلد كاملاً
ولا ملفات بيانات PostgreSQL أو ملف الاعتماد. لم يحدث push أو إصدار تطبيق
بسبب تهيئة البيئة المحلية.
