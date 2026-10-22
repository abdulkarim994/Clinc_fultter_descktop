-- ############################################################################
-- ##                                                                        ##
-- ##   ⛔  STAGING ONLY — NEVER RUN ON PRODUCTION  ⛔                        ##
-- ##   ⛔  للتجريب فقط — ممنوعٌ منعاً باتاً على قاعدة الإنتاج  ⛔             ##
-- ##                                                                        ##
-- ##   Production project ref qajgqatflmiiwqznxfha must NEVER see this.     ##
-- ##                                                                        ##
-- ############################################################################
--
--  م-P9 — مولِّدُ بياناتٍ اصطناعيةٍ لقياس الفهارس (0114/0115) على مشروع STAGING.
--  لم يُنفَّذ على أيّ قاعدة. كلُّ الأسماء والهواتف مُولَّدةٌ حسابياً — لا
--  بيانات مرضى حقيقية.
--
--  ## التشغيل (psql باتصالٍ مباشرٍ بالقاعدة، لا SQL Editor ولا PostgREST)
--
--    -- مرةً واحدة على STAGING فقط (حارسٌ يدويّ؛ لا تُنشئه على الإنتاج أبداً):
--    create table public._perf_staging_sentinel(note text);
--
--    psql "$STAGING_DB_URL" \
--      -c "set dentshine.perf_target = 'STAGING-I-UNDERSTAND'" \
--      -c "set dentshine.perf_scale = '100000'" \
--      -f tool/perf/seed_synthetic.sql
--    -- ثم كرّر بـ 1000000 ثم 10000000 (كلُّ تشغيلٍ يضيف ما ينقص فقط —
--    -- ON CONFLICT DO NOTHING — فتشغيلُ 1M بعد 100k يكمل الفرق).
--    -- ملاحظة: psql -c ثم -f في جلسةٍ واحدة؛ أو استعمل PGOPTIONS:
--    --   PGOPTIONS="-c dentshine.perf_target=STAGING-I-UNDERSTAND -c dentshine.perf_scale=1000000"
--
--  لماذا اتصالٌ مباشر؟ محفّزُ الترخيص (trg_sync_rows_license_gate) يُعفي
--  الاتصالَ بلا request.jwt.claims؛ عبر PostgREST سيرفض المستخدمَ الوهمي.
--  ومحفّزُ bump_server_seq يملأ server_seq/txid/updated_at كالمعتاد.
--
--  ## الشكل المولَّد (للمستأجر الرئيسي، N = dentshine.perf_scale صفّاً)
--     patients      5%   (أسماء عربية مركّبة؛ 2% بأرقامٍ في الاسم)
--     records      70%   (تواريخ عبر 10 سنوات حتى 2026-10-22 — مرساةٌ ثابتة)
--     appointments 18%   (80% شواهد _deleted = true، كالإنتاج)
--     debts         5%   (ربعُها paid)
--     prosthetics   1%   expenses 1%
--  + مستأجرو ضجيجٍ (dentshine.perf_noise_tenants، افتراضي 32) بـ N/100 لكلٍّ —
--    يملؤون شرائحَ أخرى كي يكون التقسيمُ والعزلُ واقعيين.
--
--  المعرّفات الوهمية:  f0000000-0000-4000-8000-000000000001  (الرئيسي)
--                       f0000000-0000-4000-8000-0000000001xx (الضجيج)
--  لا صفّ لها في auth.users (لا FK على sync_rows.user_id).
--
--  ## التنظيف: آخر الملف (معلَّق) — احذف بالدفعات ثم VACUUM.
-- ############################################################################

\set ON_ERROR_STOP on

-- ── الحرّاس ─────────────────────────────────────────────────────────────────
do $guard$
begin
  if coalesce(current_setting('dentshine.perf_target', true), '') <> 'STAGING-I-UNDERSTAND' then
    raise exception 'REFUSED: set dentshine.perf_target = ''STAGING-I-UNDERSTAND'' (staging only)';
  end if;
  if to_regclass('public._perf_staging_sentinel') is null then
    raise exception 'REFUSED: public._perf_staging_sentinel missing — this is not a prepared STAGING db';
  end if;
  if coalesce(current_setting('request.jwt.claims', true), '') <> '' then
    raise exception 'REFUSED: run via a direct psql connection (no JWT claims)';
  end if;
  if coalesce(current_setting('dentshine.perf_scale', true), '') !~ '^[0-9]+$' then
    raise exception 'REFUSED: set dentshine.perf_scale to a positive integer (100000 / 1000000 / 10000000)';
  end if;
  if coalesce(nullif(current_setting('dentshine.perf_noise_tenants', true), ''), '32') !~ '^[0-9]{1,2}$' then
    raise exception 'REFUSED: dentshine.perf_noise_tenants must be 0..99';
  end if;
  if current_setting('dentshine.perf_scale')::bigint > 20000000 then
    raise exception 'REFUSED: perf_scale > 20M';
  end if;
