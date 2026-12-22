set local lock_timeout = '5s';

create table if not exists app_private.patient_directory (
  tenant_id        uuid not null references auth.users(id) on delete cascade,
  patient_key      text not null,              -- patient_id إن وجد، وإلا 'n:'||norm_name
  display_name     text not null default '',
  norm_name        text not null default '',
  file_code        text not null default '',
  phone_norm       text not null default '',
  clinic_ids       text[] not null default '{}',
  last_activity    text not null default '',   -- 'YYYY-MM-DD' (نفس صيغة payload.date)
  registered       boolean not null default false,  -- له صف في كيان patients
  updated_at       timestamptz not null default now(),
  primary key (tenant_id, patient_key)
);
-- القائمة الافتراضية: الأحدث نشاطاً أولاً
create index if not exists patient_directory_activity on app_private.patient_directory (tenant_id, last_activity desc, patient_key);
-- البحث: بادئة/تطابق + احتواء/تشابه
create index if not exists patient_directory_name_c   on app_private.patient_directory (tenant_id, norm_name collate "C", patient_key);
create index if not exists patient_directory_name_trgm on app_private.patient_directory using gin (norm_name extensions.gin_trgm_ops);
create index if not exists patient_directory_phone    on app_private.patient_directory (tenant_id, phone_norm) where phone_norm <> '';
create index if not exists patient_directory_file     on app_private.patient_directory (tenant_id, upper(file_code) collate "C") where file_code <> '';
create index if not exists patient_directory_clinics  on app_private.patient_directory using gin (clinic_ids);
alter table app_private.patient_directory enable row level security;
revoke all on app_private.patient_directory from public, anon, authenticated;

-- مفتاح المريض الموحد من أي صف
create or replace function app_private.patient_key_of(p_entity text, p_id text, p jsonb)
returns text language sql immutable set search_path = '' as $$
  select case
    when p_entity = 'patients' then p_id
    when nullif(btrim(p->>'patient_id'),'') is not null then btrim(p->>'patient_id')
    when nullif(public.norm_name(coalesce(p->>'patient_name', p->>'name')),'') is not null
      then 'n:'||public.norm_name(coalesce(p->>'patient_name', p->>'name'))
  end;
$$;

-- صيانة الدليل (upsert رخيص — لا يعيد حساب المجاميع)
create or replace function app_private.patient_directory_touch()
returns trigger language plpgsql security definer set search_path = '' as $$
declare k text; nm text; act text;
begin
  if new.entity not in ('patients','records','prosthetics','appointments','queue_patients','debts') then
    return new; end if;
  begin  -- صيانة الدليل لا يجوز أن تُفشل كتابة مزامنة
  k := app_private.patient_key_of(new.entity, new.id, new.payload);
  if k is null then return new; end if;
  if new.entity = 'patients' and new._deleted then
    update app_private.patient_directory set registered=false, updated_at=now()
     where tenant_id=new.user_id and patient_key=k;
    return new;
  end if;
  if new._deleted then return new; end if;   -- حذف سجل لا يحذف المريض؛ التنظيف بالمهمة الليلية
  nm  := coalesce(nullif(btrim(new.payload->>'patient_name'),''), nullif(btrim(new.payload->>'name'),''), '');
  act := coalesce(nullif(left(new.payload->>'date',10),''), '');
  insert into app_private.patient_directory as d
    (tenant_id, patient_key, display_name, norm_name, file_code, phone_norm, clinic_ids, last_activity, registered)
  values (new.user_id, k, nm, public.norm_name(nm),
          coalesce(new.payload->>'file_code',''), public.norm_phone(new.payload->>'phone'),
          case when nullif(new.clinic_id,'') is null then '{}'::text[] else array[new.clinic_id] end,
          act, new.entity='patients')
  on conflict (tenant_id, patient_key) do update set
    display_name = case when new.entity='patients' or d.display_name='' then excluded.display_name else d.display_name end,
    norm_name    = case when new.entity='patients' or d.norm_name=''    then excluded.norm_name    else d.norm_name end,
    file_code    = case when excluded.file_code<>'' then excluded.file_code else d.file_code end,
    phone_norm   = case when excluded.phone_norm<>'' then excluded.phone_norm else d.phone_norm end,
    clinic_ids   = case when excluded.clinic_ids <@ d.clinic_ids then d.clinic_ids
                        else (select array_agg(distinct x) from unnest(d.clinic_ids||excluded.clinic_ids) x) end,
    last_activity= greatest(d.last_activity, excluded.last_activity),
    registered   = d.registered or excluded.registered,
    updated_at   = now();
  exception when others then
    raise warning 'patient_directory_touch failed: %', sqlerrm;
  end;
  return new;
