-- تعبئة أولية (تُشغَّل مرة واحدة؛ للحسابات الكبيرة شغّلها لكل tenant على حدة)
insert into app_private.patient_directory
  (tenant_id, patient_key, display_name, norm_name, file_code, phone_norm, clinic_ids, last_activity, registered)
select s.user_id, k,
       coalesce(max(nullif(btrim(s.payload->>'name'),'')) filter (where s.entity='patients'),
                max(nullif(btrim(coalesce(s.payload->>'patient_name', s.payload->>'name')),'')), ''),
       public.norm_name(coalesce(max(nullif(btrim(s.payload->>'name'),'')) filter (where s.entity='patients'),
                max(nullif(btrim(coalesce(s.payload->>'patient_name', s.payload->>'name')),'')), '')),
       coalesce(max(nullif(s.payload->>'file_code','')),''),
       coalesce(max(nullif(public.norm_phone(s.payload->>'phone'),'')),''),
       coalesce(array_agg(distinct s.clinic_id) filter (where nullif(s.clinic_id,'') is not null),'{}'),
       coalesce(max(left(s.payload->>'date',10)),''),
       bool_or(s.entity='patients')
  from public.sync_rows s
  cross join lateral (select app_private.patient_key_of(s.entity, s.id, s.payload) as k) kk
 where s.entity in ('patients','records','prosthetics','appointments','queue_patients','debts')
   and not s._deleted and kk.k is not null
   and exists (select 1 from auth.users u where u.id = s.user_id)
 group by s.user_id, k
on conflict do nothing;