end
$guard$;

-- ── مولِّدات حتمية (دوال مؤقتة في pg_temp — تزول بانتهاء الجلسة) ───────────
create or replace function pg_temp.perf_name(g bigint)
returns text language sql immutable as $f$
  select (array['محمد','أحمد','علي','عمر','خالد','يوسف','حسن','حسين','إبراهيم','سارة',
                'فاطمة','مريم','نور','ليلى','هدى','رنا','زينب','آمنة','عبد الله','عبد الرحمن'])[1 + (g % 20)::int]
      || ' ' ||
         (array['سالم','ناصر','جمال','كمال','رياض','وليد','مازن','هشام','طارق','سمير',
                'فؤاد','بسام','نبيل','عادل','منير'])[1 + ((g / 20) % 15)::int]
      || ' ' ||
         (array['الحلبي','الشامي','المصري','العلي','الخطيب','النجار','الحداد','الصباغ','العطار','الدباغ',
                'القاسم','الأحمد','الزين','السيد','الحسن','المحمد','الرفاعي','الطويل','القصير','البيطار',
                'الخياط','الحموي','الإدلبي','الحمصي','الدرعاوي','اللاذقاني','الطرطوسي','الرقاوي','الديري','الحسكاوي'])[1 + ((g / 300) % 30)::int]
      || case when g % 50 = 0 then ' ' || (1 + g % 9)::text else '' end
$f$;

create or replace function pg_temp.perf_date(g bigint, p_span int, p_shift int)
returns text language sql immutable as $f$
  -- مرساةٌ ثابتة (لا ساعة حائط) ⇒ تشغيلٌ قابلٌ للتكرار.
  select to_char(date '2026-10-22' - ((g * 7919) % p_span)::int + p_shift, 'YYYY-MM-DD')
$f$;

create or replace function pg_temp.perf_seed_batch(
  p_user uuid, p_entity text, p_from bigint, p_to bigint, p_npat bigint
) returns void language sql as $f$
  insert into public.sync_rows (user_id, entity, id, payload, clinic_id, _hlc, _deleted, _origin)
  select p_user,
         p_entity,
         case p_entity when 'patients' then 'perf-pat-' || g else 'perf-' || p_entity || '-' || g end,
         case p_entity
           when 'patients' then jsonb_build_object(
             'id', 'perf-pat-' || g,
             'name', pg_temp.perf_name(g),
             'phone', '09' || lpad(((g * 7919) % 100000000)::text, 8, '0'),
             'file_code', 'F' || g,
             'clinic', 'perf-clinic-1')
           when 'records' then jsonb_build_object(
             'patient_id', 'perf-pat-' || (1 + g % p_npat),
             'patient_name', pg_temp.perf_name(1 + g % p_npat),
             'date', pg_temp.perf_date(g, 3650, 0),
             'amount', ((g * 37) % 2000000) / 100.0,
             'payment', case when g % 3 = 0 then 'تحويل' else 'كاش' end,
             'service', 'حشو',
             'clinic', 'perf-clinic-1')
           when 'appointments' then jsonb_build_object(
             'patient_id', 'perf-pat-' || (1 + g % p_npat),
             'patient_name', pg_temp.perf_name(1 + g % p_npat),
             'date', pg_temp.perf_date(g, 730, 60),
             'time', lpad((8 + g % 10)::text, 2, '0') || ':00',
             'clinic', 'perf-clinic-1')
           when 'debts' then jsonb_build_object(
             'patient_id', 'perf-pat-' || (1 + g % p_npat),
             'name', pg_temp.perf_name(1 + g % p_npat),
             'date', pg_temp.perf_date(g, 3650, 0),
             'amount', ((g * 53) % 500000) / 100.0,
             'status', case when g % 4 = 0 then 'paid' else 'pending' end,
             'clinic', 'perf-clinic-1')
           when 'prosthetics' then jsonb_build_object(
             'patient_id', 'perf-pat-' || (1 + g % p_npat),
             'patient_name', pg_temp.perf_name(1 + g % p_npat),
             'date', pg_temp.perf_date(g, 3650, 0),
             'total', ((g * 41) % 3000000) / 100.0,
             'labValue', ((g * 17) % 500000) / 100.0,
             'labName', (array['مخبر الأمل','مخبر النور','مخبر الشفاء'])[1 + (g % 3)::int],
             'clinic', 'perf-clinic-1')
           else jsonb_build_object(                                  -- expenses
             'date', pg_temp.perf_date(g, 3650, 0),
             'amount', ((g * 29) % 300000) / 100.0,
             'category', (array['مواد','رواتب','إيجار','كهرباء'])[1 + (g % 4)::int],
             'clinic', 'perf-clinic-1')
         end,
         'perf-clinic-1',
         -- صيغة HLC تقريبية (ms:counter:node) — كافية للقياس؛ لا يمرّ بها apply_changes.
         (1760000000000 + g)::text || ':0:perf',
         case when p_entity = 'appointments' then (g % 5) <> 0   -- 80% شواهد
              else (g % 100) = 0 end,                           -- 1% شواهد
         'perf-seed'
    from generate_series(p_from, p_to) g
  on conflict (user_id, entity, id) do nothing
