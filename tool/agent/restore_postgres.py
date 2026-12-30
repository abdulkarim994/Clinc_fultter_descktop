"""Rehearse a verified v2 backup in a disposable, socket-only PostgreSQL.

There is deliberately no DSN option. Only program-defined columns are
materialized; archive input is passed as COPY data and never as SQL.
"""
from collections import Counter
from contextlib import contextmanager
import csv
from decimal import Decimal
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile

import psycopg2

from clinic_backup import KEYS, PAGE_CONTROLS, require


@contextmanager
def isolated_postgres():
    # Do not let libpq redirect even the first connection to another host.
    require(not any(os.environ.get(k) for k in ('PGHOSTADDR', 'PGSERVICE', 'PGSERVICEFILE')),
            'unexpected connection override')
    pg = os.environ.get('RESTORE_PG_BIN')
    bindir = Path(pg or subprocess.check_output(
        ['pg_config', '--bindir'], text=True).strip()).resolve(strict=True)
    env = {'PATH': '/usr/bin:/bin', 'LC_ALL': 'C'}
    with tempfile.TemporaryDirectory(prefix='clinic-pg-', dir='/tmp') as tmp:
        cluster = Path(tmp) / 'data'

        def run(binary, *args):
            subprocess.run([bindir / binary, '-D', cluster, *args], cwd=tmp,
                           env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                           check=True, timeout=90)

        run('initdb', '--no-locale', '--encoding=UTF8', '--auth-host=reject',
            '--auth-local=trust', '--username=drill')
        try:
            # "." is the new data directory. No port is exposed, even on localhost.
            run('pg_ctl', '-l', str(Path(tmp) / 'server.log'), '-w', '-t', '45',
                '-o', "-c listen_addresses='' -k . -c unix_socket_permissions=0700 "
                "-c log_min_error_statement=panic -c log_statement=none", 'start')
            db = psycopg2.connect(host=str(cluster), port=5432, user='drill',
                                  dbname='postgres', connect_timeout=5, sslmode='disable')
            try:
                with db.cursor() as cur:
                    cur.execute("""select current_setting('data_directory'),
                        current_setting('listen_addresses'), inet_server_addr()""")
                    require(cur.fetchone() == (str(cluster), '', None), 'wrong database')
                    yield cur
            finally:
                # Only this disposable cluster can ever receive the staging commit.
                db.close()
        finally:
            if (cluster / 'postmaster.pid').exists():
                run('pg_ctl', '-w', '-t', '45', '-m', 'fast', 'stop')


def load_table(cur, staging, table, dest):
    keys = KEYS[table].split()
    columns = [f"{k} text generated always as (body->>'{k}') stored" for k in keys]
    if table == 'public.sync_rows':
        columns += [
            "server_seq bigint generated always as ((body->>'server_seq')::bigint) stored not null",
            "_deleted boolean generated always as ((body->>'_deleted')::boolean) stored not null",
            "payload jsonb generated always as (nullif(body->'payload','null'::jsonb)) stored",
            "clinic_id text generated always as (body->>'clinic_id') stored",
        ]
    elif table == 'app_private.money_month_close':
        columns.append("fields jsonb generated always as (body->'fields') stored")
    cur.execute(f"""create temp table {dest} (ordinal bigint unique not null,
        body jsonb not null, {','.join(columns)}, primary key ({','.join(keys)})) on commit drop""")
    source = staging.execute('select rowid,raw from rows_data where section=? order by rowid', (table,))
    count = 0
    while rows := source.fetchmany(500):
        block = io.StringIO()
        csv.writer(block, lineterminator='\n').writerows(rows)
        block.seek(0)
        cur.copy_expert(f'copy {dest}(ordinal,body) from stdin with (format csv)', block)
        # Compare full JSON values after database conversion, without floating
        # point rounding. This includes fields outside the typed projections.
        cur.execute(f'select ordinal,body::text from {dest} where ordinal between %s and %s '
                    'order by ordinal', (rows[0][0], rows[-1][0]))
        for (i, before), (j, after) in zip(rows, cur, strict=True):
            require(i == j and json.loads(before, parse_float=Decimal) ==
                    json.loads(after, parse_float=Decimal), 'row mismatch')
        count += len(rows)
    cur.execute(f'select count(*) from {dest}')
    require(cur.fetchone()[0] == count, 'table size mismatch')


