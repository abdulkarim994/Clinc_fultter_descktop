#!/usr/bin/env bash
# Standalone disposable PostgreSQL service only. No app credentials.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "${PGHOST:-}" == 127.0.0.1 && "${PGDATABASE:-}" == finance_phase3_ci && "${CI:-}" == true ]] || exit 2
run=(psql -X --no-psqlrc -v ON_ERROR_STOP=1)
"${run[@]}" -1 -f tool/finance_phase3_fixture.sql
"${run[@]}" -1 -f supabase/migrations/20261227204048_clinic_finance_decimal_v3.sql
"${run[@]}" -1 -f supabase/migrations/*_clinic_close_zones.sql
"${run[@]}" -f tool/check_stability_phase3.sql
"${run[@]}" -f tool/check_close_zones.sql
"${run[@]}" <<'SQL'
insert into public.sync_rows(entity,id,payload) values
 ('records','race','{"clinic":"A","date":"2024-11-01","amount":1.005,"payment":"كاش"}');
SQL
# Both devices must enter the missing-month path. Hold the same key in a
# third session until both are actually waiting. Never rely on a fixed delay.
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
(
 cd "$tmp"
 "${run[@]}" <<'SQL'
begin;
select pg_advisory_xact_lock(hashtextextended('money-close:'||auth.uid()::text||':2024-11',0));
\! touch locked
do $$
declare deadline timestamptz := clock_timestamp()+interval '15 seconds';
begin
  loop
    exit when (select count(*) from pg_locks where locktype='advisory' and not granted)>=2;
    if clock_timestamp()>deadline then raise exception 'two requests never overlapped'; end if;
    perform pg_sleep(0.02);
  end loop;
end $$;
commit;
SQL
) &
holder=$!
until [[ -e "$tmp/locked" ]]; do kill -0 "$holder"; sleep 0.05; done
read_month() {
  "${run[@]}" -Atc "select revision,fields->>'report/grandTotal' from public.read_profit_month('2024-11') where clinic_key='*'"
}
read_month > "$tmp/one" &
one=$!
read_month > "$tmp/two" &
two=$!
wait "$holder"
wait "$one"
wait "$two"
cmp "$tmp/one" "$tmp/two"
grep -Fx '1|101' "$tmp/one"
"${run[@]}" <<'SQL'
do $$ begin
  if (select count(*) from app_private.money_month_close where clinic_key='*')<>1
    or (select count(*) from app_private.money_month_audit where action='close')<>1
    or exists (select from app_private.money_month_close_history) then
    raise exception 'duplicate close';
  end if;
end $$;
SQL
echo 'Both requests returned revision 1 and 101 minor units, one audited close.'

"${run[@]}" -f tool/check_extra_revenues.sql