$f$;

-- ── التوليد بالدفعات (COMMIT لكلّ دفعة — يتطلّب autocommit في psql) ─────────
do $seed$
declare
  v_n      bigint := current_setting('dentshine.perf_scale')::bigint;
  v_noise  int    := coalesce(nullif(current_setting('dentshine.perf_noise_tenants', true), ''), '32')::int;
  v_batch  bigint := 50000;
  v_ents   text[]    := array['patients','records','appointments','debts','prosthetics','expenses'];
  v_share  numeric[] := array[0.05, 0.70, 0.18, 0.05, 0.01, 0.01];
  v_user   uuid;
  v_scale  bigint;
  v_npat   bigint;
  v_cnt    bigint;
  v_i      bigint;
  t        int;
  e        int;
begin
  for t in 0 .. v_noise loop
    if t = 0 then
      v_user  := 'f0000000-0000-4000-8000-000000000001';
      v_scale := v_n;
    else
      v_user  := ('f0000000-0000-4000-8000-0000000001' || lpad(t::text, 2, '0'))::uuid;
      v_scale := greatest(v_n / 100, 100);
    end if;
    v_npat := greatest(1, round(v_scale * v_share[1])::bigint);
    for e in 1 .. array_length(v_ents, 1) loop
      v_cnt := greatest(1, round(v_scale * v_share[e])::bigint);
      v_i := 1;
      while v_i <= v_cnt loop
        perform pg_temp.perf_seed_batch(v_user, v_ents[e], v_i, least(v_i + v_batch - 1, v_cnt), v_npat);
        commit;
        v_i := v_i + v_batch;
      end loop;
      raise notice 'tenant % entity % rows %', t, v_ents[e], v_cnt;
    end loop;
  end loop;
end
$seed$;

vacuum (analyze) public.sync_rows;

-- ── تقرير الحجم ─────────────────────────────────────────────────────────────
select pg_size_pretty(sum(pg_table_size(i.inhrelid)))   as table_size,
       pg_size_pretty(sum(pg_indexes_size(i.inhrelid))) as indexes_size,
       sum(c.reltuples)::bigint                          as est_rows
  from pg_inherits i join pg_class c on c.oid = i.inhrelid
 where i.inhparent = 'public.sync_rows'::regclass;

-- ── التنظيف (STAGING) — أزل التعليق عند الحاجة ──────────────────────────────
-- do $clean$
-- declare
--   n bigint;
--   v_ids uuid[] := array(
--     select 'f0000000-0000-4000-8000-000000000001'::uuid
--     union all
--     select ('f0000000-0000-4000-8000-0000000001' || lpad(t::text, 2, '0'))::uuid
--       from generate_series(1, 99) t);
-- begin
--   if to_regclass('public._perf_staging_sentinel') is null then
--     raise exception 'REFUSED: not staging';
--   end if;
--   loop
--     -- بالمفتاح الأساسي لا بـ ctid (ctid غير فريد عبر الشرائح).
--     delete from public.sync_rows s
--      using (select user_id, entity, id from public.sync_rows
--              where user_id = any(v_ids) limit 50000) k
--      where s.user_id = k.user_id and s.entity = k.entity and s.id = k.id;
--     get diagnostics n = row_count;
--     commit;
--     exit when n = 0;
--   end loop;
-- end
-- $clean$;
-- vacuum (analyze) public.sync_rows;
