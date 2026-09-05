-- شاهدُ 0095 (B-07) — رصيدُ الحذف المكرَّر لا يُنتج نمواً فوق السقف.
--  التهيئة: حسابٌ فعّالٌ عندَ سقفِه (max_clinics = عددُ عياداته)، ثم دفعةٌ
--  فيها **طلبُ حذفٍ مكرَّرٌ لعيادةٍ واحدة** + إضافتان. الرصيدُ الصحيح = 1
--  ⇒ إضافةٌ تُقبل والثانيةُ تُرفض. وقبل الإصلاح كان الرصيد 2 فتُقبل الاثنتان.
do $$
declare
  u uuid; v_names jsonb; n int; del_id text; res jsonb;
  a1 text; a2 text; rej int;
begin
  select s.user_id into u from public.subscriptions s
   where not exists (select 1 from public.admins ad where ad.user_id = s.user_id)
     and coalesce(jsonb_array_length(public.clinic_names(s.user_id)),0) >= 2
   order by coalesce(jsonb_array_length(public.clinic_names(s.user_id)),0) desc limit 1;
  v_names := public.clinic_names(u);
  n := jsonb_array_length(v_names);
  -- الحسابُ عند سقفه بلا قائمةٍ نشطةٍ مقيّدة (لا نخلط مع B-05/B-06)
  update public.subscriptions
     set status='active', expires_at=now()+interval '30 days',
         limits_override = (coalesce(limits_override,'{}'::jsonb) - 'active_clinics')
           || jsonb_build_object('max_clinics', n)
   where user_id = u;
  -- صفُّ عيادةٍ حيٌّ نحذفه (نأخذ أوّلَ اسمٍ فعليّ)
  select r.id into del_id from public.sync_rows r
   where r.user_id = u and r.entity='settings' and r.id like 'cfg:l:clinics:%'
     and coalesce(r._deleted,false) = false
   order by r.id limit 1;
  if del_id is null then raise exception 'WITNESS_SETUP: لا صفَّ عيادةٍ حيّ'; end if;

  perform set_config('request.jwt.claims', json_build_object('sub',u,'role','authenticated')::text, true);
  perform set_config('role','authenticated', true);

  a1 := 'cfg:l:clinics:w07a-' || substr(gen_random_uuid()::text,1,8);
  a2 := 'cfg:l:clinics:w07b-' || substr(gen_random_uuid()::text,1,8);
  res := public.apply_changes(jsonb_build_array(
    -- طلبُ حذفٍ مكرَّرٌ لنفس الهدف (رصيدٌ واحدٌ لا اثنان)
    jsonb_build_object('op_id','w07-d1','entity','settings','id',del_id,'action','delete',
      'row', jsonb_build_object('id',del_id,'_hlc',((extract(epoch from now())*1000)::bigint)::text||':0101')),
    jsonb_build_object('op_id','w07-d2','entity','settings','id',del_id,'action','delete',
      'row', jsonb_build_object('id',del_id,'_hlc',((extract(epoch from now())*1000)::bigint)::text||':0102')),
    jsonb_build_object('op_id','w07-a1','entity','settings','id',a1,
      'row', jsonb_build_object('id',a1,'value','عيادة أ','_hlc',((extract(epoch from now())*1000)::bigint)::text||':0103')),
    jsonb_build_object('op_id','w07-a2','entity','settings','id',a2,
      'row', jsonb_build_object('id',a2,'value','عيادة ب','_hlc',((extract(epoch from now())*1000)::bigint)::text||':0104'))
  ));
  select count(*) into rej
    from jsonb_array_elements(res->'results') e
   where e.value ? 'rejected';
  raise exception 'WITNESS_0095 · عياداتٌ=% سقف=% · مرفوضاتٌ=% · النتائج=%',
    n, n, rej, (res->'results')::text;
end $$;
