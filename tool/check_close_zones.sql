-- Only for the isolated finance_phase3_ci fixture, rolled back even on success.
begin;
do $$ declare
  t uuid:=auth.uid();
  r jsonb;
begin
 if current_database()<>'finance_phase3_ci' then raise exception 'disposable fixture only'; end if;
 if has_function_privilege('anon','public.clinic_close_settings(text,text,uuid)','execute') or
    has_function_privilege('authenticated','app_private.money_capture_clinics(uuid,text,timestamptz)','execute') then
   raise exception 'incorrect grants';
 end if;
 begin
  perform public.clinic_close_settings('c:A','Mars/A',t);
  raise exception 'invalid zone accepted';
 exception when invalid_parameter_value then null; end;
 begin
  perform public.clinic_close_settings('c:A','Asia/Tokyo',gen_random_uuid());
  raise exception 'wrong owner accepted';
 exception when insufficient_privilege then null; end;
 r:=public.clinic_close_settings('c:A','Asia/Tokyo',t);
 r:=public.clinic_close_settings('c:B','America/New_York',t);
 if r->'zones'->>'c:A' is distinct from 'Asia/Tokyo' or
    app_private.money_center_live_from(t,'2025-01-05 07:59:59+00')<>'2024-12' or
    app_private.money_center_live_from(t,'2025-01-05 08:00:00+00')<>'2025-01' or
    app_private.money_center_live_from(t,'2025-07-05 07:00:00+00')<>'2025-07' or
    app_private.money_center_live_from(gen_random_uuid(),'2025-01-05 01:00:00+00')<>'2025-01' then
    raise exception 'timezone cutoff error'; end if;
 insert into public.sync_rows(entity,id,payload) values
 ('records','zone-a','{"clinic":"A","date":"2024-12-11","amount":5}'),
 ('records','zone-b','{"clinic":"B","date":"2024-12-12","amount":6}');
 perform app_private.money_capture_clinics(t,'2024-12','2025-01-04 17:59:59+00');
 if exists(select from app_private.clinic_close_checkpoint) then raise exception 'early'; end if;
 perform app_private.money_capture_clinics(t,'2024-12','2025-01-04 18:00+00');
 perform app_private.money_capture_clinics(t,'2024-12','2025-01-04 18:00+00');
 if (select count(*) from app_private.clinic_close_checkpoint)<>1 or
    not exists(select from app_private.clinic_close_checkpoint where clinic_key='c:A' and fields<>'{}') then raise exception 'Tokyo'; end if;
 perform app_private.money_capture_clinics(t,'2024-12','2025-01-05 08:00+00');
 if (select count(*) from app_private.clinic_close_checkpoint)<>2 then raise exception 'New York'; end if;
 perform public.clinic_close_settings('c:B',null,t);
 if app_private.money_center_live_from(t,'2025-01-05 01:00+00')<>'2025-01' then raise exception 'reset'; end if;
end $$;
rollback;
