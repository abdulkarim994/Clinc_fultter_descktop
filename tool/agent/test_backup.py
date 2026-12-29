"""Exercise the real SQL exporter and isolated importer on PostgreSQL 17."""
import gzip
import tarfile
import hashlib
import json
import os
from pathlib import Path
import secrets
import subprocess
import tempfile
import unittest

import psycopg2
from psycopg2.extras import RealDictCursor

from clinic_backup import KEYS, LEGACY, PROJECT, capture, digest, export
from restore_check import restore

ROOT = Path(__file__).resolve().parents[2]


class Recovery(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.objects = self.root / 'objects'
        image = self.objects / 'center/full/patient/pic.jpg'
        image.parent.mkdir(parents=True)
        image.write_bytes(b'synthetic x-ray')
        self.db = psycopg2.connect(dbname='clinic_restore_check', host=os.environ['PGHOST'])
        self.addCleanup(self.db.close)
        self.cur = self.db.cursor(cursor_factory=RealDictCursor)
        self.cur.execute("select to_regnamespace('auth') is null and current_database()='clinic_restore_check' as ok")
        self.assertTrue(self.cur.fetchone()['ok'])
        self.cur.execute('create schema auth; create schema app_private; create schema clinic_rpc_v5')
        self.cur.execute("""create table public.sync_rows(user_id text,entity text,id text,
                         payload jsonb, _deleted boolean, server_seq bigint);
                         create table auth.users(id text,email text,created_at date,
                         last_sign_in_at date,email_confirmed_at date,encrypted_password text);
                         insert into auth.users(id,encrypted_password) values('center','secret');
                         create table app_private.money_month_close(tenant_id text,month text,
                         clinic_key text,fields jsonb);
                         insert into app_private.money_month_close values('center','2026-11','A',
                         '{"report/grandTotal":99999999999999.12,"exp/total":0.01}');""")
        for table, keys in KEYS.items():
            if table not in ('public.sync_rows', 'auth.users', 'app_private.money_month_close'):
                self.cur.execute(f"create table {table} (" +
                                 ','.join(k+' text' for k in keys.split()) + ')')
        for i, (entity, rid, body) in enumerate([
            ('patients', "p'1", {'name': 'synthetic'}),
            ('records', 'r', {'patient_id': "p'1", 'amount': '123.45'}),
            ('xrays', 'x', {'patient_id': "p'1", 'file_key': 'center/patient/pic.jpg',
                            'checksum': hashlib.sha256(image.read_bytes()).hexdigest()}),
        ]):
            self.cur.execute("insert into public.sync_rows values ('center',%s,%s,%s,false,%s)",
                             (entity, rid, json.dumps(body), i+1))
        self.cur.execute("""insert into public.sync_rows
          select 'second','records',n::text,'{"amount":"0.01"}',false,n+3
          from generate_series(1,2500) n""")

    def query(self, sql):
        self.cur.execute(sql)
        return self.cur.fetchall()

    def test_legacy_backup(self):
        stamp = '20261228T122900Z'
        source = self.root / ('backup_' + stamp)
        source.mkdir()
        files = {}
        for table in [*LEGACY, 'auth_users', 'sync_rows']:
            sync = table == 'sync_rows'
            path = source / (table + ('.ndjson.gz' if sync else '.json.gz'))
            rows = self.query('select * from ' + table.replace('auth_users','auth.users'))
            with gzip.open(path, 'wt') as stream:
                if sync:
                    for row in rows:
                        print(json.dumps(row), file=stream)
                else:
                    json.dump(rows, stream)
            files[path.name] = dict(sha256=digest(path), bytes=path.stat().st_size, rows=len(rows))
        (source/'MANIFEST.json').write_text(json.dumps(dict(files=files, project_ref=PROJECT,
            created_utc=stamp, sync_rows_expected=2503)))
        tar = self.root/'old.tar.gz'
        with tarfile.open(tar,'w:gz') as out:
            out.add(source, arcname=source.name)
        report = restore(tar)
        self.assertEqual(report['format'],1)
        self.assertEqual(report['rows'],2503)
        self.assertEqual(report['tables'],12)
        self.assertFalse(report['object_mirror'])

    def test_encrypted_round_trip(self):
        tar = export(self.root, self.query, 97, self.objects)
        env = dict(os.environ, BACKUP_PASSPHRASE=secrets.token_urlsafe(48))
        subprocess.run(['bash', 'tool/agent/seal_backup.sh', str(tar), str(self.root)],
                       env=env, cwd=ROOT, check=True)
        result = json.loads((self.root/'report.json').read_text())
        self.assertEqual(result['images_verified'], 1)
        self.assertEqual(result['rows'], 2503)
        self.assertEqual(result['balances'], 4)
        self.assertEqual(result['unresolved_links'], 0)
        self.assertFalse(tar.exists())
        self.assertFalse((self.root/'opened.tar.gz').exists())
        sealed = self.root/'backup.tar.gz.enc'
        data = bytearray(sealed.read_bytes())
        data[len(data)//2] ^= 1
        sealed.write_bytes(data)
        (self.root/'backup.sha256').write_text(digest(sealed)+'  backup.tar.gz.enc')
        # Replacing the public checksum must not make a damaged artifact valid.
        self.assertNotEqual(subprocess.run(['bash','tool/agent/seal_backup.sh','verify',str(self.root)],
                                           env=env, cwd=ROOT).returncode, 0)

    def test_wrong_file_and_cross_center_reference(self):
        self.cur.execute("update sync_rows set payload=jsonb_set(payload,'{file_key}',%s) where entity='xrays'",
                         ('"second/patient/pic.jpg"',))
        with self.assertRaisesRegex(ValueError, 'object scope'):
            restore(export(self.root, self.query, objects=self.objects))
        self.cur.execute("update sync_rows set payload=jsonb_set(payload,'{file_key}',%s) where entity='xrays'",
                         ('"center/patient/pic.jpg"',))
        (self.objects/'center/full/patient/pic.jpg').write_bytes(b'wrong image')
        with self.assertRaisesRegex(ValueError, 'image mismatch'):
            restore(export(self.root, self.query, objects=self.objects))
        self.cur.execute("update sync_rows set user_id='second' where entity='patients'")
        report = restore(export(self.root, self.query))
        self.assertEqual(report['unresolved_links'], 2)
        self.assertFalse(report['object_mirror'])

    def test_incomplete_tables_and_concurrent_edit(self):
        def changing(sql):
            if 'sum(server_seq)' in sql:
                self.cur.execute("update sync_rows set server_seq=server_seq+1 where id='x'")
            return self.query(sql)
        with self.assertRaisesRegex(ValueError,'sync changed'):
            export(self.root, changing)
        def late_change(sql):
            if 'from public.profiles' in sql and 'count(*)' in sql:
                self.cur.execute("update sync_rows set server_seq=server_seq+1 where id='x'")
            return self.query(sql)
        with self.assertRaisesRegex(ValueError,'sync changed'):
            export(self.root, late_change)
        with self.assertRaisesRegex(ValueError,'incomplete table'):
            capture(lambda sql: [] if 'order by' in sql else self.query(sql),
                    'public.sync_rows',self.root/'partial')
        self.cur.execute('drop table app_private.member_clinics')
        with self.assertRaises(psycopg2.errors.UndefinedTable):
            export(self.root, self.query)
        self.assertFalse(list(self.root.glob('backup_*.tar.gz')))

    def test_admin_monitor(self):
        self.cur.execute("""
            create table public.client_errors(at timestamptz, type text, message text);
            insert into public.client_errors values
              (now(), 'type1', 'private'),(now(), 'type1', 'secret'),
              (now(), 'type2', 'private'),(now()-interval '30 hours', 'other', 'old');
            create role authenticated; create role anon; create role service_role;
            create function public._admin_guard() returns text language plpgsql as $$
            begin if current_setting('test.admin',true) is distinct from 'yes' then
              raise insufficient_privilege; end if; return 'admin'; end $$;
            create function clinic_rpc_v5.f0_admin_monitor_snapshot() returns jsonb
            language plpgsql stable security definer set search_path='' as $$
            declare v_res jsonb := '{"old":true}'; begin perform public._admin_guard();
              return v_res; end $$;
            grant usage on schema clinic_rpc_v5 to authenticated;
        """)
        name, = (ROOT/'supabase/migrations').glob('*_phase6_backup_health.sql')
        self.cur.execute(name.read_text())
        digest = 'select * from app_private.admin_errors_digest_v6()'
        self.assertEqual(self.query(digest), [{'total': 3, 'kinds': 2}])
        call = 'select clinic_rpc_v5.f0_admin_monitor_snapshot() as result'
        self.cur.execute('set local role authenticated;savepoint protected')
        with self.assertRaises(psycopg2.errors.InsufficientPrivilege):
            self.query(call)
        self.cur.execute('rollback to protected')
        with self.assertRaises(psycopg2.errors.InsufficientPrivilege):
            self.query(digest)
        self.cur.execute('rollback to protected; reset role;set local test.admin=\'yes\'')
        self.assertIsNone(self.query(call)[0]['result']['backup']['latest'])
        self.cur.execute("""insert into app_private.backup_checks values
          (1,now()-interval '1 day',now()+interval '10 days',now(),150,2,false,0),
          (2,now(),now()+interval '10 days',null,null,1,false,null)""")
        self.cur.execute('set local role authenticated')
        snap = self.query(call)[0]['result']
        self.assertTrue(snap['old'])
        self.assertFalse(snap['backup']['latest']['checked'])
        self.assertEqual(snap['backup']['drill']['elapsed_ms'],150)
        self.cur.execute('reset role')
        self.cur.execute((ROOT/'supabase/rollback'/name.name).read_text())
        self.assertEqual(self.query(call)[0]['result'], {'old':True})
        self.cur.execute(name.read_text())
        self.assertEqual(self.query(call)[0]['result'],snap)
        partial, = (ROOT/'supabase/migrations').glob('*_phase6_recovery_evidence.sql')
        self.cur.execute(partial.read_text())
        self.cur.execute("update app_private.backup_checks set unresolved_links=null where run_id=1")
        drill = self.query(call)[0]['result']['backup']['drill']
        self.assertEqual(drill['elapsed_ms'],150)
        self.assertIsNone(drill['unresolved_links'])
        self.cur.execute((ROOT/'supabase/rollback'/partial.name).read_text())
        self.cur.execute(partial.read_text())


if __name__ == '__main__':
    unittest.main()
