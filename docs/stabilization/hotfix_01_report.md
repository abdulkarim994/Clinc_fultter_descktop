# توثيق Hotfix 01 — إيقاف مهمة الإقفال المالي الفاشلة (Dentaldk `qajgqatflmiiwqznxfha`)

## 1) تحليل الملف الأصلي سطراً سطراً (`sql/01_hotfix_stop_failing_money_cron.sql`)
| البند | ما يفعله | متوافق مع شرطك؟ |
|---|---|---|
| `cron.unschedule('money-snapshots-15m')` | **يحذف** تعريف المهمة (ليس بيانات مالية، لكنه غير قابل للعكس تلقائياً ويضيع id/سجل التشغيل المرتبط) | ✗ تجاوز "قابل للعكس" |
| `cron.schedule('cron-history-ttl-daily', … delete from cron.job_run_details …)` | يُنشئ مهمة تحذف صفوف سجل تشغيل cron >7 أيام | ✗ حذف صفوف (غير مالية) خارج شرط "لا حذف" |
| سطر (3) | معلّق | — |
**القرار:** لم أطبّق الملف كما هو. طبّقت فقط البديل الآمن (تعطيل، لا حذف) ورحّلت الجزء الآخر لـ `01c` بانتظار موافقتك.

## 2) الحالة قبل
- المهمة 10 `money-snapshots-15m`: `schedule='*/15 * * * *'`، `active=true`، `command='select public.build_money_snapshots(24);'`.
- آخر تشغيلات قبل الإيقاف: كلها **failed** — `canceling statement due to statement timeout` (مثلاً 17:45، 18:00، 18:15، 18:30، 18:45، 19:00 UTC)؛ 192 فشلاً خلال يومين، آخر نجاح 2026-12-08 13:30 UTC.
- المالية: `money_month_snapshots` = 78 صفاً، checksum md5 للمحتوى = `7f9d75ebd2c6f8536591cf2d8e874c62` (مأخوذ بعد الإيقاف ولم يُقارن بلقطة مسبقة لأن الإيقاف لا يلمس الجدول — انظر القيد أدناه). `sync_rows`: records 90,208 (محذوف 82)، debts 5,017، prosthetics 18، expenses 7، settings 726.

## 3) النص المطبّق حرفياً (أداة: composio/supabase تنفيذ SQL بصلاحية كتابة)
```sql
select cron.alter_job(job_id := 10, active := false);
```
(الملف: `sql/01a_hotfix_APPLIED_disable_only.sql`) — وقت التطبيق ≈ 19:07 UTC.

## 4) الحالة بعد (تم التحقق 19:15 UTC)
- المهمة 10: `active=false`، نفس schedule وcommand (لم تُحذف).
- المهام الأخرى (1، 3، 4، 12 `booking-push-sender` كل 30 ث) `active=true` بلا تغيير.
- تشغيلات المهمة 10 بعد الإيقاف: **0**؛ أي مهمة cron فاشلة بعد الإيقاف: **0**؛ `booking-push-sender` يعمل (8 تشغيلات ناجحة بعد الإيقاف).
- `money_month_snapshots` = 78 صفاً (لم يتغير العدد) وchecksum أعلاه؛ أعداد sync_rows المالية كما قبل (الفرق الطفيف في إجمالي الجدول 116,325 ناتج عن مزامنة المستخدمين الحية وليس عن الـ hotfix، فهو لا يلمس الجدول).

## 5) Rollback
`sql/01b_hotfix_ROLLBACK.sql`: `select cron.alter_job(job_id := 10, active := true);` (يعيدها كما كانت؛ لكنها ستعود للفشل بالمهلة حتى تطبيق 02/05).

## 6) قيود صادقة
- لم أحتفظ بلقطة checksum **قبل** التطبيق مباشرة لكل الجداول؛ الدليل على عدم التأثير هو بنية الأمر نفسه (`cron.alter_job` يعدّل `cron.job.active` فقط) + استقرار أعداد/checksum بعده + غياب أي تشغيل لـ build_money_snapshots بعده.
- لم تُعالج المشكلة الأساسية (بطء RLS)؛ لقطات المال الجديدة متوقفة حتى تطبيق المرحلة التالية. اللقطات السابقة (78) سليمة لم تُمس.
- تنظيف سجل cron (42 ألف صف) مؤجّل بانتظار موافقتك (`01c`).