end;
$$;
drop trigger if exists patient_directory_after_write on public.sync_rows;
create trigger patient_directory_after_write
  after insert or update on public.sync_rows
  for each row execute function app_private.patient_directory_touch();
revoke all on function app_private.patient_directory_touch() from public,anon,authenticated;

-- ---------------------------------------------------------------------------
-- RPC 1: الصفحة الافتراضية (20 ثم 20 …) — keyset على (last_activity desc, patient_key)
-- ---------------------------------------------------------------------------
create or replace function public.list_patients_page(
  p_clinic text default null, p_after_activity text default null, p_after_key text default null,
  p_limit integer default 20)
returns table(patient_key text, name text, file_code text, clinic_ids text[], last_activity text, registered boolean)
language plpgsql stable security definer set search_path = '' as $$
declare v_tenant uuid := app_private.my_tenant(); v_cl text[] := app_private.my_clinics();
        lim integer := greatest(1, least(coalesce(p_limit,20), 50));
begin
  if v_tenant is null then return; end if;
  -- عضو العيادة يرى فقط من تقاطعت clinic_ids مع عياداته (نفس قاعدة can_see_row للمرضى)
  return query
  select d.patient_key, d.display_name, d.file_code, d.clinic_ids, d.last_activity, d.registered
    from app_private.patient_directory d
   where d.tenant_id = v_tenant
     and (v_cl is null or d.clinic_ids && v_cl)
     and (p_clinic is null or p_clinic = any(d.clinic_ids))
     and (p_after_key is null
          or d.last_activity < p_after_activity
          or (d.last_activity = p_after_activity and d.patient_key > p_after_key))
   order by d.last_activity desc, d.patient_key
   limit lim;
end;
$$;

-- ---------------------------------------------------------------------------
-- RPC 2: البحث بالاسم/الهاتف/رقم الملف بنفس سلوك الصفحات
--   ترتيب: 0 تطابق تام · 1 بادئة · 2 احتواء · 3 تشابه (trigram)  ثم الاسم ثم المفتاح
-- ---------------------------------------------------------------------------
create or replace function public.search_patients_page(
  p_q text, p_clinic text default null,
  p_after_bucket integer default null, p_after_name text default null, p_after_key text default null,
  p_limit integer default 20)
returns table(patient_key text, name text, file_code text, clinic_ids text[], last_activity text, bucket integer, sort_name text)
language plpgsql stable security definer set search_path = '' as $$
declare v_tenant uuid := app_private.my_tenant(); v_cl text[] := app_private.my_clinics();
        q text := public.norm_name(p_q); qd text := public.norm_phone(p_q); qc text := upper(btrim(coalesce(p_q,'')));
        lim integer := greatest(1, least(coalesce(p_limit,20), 50));
begin
  if v_tenant is null or char_length(btrim(coalesce(p_q,''))) < 2 then return; end if;
  perform set_config('pg_trgm.similarity_threshold', '0.35', true);
  return query
  with m as (
    select d.*,
           case when d.norm_name = q or (char_length(qd)>=3 and d.phone_norm = qd) or upper(d.file_code) = qc then 0
                when d.norm_name like q||'%' or d.norm_name like '% '||q||'%' or upper(d.file_code) like qc||'%' then 1
                when d.norm_name like '%'||q||'%' or (char_length(qd)>=3 and d.phone_norm like '%'||qd||'%') then 2
                else 3 end as b
      from app_private.patient_directory d
     where d.tenant_id = v_tenant
       and (v_cl is null or d.clinic_ids && v_cl)
       and (p_clinic is null or p_clinic = any(d.clinic_ids))
       and ( d.norm_name like '%'||q||'%'
          or (char_length(q) >= 3 and d.norm_name operator(extensions.%) q)
          or (char_length(qd) >= 3 and d.phone_norm like '%'||qd||'%')
          or (qc <> '' and upper(d.file_code) like qc||'%') )
  )
  select m.patient_key, m.display_name, m.file_code, m.clinic_ids, m.last_activity, m.b, m.norm_name
    from m
   where p_after_key is null
      or (m.b, m.norm_name collate "C", m.patient_key collate "C")
         > (p_after_bucket, p_after_name collate "C", p_after_key collate "C")
   order by m.b, m.norm_name collate "C", m.patient_key collate "C"
   limit lim;
end;
$$;

revoke all on function public.list_patients_page(text,text,text,integer),
  public.search_patients_page(text,text,integer,text,text,integer) from public, anon;
grant execute on function public.list_patients_page(text,text,text,integer),
  public.search_patients_page(text,text,integer,text,text,integer) to authenticated;

-- الملف الكامل عند الفتح فقط: استخدم الدالة القائمة fetch_patient_history_v2(p_key, p_name, …)
-- (مرقّمة بالمؤشر أصلاً) — لا حاجة لدالة جديدة.

