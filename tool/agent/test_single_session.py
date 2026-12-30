"""Exercise session isolation only in an ephemeral, socket-only database."""
from pathlib import Path
from restore_postgres import isolated_postgres

root = Path(__file__).resolve().parents[2]
with isolated_postgres() as c:
    c.execute("""
      create role anon; create role authenticated; create role service_role;
      create schema auth; create schema app_private; create schema clinic_rpc_v5;
      create table auth.sessions(id uuid primary key, user_id uuid, user_agent text,
          not_after timestamptz, refreshed_at timestamptz, created_at timestamptz default now());
      create table auth.refresh_tokens(session_id uuid references auth.sessions on delete cascade);
      create table app_private.tenant_members(user_id uuid);
      create table app_private.backup_checks(archived_at timestamptz, expires_at timestamptz,
          recovered_at timestamptz, object_mirror boolean, format_version int, run_id bigint);
      create function auth.uid() returns uuid language sql as $$select md5('owner')::uuid$$;
      create function auth.jwt() returns jsonb language sql as $$
        select jsonb_build_object('session_id',md5('here')::uuid)$$;
      create function clinic_rpc_v5.require_session() returns void language plpgsql as $$begin return; end$$;
      insert into auth.sessions(id,user_id) select md5(s)::uuid,
        md5(case s when 'foreign' then 'someone' else 'owner' end)::uuid
        from unnest(array['here','target','third','foreign']) s;
      insert into auth.refresh_tokens select id from auth.sessions;
    """)
    for suffix in ['owner_health','single_session']:
        c.execute(next((root/'supabase/migrations').glob('*_phase6_'+suffix+'.sql')).read_text())
    c.execute("set role authenticated")
    c.execute("select public.owner_health_v6()->'sessions'")
    sessions, = c.fetchone()
    assert len(sessions) == 3 and sum(x['target'] is None for x in sessions) == 1
    for target, expected in [('foreign',False),('here',False),('target',True),('target',False)]:
        c.execute("""select public.end_other_session_v6(
           encode(sha256(convert_to(md5(%s)::uuid::text,'UTF8')),'hex'))""", (target,))
        assert c.fetchone() == (expected,)
    c.execute('reset role')
    c.execute('select count(*) from auth.refresh_tokens')
    assert c.fetchone() == (3,)
    c.execute("insert into app_private.tenant_members values(auth.uid())")
    c.execute("set role authenticated")
    try:
        c.execute("select public.end_other_session_v6(repeat('a',64))")
        raise AssertionError('clinic member allowed')
    except Exception as exc:
        assert getattr(exc, 'pgcode', None) == '42501', exc
print('Session isolation verified')
