-- التراجع الكامل (يعيد المهمة 10 money-snapshots-15m كما كانت: schedule */15 * * * *، active=true)
select cron.alter_job(job_id := 10, active := true);
-- (لا حاجة لإعادة إنشاء المهمة: لم تُحذف؛ command الأصلي: select public.build_money_snapshots(24); )