def check_access_after_reconnect(cur, names):
    """Rebuild the authorization graph, then open a fresh, unprivileged session.

    The recovery cluster has no network listener or real auth service. No
    production password hashes, JWTs or refresh tokens are needed or accepted.
    """
    identities = names['auth.users']
    members = names['app_private.tenant_members']
    clinics = names['app_private.member_clinics']
    cur.execute(f"""select count(*) from {identities} where body ?| array[
        'encrypted_password','password','access_token','refresh_token','recovery_token']""")
    require(cur.fetchone()[0] == 0, 'unexpected credential field')
    cur.execute(f"""select count(*) from {members} m
        left join {identities} u on u.id=m.user_id
        left join {identities} t on t.id=m.body->>'tenant_id'
        where u.id is null or t.id is null or m.user_id=t.id""")
    require(cur.fetchone()[0] == 0, 'missing member identity')
    cur.execute(f"""select count(*) from {clinics} c left join {members} m
        on m.user_id=c.user_id where m.user_id is null or c.clinic_id=''""")
    require(cur.fetchone()[0] == 0, 'missing membership')
    cur.execute(f"""create schema recovery;
        revoke all on schema recovery from public;
        create role recovered_reader nologin nosuperuser nobypassrls;
        grant usage on schema recovery to recovered_reader;
        create table recovery.identities as select id, body from {identities};
        alter table recovery.identities add primary key (id);
        create table recovery.assignments as select m.user_id,
            m.body->>'tenant_id' as tenant, m.body->>'role' as member_role,
            coalesce((m.body->>'active')::boolean,false) and
                m.body->>'revoked_at' is null as enabled,
            m.body->'permissions' as grants, c.clinic_id
            from {members} m left join {clinics} c on c.user_id=m.user_id;
        alter table recovery.assignments add foreign key(user_id) references recovery.identities;
        alter table recovery.assignments add foreign key(tenant) references recovery.identities;
        alter table recovery.assignments enable row level security;
        create policy own_grants on recovery.assignments for select to recovered_reader
            using (enabled and user_id=current_setting('drill.actor',true));
        grant select on recovery.assignments to recovered_reader""")
    cur.execute(f"""select m.user_id, m.body->>'tenant_id', m.body->>'role',
         m.body->'permissions',c.clinic_id from {members} m
         left join {clinics} c on c.user_id=m.user_id
         where (m.body->>'active')::boolean and m.body->>'revoked_at' is null
         order by m.user_id,c.clinic_id""")
    expected = {}
    for row in cur.fetchall():
        expected.setdefault(row[0], []).append(row)
    cur.execute(f"select distinct user_id from {members}")
    actors = [r[0] for r in cur.fetchall()]
    cur.execute("select current_setting('data_directory')")
    directory, = cur.fetchone()
    cur.connection.commit()
    # Reconnect using only the socket directory established by isolated_postgres.
    fresh = psycopg2.connect(host=directory, port=5432, user='drill', dbname='postgres',
                             connect_timeout=5, sslmode='disable')
    try:
        with fresh.cursor() as reader:
            reader.execute("select current_setting('listen_addresses'), inet_server_addr()")
            require(reader.fetchone() == ('', None), 'wrong recovery host')
            reader.execute("set local role recovered_reader")
            reader.execute("""select count(*),has_table_privilege('recovery.identities','select'),
                has_table_privilege('recovery.assignments','update') from recovery.assignments""")
            require(reader.fetchone() == (0, False, False), 'anonymous or writable grants')
            for actor in actors:
                reader.execute("select set_config('drill.actor',%s,true)", (actor,))
                reader.execute("""select user_id,tenant,member_role,grants,clinic_id
                    from recovery.assignments order by clinic_id""")
                require(reader.fetchall() == expected.get(actor, []), 'access scope changed')
            reader.execute("reset role")
    finally:
        fresh.close()


def verify_postgres(staging, totals, sequence, unresolved):
    with isolated_postgres() as cur:
        names = {table: f'restored_{i}' for i, table in enumerate(KEYS)}
        for table, dest in names.items():
            load_table(cur, staging, table, dest)
        sync = names['public.sync_rows']
        cur.execute(f"""select count(*), coalesce(max(server_seq),0), coalesce(sum(server_seq),0)
                       from {sync}""")
        require(cur.fetchone() == sequence, 'sequence mismatch')
        cur.execute(f"""select count(*) from {sync} l where not l._deleted
            and l.entity <> 'patients' and l.payload->>'patient_id' is not null
            and (l.entity='xrays' or l.payload->>'patient_id' <> '')
            and not exists (select 1 from {sync} p where p.user_id=l.user_id
               and p.entity='patients' and not p._deleted and p.id=l.payload->>'patient_id')""")
        require(cur.fetchone()[0] == unresolved, 'link mismatch')
        restored = Counter()
        for table, projection in PAGE_CONTROLS.items():
            cur.execute(f"""with batch as (select * from {names[table]}), entries as ({projection})
              select section,account,scope,clinic,field,sum(amount::numeric)
              from entries where amount ~ '^-?[0-9]+([.][0-9]+)?$'
              group by section,account,scope,clinic,field""")
            for *key, amount in cur:
                restored[tuple(key)] += amount
        require(dict(restored) == dict(totals), 'restored balances mismatch')
        check_access_after_reconnect(cur, names)
        return len(names)
