"""Isolated PostgreSQL only. All test objects live in one rolled-back transaction."""
import os
from pathlib import Path

import psycopg2

if not os.environ.get('PGHOST', '').startswith('/'):
    raise SystemExit('Use an empty disposable local PostgreSQL database via Unix socket')
sql = next((Path(__file__).resolve().parents[1] / 'supabase/migrations').glob('*_clinic_capacity_watch.sql'))
db = psycopg2.connect('')
try:
    cur = db.cursor()
    cur.execute("""
      create role authenticated;
      create role anon;
      create role service_role;
      create schema app_private;
      create schema storage;
      create table storage.objects(metadata jsonb);
      insert into storage.objects values ('{"size":42}'),('{"size":"invalid"}'),(null);
      create schema cron;
      create table cron.job(name text primary key, schedule text, command text);
      create function cron.schedule(text,text,text) returns int language sql as $$
        insert into cron.job values ($1,$2,$3) on conflict(name)
          do update set schedule=$2, command=$3 returning 1
      $$;
    """)
    for _ in range(2):
        cur.execute(sql.read_text())
    cur.execute('select command from cron.job')
    command, = cur.fetchall()
    cur.execute("""select relrowsecurity from pg_class where oid='app_private.clinic_capacity'::regclass""")
    assert cur.fetchone()[0]
    for role in ['anon', 'authenticated', 'service_role']:
        cur.execute("""select has_function_privilege(%s,'app_private.check_clinic_capacity()','EXECUTE'),
          has_table_privilege(%s,'app_private.clinic_capacity','SELECT,INSERT,UPDATE,DELETE')""", (role, role))
        assert cur.fetchone() == (False, False)
    for pct, expected in [(10, 0), (76, 70), (90, 85), (99, 95), (10, 0)]:
        cur.execute('update app_private.clinic_capacity set budget_bytes=pg_database_size(current_database())*100/%s', (pct,))
        for repeat in range(2):
            db.notices.clear()
            cur.execute(command[0])
            cur.execute('select level,object_bytes,object_count from app_private.clinic_capacity')
            assert cur.fetchall() == [(expected, 42, 3)]
            assert bool(db.notices) == (expected > 0 and repeat == 0)
    print('OK capacity thresholds, recovery, repeat, grants, RLS, named job stub')
finally:
    db.rollback()
    db.close()
