"""Run only against an empty disposable PostgreSQL database (test-drill harness)."""
import os
import json
from pathlib import Path
import psycopg2

host = os.environ['PGHOST']
local_cluster = host.startswith('/tmp/phase6-ci.')
ci_service = (host == '127.0.0.1' and os.getenv('GITHUB_ACTIONS') == 'true'
              and os.getenv('PGPASSWORD') == 'local_fixture_only')
if not (local_cluster or ci_service) or os.getenv('PGHOSTADDR') or os.getenv('PGSERVICE'):
    raise RuntimeError('This test requires an isolated PostgreSQL fixture.')
db = psycopg2.connect(dbname='clinic_restore_check', host=host, port=5432)

c = db.cursor()
actor='00000000-0000-0000-0000-000000000001'
c.execute("""
create schema auth;
create schema app_private;
create schema clinic_rpc_v5;
create role authenticated;
create role anon;
create role service_role;
create table auth.users(id uuid primary key);
insert into auth.users values ('00000000-0000-0000-0000-000000000001');
create table auth.sessions(user_id uuid,id text,not_after timestamptz);
insert into auth.sessions select id,'test',null from auth.users;
create table app_private.tenant_members(user_id uuid);
create function auth.uid() returns uuid language sql stable as 'select id from auth.users limit 1';
create function auth.jwt() returns jsonb language sql stable as $$ select '{"session_id":"test"}'::jsonb $$;
create function app_private.write_license_state() returns text language sql as $$ select 'ok'::text $$;
create function clinic_rpc_v5.require_session() returns void language plpgsql as $$begin return;end$$;
create table public.sync_rows(user_id uuid default auth.uid(),entity text,id text,payload jsonb,_deleted boolean default false,_hlc text default 'a', primary key(user_id,entity,id));
create function public.apply_changes(ops jsonb) returns jsonb language sql as $$ select jsonb_build_object('results',jsonb_agg(jsonb_build_object('applied',op->>'action'='upsert'))) from jsonb_array_elements(ops) op $$;
""")
c.execute(Path('supabase/migrations/20261231002000_recycle_payroll.sql').read_text())
def rpc(action, **kwargs):
    c.execute("select public.recycle_v7(%s::jsonb)",(json.dumps(dict(actor=actor,action=action,key='local.trash.v1.test') | kwargs),))
    return c.fetchone()[0]
def denied(fn, reason):
    c.execute('savepoint deny')
    try:
        fn()
    except psycopg2.Error as e:
        assert reason in str(e),e
        c.execute('rollback to deny')
    else:
        raise AssertionError(reason)
def draw(i,v):
    c.execute("insert into sync_rows(entity,id,payload) values ('expenses',%s,%s)",(i,json.dumps(dict(employee_id='e',category='salary_withdrawal',amount=v,date='2026-12-31'))))
denied(lambda: draw('a',1),'employee_unavailable')
c.execute("""insert into sync_rows(entity,id,payload) values('employees','e','{"base_salary":100,"created_at":"2026-11-01"}')""")
draw('a',99.99)
draw('b',.01)
denied(lambda: draw('c',.01),'salary_limit')
c.execute("""insert into sync_rows(entity,id,payload) values ('settings','cfg:s:salaryCarryover','{"value":{"v":true}}')""")
draw('c',100)
denied(lambda: draw('d',.01),'salary_limit')
c.execute("""insert into sync_rows(entity,id,payload) values ('settings','cfg:s:salaryOverdraft','{"value":{"v":true}}')""")
draw('d',1)
c.execute("insert into sync_rows(entity,id,payload,_deleted) values ('records','r','{}',true),('xrays','x','{}',true)")
assert rpc('changes')==[]
denied(lambda:rpc('changes',actor='foreign'),'insufficient')
media='local.trash.image.unit'
manifest=dict(at=1700000000000,items=[dict(table='records',id='r',version='a'),dict(table='xrays',id='x',image=media,parts=1,version='a')],plans={})
denied(lambda:rpc('publish',manifest=manifest),'incomplete_media')
assert rpc('stage',media=media,part=0,data='YQ==')
assert rpc('publish',manifest=manifest)=='open'
assert rpc('read',media=media,part=0)=='YQ=='
assert len(rpc('changes'))==1
denied(lambda:rpc('restore',ops=[]),'incomplete_group')
ops=[dict(entity=e,action='upsert',row={'id':i}) for e,i in [('records','r'),('xrays','replacement')]]
denied(lambda:rpc('restore',ops=ops+[dict(entity='expenses',action='upsert',row={'id':'extra'})]),'unexpected_restore_op')
denied(lambda:rpc('restore',ops=ops+[ops[0]]),'duplicate_restore_op')
denied(lambda:rpc('restore',ops=[ops[0],dict(entity='xrays',action='upsert',row={'id':'x'})]),'image_collision')
c.execute("update sync_rows set _hlc='b' where id='r'")
assert rpc('restore',ops=ops)=='changed'
c.execute("update sync_rows set _hlc='a' where id='r'")
assert len(rpc('restore',ops=ops)['results'])==2
assert rpc('restore',ops=ops)=='restored'
assert rpc('read',media=media,part=0) is None
assert rpc('purge',key='local.trash.v1.next')=='purged'
assert rpc('publish',key='local.trash.v1.next',manifest=manifest)=='purged'
# One actor cannot read another actor's journal even with the same group id.
c.execute("insert into app_private.tenant_members values(auth.uid())")
denied(lambda:rpc('changes'),'insufficient')
c.execute("delete from app_private.tenant_members")
c.execute("update auth.sessions set not_after=now()-interval '1 minute'")
denied(lambda:rpc('changes'),'insufficient')
c.execute("update auth.sessions set not_after=null")
ttl_group='local.trash.v1.expiry'
assert rpc('stage',key=ttl_group,media=media,part=0,data='YQ==')
assert rpc('publish',key=ttl_group,manifest=manifest)=='open'
assert rpc('expire')
assert rpc('read',key=ttl_group,media=media,part=0)=='YQ=='
c.execute('''insert into sync_rows(entity,id,payload) values ('settings','cfg:s:trashRetentionDays','{"value":{"v":30}}')''')
assert rpc('expire')
assert rpc('read',key=ttl_group,media=media,part=0) is None
assert rpc('publish',key=ttl_group,manifest=manifest)=='purged'
assert rpc('changes')[-1]['manifest'] is None
c.execute("select has_function_privilege('anon','public.recycle_v7(jsonb)','execute'),has_table_privilege('authenticated','app_private.recycle_v7','select')")
assert c.fetchone()==(False,False)
print('PASS payroll, owner isolation, attachment, stale version, atomic restore and purge')
db.rollback()
