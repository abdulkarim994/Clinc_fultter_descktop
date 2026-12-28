"""Run only against a disposable, empty PostgreSQL database on a local Unix socket."""
import os
from pathlib import Path
from time import perf_counter
from statistics import median

import psycopg2.extras

if not os.environ.get("PGHOST", "").startswith("/"):
    raise SystemExit("Set PGHOST to the socket directory of an isolated local PostgreSQL cluster")
sql = next((Path(__file__).resolve().parents[1] / "supabase/migrations").glob("*_clinic_profile_page_v1.sql"))
db = psycopg2.connect("")
cur = db.cursor()
try:
    cur.execute("""
    CREATE ROLE authenticated;
    CREATE ROLE anon;
    CREATE SCHEMA auth;
    CREATE SCHEMA app_private;
    GRANT USAGE ON SCHEMA app_private,auth TO authenticated;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS
      $$ SELECT '00000000-0000-0000-0000-000000000001'::uuid $$;
    CREATE FUNCTION app_private.my_tenant() RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT auth.uid() $$;
    CREATE FUNCTION app_private.my_clinics() RETURNS text[] LANGUAGE sql STABLE AS
      $$ SELECT CASE WHEN current_setting('test.scoped',true)='1' THEN ARRAY['a'] END $$;
    CREATE FUNCTION app_private.member_has_permission(text) RETURNS bool LANGUAGE sql STABLE AS
      $$ SELECT coalesce(current_setting('test.denied',true),'') <> $1 $$;
    CREATE FUNCTION app_private.can_see_row(text,text,text,jsonb) RETURNS bool LANGUAGE sql STABLE AS
      $$ SELECT $2 <> 'hidden' $$;
    CREATE FUNCTION app_private.project_member_payload(text,text,jsonb) RETURNS jsonb LANGUAGE sql STABLE AS
      $$ SELECT $3 - 'private' $$;
    CREATE FUNCTION app_private.m_truthy(jsonb) RETURNS bool LANGUAGE sql IMMUTABLE AS
      $$ SELECT coalesce($1::text IN ('1','true'),false) $$;
    CREATE TABLE public.sync_rows(user_id uuid,entity text,id text,clinic_id text,payload jsonb,
      _deleted boolean default false,_hlc text default '1:0:test',_origin text default 'test',
      txid bigint default 5,server_seq bigserial,updated_at timestamptz default now(),
      primary key(user_id,entity,id));
    CREATE INDEX live_patient ON sync_rows (user_id,entity,nullif(btrim(payload->>'patient_id'),''),txid,id)
      WHERE NOT _deleted AND nullif(btrim(payload->>'patient_id'),'') IS NOT NULL;
    INSERT INTO sync_rows(user_id,entity,id,clinic_id,payload)
      SELECT auth.uid(),'patients',id,'a','{"name":"اسم تجريبي"}'::jsonb FROM unnest(array['p','other','hidden']) id;
    INSERT INTO sync_rows(user_id,entity,id,clinic_id,payload)
      SELECT auth.uid(),case when i%2=0 then 'records' else 'prosthetics' end,
        lpad(i::text,6,'0'),'a',jsonb_build_object('patient_id',case when i<=10000 then 'p' else 'other' end,
        'private','excluded','date','2026-01-02','_activityAt',i/7) FROM generate_series(1,40000) i;
    INSERT INTO sync_rows(user_id,entity,id,clinic_id,payload)
      SELECT auth.uid(),e,e,'a','{"patient_id":"p"}'::jsonb FROM unnest(array['debts','xrays','appointments','queue_patients']) e;
    INSERT INTO sync_rows(user_id,entity,id,clinic_id,payload) VALUES
      (auth.uid(),'records','outside','b','{"patient_id":"p"}'),
      (auth.uid(),'records','debt','a','{"patient_id":"p","isDebt":1}'),
      (auth.uid(),'records','analysis','a','{"patient_id":"p","isAnalysis":true}'),
      (auth.uid(),'records','unknown','a','{"patient_name":"اسم تجريبي"}'),
      ('00000000-0000-0000-0000-000000000002','records','another','a','{"patient_id":"p"}');
    ANALYZE sync_rows;
    """)
    def report(label, samples):
        print(label, 'n', len(samples), 'median_ms', round(median(samples), 3),
              'p95_ms', round(sorted(samples)[28], 3))

    # Only the synthetic index created above is varied, inside a savepoint.
    for indexed in [False, True]:
        cur.execute('savepoint measurement')
        if not indexed:
            cur.execute('drop index live_patient')
        reads, writes = [], []
        for _ in range(30):
            cur.execute("""EXPLAIN (ANALYZE,BUFFERS,FORMAT JSON)
                SELECT id FROM sync_rows WHERE user_id=auth.uid() AND entity IN ('records','prosthetics')
                AND nullif(btrim(payload->>'patient_id'),'')='p' AND NOT _deleted AND clinic_id='a'
                ORDER BY payload->>'date' DESC,id DESC LIMIT 21""")
            plan = cur.fetchone()[0][0]
            assert ('live_patient' in str(plan)) == indexed
            reads.append(plan['Execution Time'])
            cur.execute('savepoint batch')
            cur.execute("""EXPLAIN (ANALYZE,BUFFERS,FORMAT JSON)
                INSERT INTO sync_rows(user_id,entity,id,clinic_id,payload)
                  SELECT auth.uid(),'records','write-'||i,'a','{"patient_id":"p"}'
                  FROM generate_series(1,100) i""")
            writes.append(cur.fetchone()[0][0]['Execution Time'])
            cur.execute('rollback to batch; release batch')
        report(f'lookup indexed={indexed}', reads)
        report(f'write100 indexed={indexed}', writes)
        cur.execute('rollback to measurement; release measurement')
    cur.execute(sql.read_text())
    cur.execute(sql.read_text())  # compatible repeat before exercising the caller role
    cur.execute("SET LOCAL ROLE authenticated")
    def read(section, cursor=None, clinic="a", patient="p"):
        cur.execute("select public.clinic_profile_page_v1(%s,%s,%s,%s)",
                    (patient, clinic, section, psycopg2.extras.Json(cursor) if cursor else None))
        return cur.fetchone()[0]

    for key in [None, read('visits')['next']]:
        times = []
        for _ in range(30):
            start = perf_counter()
            data = read('visits', key)
            times.append((perf_counter()-start)*1000)
            assert len(data['rows']) == 20
        report('rpc page 1' if key is None else 'rpc page 2', times)

    seen = []
    cursor = None
    for i in range(3):
        start = perf_counter()
        data = read("visits", cursor)
        print("visits", i+1, "ms", round((perf_counter()-start)*1000,1),
              "json_bytes", len(psycopg2.extras.Json(data).dumps(data).encode()))
        assert data["count"] == (10000 if i==0 else None)
        assert len(data["rows"])==20 and all("private" not in r["payload"] for r in data["rows"])
        seen.extend(int(r["id"]) for r in data["rows"])
        cursor = data["next"]
    assert seen==list(range(10000,9940,-1))
    assert read('debts')['count']==1 and read('appts')['count']==2 and read('xrays')['count']==1
    assert len(read("print")["rows"])==200
    cur.execute("set local test.scoped='1'; set local test.denied='finance'")
    assert read('visits')['count']==10000
    for args in [('visits',cursor,'a','other'), ('visits',None,'b'),('debts',),('print',),('xrays',),
                 ('visits',None,'a','hidden'), ('settings',)]:
        cur.execute("savepoint denied")
        try:
            read(*args)
            raise AssertionError(args)
        except psycopg2.Error as e:
            assert e.pgcode in ('42501','22023'),e
            cur.execute('rollback to denied')
    cur.execute("reset role; set local role anon")
    try:
        read('visits')
        raise AssertionError('anonymous call allowed')
    except psycopg2.Error as e:
        assert e.pgcode=='42501'
    print("OK: 20/40/60, scope, projection, sections, cursor, print and permissions")
finally:
    db.rollback()
    db.close()
