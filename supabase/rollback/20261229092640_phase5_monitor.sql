-- Restore the previous admin-monitor and the previous admin_get_config first.
drop function if exists public.monitor_r2_config_v5();
notify pgrst,'reload schema';
