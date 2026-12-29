-- PostgreSQL 17. Preserve PostgREST argument names, defaults, row shapes,
-- OIDs, volatility and callers. SQL-standard bodies bind the private target
-- by OID at creation, so callers never need USAGE on the implementation schema.
set local lock_timeout='3s';
set local search_path=pg_catalog;
create schema clinic_rpc_v5;
revoke all on schema clinic_rpc_v5 from public,anon,authenticated,service_role;

-- These helpers run only inside privileged routines or as an auth trigger.
revoke execute on function
  public.clinic_readonly_set(uuid),
  public.clinics_enforcement_on(),
  public.clinics_guard(uuid,integer),
  public.effective_features(uuid),
  public.license_allows_sync(uuid),
  public.sync_profile_from_auth()
from public,anon,authenticated;

-- Require the actual GoTrue session on client requests, including after
-- sign-out, while allowing scheduled database tasks and the service role.
-- The tenant/clinic, finance and admin checks remain in the implementations.
create function app_private.client_session_v5() returns boolean
language plpgsql stable security definer set search_path='' as $$
declare sid text;
begin
  if current_setting('role',true) is distinct from 'authenticated' then return true; end if;
  sid := auth.jwt()->>'session_id';
  if sid is null or not pg_catalog.pg_input_is_valid(sid,'uuid') then return false; end if;
  return exists(select from auth.sessions s where s.user_id=auth.uid() and s.id=sid::uuid
    and (s.not_after is null or s.not_after>now()));
end $$;
revoke all on function app_private.client_session_v5() from public,anon;
grant execute on function app_private.client_session_v5() to authenticated,service_role;
create function clinic_rpc_v5.require_session() returns void
language plpgsql stable security definer set search_path='' as $$
begin
  if not app_private.client_session_v5() then
    raise exception 'session_expired' using errcode='PT401';
  end if;
end $$;
revoke all on function clinic_rpc_v5.require_session() from public,anon;
grant execute on function clinic_rpc_v5.require_session() to authenticated,service_role;

create or replace view public.member_sync_rows
with (security_invoker=true,security_barrier=true) as
select user_id,entity,id,payload,clinic_id,_hlc,_deleted,_origin,server_seq,updated_at,txid
from app_private.clinic_projection_v1 where (select app_private.client_session_v5());

-- Explicit signatures only. Never promote an invoker routine to definer.
do $install$
declare sig text; f record; impl text; params text; source text; decl text;
begin
  foreach sig in array array[
    'account_config_probe()',
    'ack_booking_events_delivered(uuid[],text)',
    'activate_code(text,jsonb)',
    'admin_audit_page(text,text,integer,integer)',
    'admin_broadcast_notification(text,text,text,jsonb)',
    'admin_bump_session_epoch(uuid)',
    'admin_codes_page(integer,integer,text)',
    'admin_copy_plan(uuid,text,text)',
    'admin_delete_plan(uuid)',
    'admin_errors_digest(integer)',
    'admin_force_logout(uuid)',
    'admin_generate_codes(integer,text,jsonb,integer,timestamp with time zone,timestamp with time zone,text)',
    'admin_get_clinics(uuid)',
    'admin_get_config(text)',
    'admin_list_plans()',
    'admin_list_staff(uuid)',
    'admin_monitor_snapshot()',
    'admin_panel_directory(integer,integer)',
    'admin_panel_settings()',
    'admin_plans_page()',
    'admin_renew_and_reset(uuid,integer,text,boolean)',
    'admin_renew_subscription(uuid,integer,text,boolean)',
    'admin_reset_devices(uuid)',
    'admin_reset_license(uuid)',
    'admin_reset_staff_secret(uuid,text,text,text)',
    'admin_revoke_code(uuid)',
    'admin_revoke_device(uuid)',
    'admin_security_audit()',
    'admin_send_notification(text,text,text,text)',
    'admin_send_notification(uuid,text,text,text,jsonb)',
    'admin_session_state(uuid)',
    'admin_set_active_clinics(uuid,jsonb)',
    'admin_set_config(text,jsonb)',
    'admin_set_expiry(uuid,timestamp with time zone)',
    'admin_set_extra_storage(uuid,bigint)',
    'admin_set_features(uuid,jsonb)',
    'admin_set_plan(uuid,text)',
    'admin_set_status(uuid,text)',
    'admin_set_storage_quota(uuid,bigint)',
    'admin_storage_page(integer,integer)',
    'admin_storage_recount(uuid)',
    'admin_storage_truth(uuid)',
    'admin_transfer_license(uuid,uuid)',
    'admin_upsert_plan(uuid,text,text,text,jsonb,boolean,integer)',
    'admin_user_activity(uuid,integer)',
    'admin_user_audit(uuid,integer)',
    'admin_user_devices(uuid)',
    'admin_user_entity_counts(uuid)',
    'admin_user_row(uuid)',
    'admin_users_page(integer,integer)',
    'apply_changes(jsonb)',
    'archive_rows(jsonb,integer,bigint,integer)',
    'bootstrap_window(date,integer,text,text,bigint,integer,date)',
    'clinic_activity_page(text,text,bigint,text)',
    'clinic_close_settings(text,text,uuid)',
    'clinic_directory_search(text,integer,text,text,integer,text)',
    'clinic_history_page(text,text,bigint,text)',
    'clinic_names(uuid)',
    'clinic_period_versions(text[])',
    'clinic_profile_page_v1(text,text,text,jsonb)',
    'clinic_registry_match(text,text)',
    'clinic_registry_search(text,integer,text,text,integer,text)',
    'compute_money_month(text,numeric)',
    'delete_my_account()',
    'diagnose_patient_legacy_identity_v1(text,text,text,integer)',
    'fetch_entity_month(text,text,integer)',
    'fetch_entity_range(text,text,text,text,text,integer)',
    'fetch_entity_range_v2(text,text,text,text,text,integer,boolean)',
    'fetch_exact_clinical_notes_v1(uuid,text,text,timestamp with time zone,text,integer)',
    'fetch_money_analysis_income_month(text,text,integer)',
    'fetch_money_debt_references(text[],text[],text,integer)',
    'fetch_patient_appointment_registry(text,text)',
    'fetch_patient_exact_view_summary(text,text)',
    'fetch_patient_history(text,integer)',
    'fetch_patient_history(text,text)',
    'fetch_patient_history_v2(text,text,bigint,text,text,integer)',
    'fetch_patient_section_page(text,text,text,bigint,text,integer)',
    'fetch_patient_visit_sync_page(text,text,bigint,text,integer)',
    'find_duplicate_phones()',
    'finish_reopen_money_month(uuid)',
    'get_app_update()',
    'get_booking_alert_preferences()',
    'get_booking_event_details(uuid)',
    'get_clinic_booking_inbox(text,integer)',
    'get_clinic_booking_inbox_v2(bigint,bigint,integer)',
    'get_money_audit(text,integer)',
    'get_money_months(text[])',
    'get_money_snapshots(text[])',
    'get_money_year(text)',
    'get_monthly_summary(text,integer)',
    'get_my_notifications()',
    'get_my_storage()',
    'get_my_storage(text)',
    'get_my_subscription()',
    'get_owner_booking_alerts(text,text[])',
    'get_owner_booking_alerts_v2(text,text[])',
    'hot_window_watermark()',
    'is_admin()',
    'list_active_patients(integer,text,integer)',
    'list_patients_exact_debt_v1(text,text[],text,text,integer)',
    'list_patients_page(text,text,text,integer)',
    'list_public_plans()',
    'list_thin_patients_owner_clinic_v2(text,text,text,integer)',
    'list_thin_patients_v1(text,text[],text,text,integer)',
    'mark_booking_event_read(uuid,bigint)',
    'mark_booking_event_read_v2(uuid)',
    'mark_booking_push_received(uuid,uuid)',
    'mark_booking_push_received_batch(uuid[])',
    'mark_notification_read(uuid)',
    'money_month_fingerprints(text[])',
    'month_fingerprints(text,text)',
    'my_membership()',
    'pull_changes(bigint,bigint,bigint,bigint,integer)',
    'pull_changes_v2(bigint,bigint,bigint,bigint,integer)',
    'pull_hot_window(integer,text,text,integer)',
    'pull_sparse_scope_v1(bigint,bigint,bigint,bigint,integer,text,text)',
    'pull_tail(integer)',
    'purge_expired(integer,integer)',
    'push_audit(jsonb)',
    'push_client_errors(jsonb)',
    'qa_append_exact_clinical_note_v1(integer,uuid,text,text,text,bigint,text)',
    'qa_appointment_note_cas_capability_v1()',
    'qa_exact_clinical_note_capability_v1(uuid)',
    'qa_patch_appointment_note_v1(integer,text,text,text,text,bigint,text,text,text,text)',
    'read_profit_month(text)',
    'register_push_installation(text,text,text)',
    'release_my_device(text)',
    'renew_membership()',
    'reopen_money_month(text,text,integer)',
    'report_my_storage(bigint,integer)',
    'report_my_storage(bigint,integer,text)',
    'report_sync_state(text,bigint)',
    'request_money_close(text[])',
    'resend_booking_event(uuid)',
    'scoped_calendar_week_page_v1(text,date,date,date,text,integer)',
    'scoped_calendar_week_page_v2(text,date,date,date,text,integer)',
    'scoped_owner_day_activity_v1(text,date)',
    'scoped_owner_day_activity_v2(text,date)',
    'scoped_owner_day_finance_subset_v1(text,date)',
    'scoped_owner_day_finance_subset_v2(text,date)',
    'search_debts(text,text,text,text,text,text,text,integer)',
    'search_patients_by_file_code(text)',
    'search_patients_by_name(text)',
    'search_patients_by_phone(text)',
    'search_patients_page(text,text,integer,text,text,integer)',
    'search_patients_paged(text,text,text,integer)',
    'search_patients_ranked_v4(text,integer,text,text,integer)',
    'search_patients_scoped_v3(text,integer,text,text,integer,text,text[])',
    'search_patients_v2(text,integer,text,text,integer)',
    'selective_cache_revision_proof(uuid,text,jsonb)',
    'selective_sync_capability_v1()',
    'server_high_water()',
    'set_active_clinics(jsonb)',
    'set_booking_alert_auto_send(boolean)',
    'storage_can_upload(bigint)',
    'treasury_detail_page(text,text,text,text,integer)',
    'treasury_month_summary(text)',
    'treasury_single_clinic_summary(text,text)',
    'unregister_push_installation(text)',
    'verify_license(jsonb)'
  ] loop
    select p.*,pg_get_function_arguments(p.oid) args,pg_get_function_result(p.oid) result,
           pg_get_function_identity_arguments(p.oid) identity_args
      into strict f from pg_proc p where p.oid=('public.'||sig)::regprocedure;
    if not has_function_privilege('authenticated',f.oid,'execute')
       or has_function_privilege('anon',f.oid,'execute')
       or f.provolatile not in ('s','v') or f.prokind<>'f'
       or f.proisstrict or f.provariadic<>0 or f.prosqlbody is not null then
      raise exception 'Unexpected RPC contract %',sig;
    end if;
    impl := format('clinic_rpc_v5.f%s_%s',f.pronargs,f.proname);
    source := pg_get_functiondef(f.oid);
    decl := 'CREATE OR REPLACE FUNCTION public.'||f.proname||'(';
    if not starts_with(source,decl) then raise exception 'Invalid definition %',sig; end if;
    execute 'create function '||impl||'('||substr(source,length(decl)+1);
    execute format('revoke all on function %s(%s) from public,anon',impl,f.identity_args);
    execute format('grant execute on function %s(%s) to authenticated,service_role',impl,f.identity_args);
    select coalesce(string_agg('$'||i,', ' order by i),'') into params
      from generate_series(1,f.pronargs) i;
    execute format($wrapper$
      create or replace function public.%I(%s) returns %s
      language sql %s security invoker set search_path=''
      begin atomic
        select clinic_rpc_v5.require_session();
        select %s%s(%s);
      end
    $wrapper$, f.proname,f.args,f.result,
      case when f.provolatile='s' then 'stable' else 'volatile' end,
      case when f.proretset then '* from ' else '' end,impl,params);
  end loop;
end $install$;
set local search_path=public,extensions;
notify pgrst,'reload schema';
