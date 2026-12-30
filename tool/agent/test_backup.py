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
from unittest import mock

import backup_receipt

import psycopg2
from psycopg2.extras import RealDictCursor

from clinic_backup import CHECKED_TABLES, KEYS, LEGACY, PROJECT, capture, digest, export
from restore_check import restore
from restore_images import restore_images, verify_cold_archive

ROOT = Path(__file__).resolve().parents[2]


class PrivateImages(unittest.TestCase):
    def test_cold_bundles_cannot_be_truncated_or_redirected(self):
        owner = 'center'
        path = 'center/full/archive/center/'
        key = path + 'stamp_1.ndjson.gz'
        item = dict(entity='records',row=dict(id='visit',user_id=owner))
        bundle = gzip.compress(json.dumps(item).encode())
        entry = dict(key=key,rows=1,entities={'records':1},bytes=len(bundle),
                     sha256=hashlib.sha256(bundle).hexdigest())
        def check(**changes):
            data = {key:bundle, path+'index.json':json.dumps(dict(v=1,bundles=[{**entry,**changes}])).encode()}
            return verify_cold_archive(owner, data, data.__getitem__)
        self.assertEqual(check(), 1)
        for change in [dict(rows=2),dict(key='foreign/full/archive/other.ndjson.gz'),
                       dict(sha256='0'*64), dict(bytes=3), dict(entities={'patients':1})]:
            with self.assertRaises(ValueError):
                check(**change)
        with self.assertRaises(ValueError):
            verify_cold_archive(owner, [key], lambda _:bundle)

    def test_scoped_restore(self):
        with tempfile.TemporaryDirectory() as work:
            mirror = Path(work) / 'mirror'
            out = Path(work) / 'staging'
            owner = '00000000-0000-0000-0000-000000000001'
            def store(folder, data):
                key = folder + '/' + hashlib.sha256(data).hexdigest()
                (mirror / folder).mkdir(parents=True, exist_ok=True)
                (mirror / key).write_bytes(data)
                return key

            def page(name, previous=None):
                item = dict(key=owner + '/' + name, path=asset, size=4)
                return store('pages', json.dumps(dict(previous=previous, entries=[item])).encode())

            def point_to(key):
                (mirror / 'state.json').write_text(json.dumps(dict(
                    owner=owner, complete=dict(manifest=key, count=2), cursor='unfinished')))

            asset = store('objects', b'data')
            latest = page('thumb/test', page('full/test'))
            point_to(latest)
            with self.assertRaises(ValueError):
                restore_images(mirror, out, owner[:-1] + '2')
            self.assertEqual(restore_images(mirror, out, owner), 2)
            self.assertEqual((out / owner / 'full/test').read_bytes(), b'data')
            with self.assertRaises(FileExistsError):
                restore_images(mirror, out, owner)
            new = Path(work) / 'new'
            point_to(page('../wrong', latest))
            with self.assertRaises(ValueError):
                restore_images(mirror, new, owner)
            self.assertFalse(new.exists())
            point_to(latest)
            (mirror / asset).write_bytes(b'edit')
            with self.assertRaises(ValueError):
                restore_images(mirror, new, owner)
            self.assertFalse(new.exists())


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
                         payload jsonb, _deleted boolean, server_seq bigint, clinic_id text);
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

    def test_server_control_totals(self):
        self.cur.execute("""insert into public.sync_rows values
            ('center','debts','1','{"total_amount":"150.10","installments":[
               {"amount":0.01},{"amount":"0.09"},{"amount":12,"_deleted":true}]}',false,2504,'A'),
            ('center','debts','2','{"total_amount":"1.20"}',true,2505,'A')""")
        self.assertEqual(restore(export(self.root,self.query))['balances'], 6)

        def wrong_total(sql):
            data = self.query(sql)
            if data and 'as controls' in sql and 'from public.sync_rows' in sql and any(
                    r[4] == 'installments.amount' for r in data[0]['controls']):
                payments, = [r for r in data[0]['controls'] if r[4] == 'installments.amount']
                self.assertEqual(payments[-1],'0.10')
                payments[-1] = '0.11'
            return data
        with self.assertRaisesRegex(ValueError, 'server balances mismatch'):
            restore(export(self.root,wrong_total))

    def test_changed_receipts_and_access_with_same_row_counts(self):
        self.cur.execute("""insert into applied_ops values ('B','z'),('A','a'),('A','b');
            insert into app_private.member_clinics values ('A','عيادة')""")
        report = restore(export(self.root, self.query, page=101))
        self.assertEqual(report['checked_tables'], len(CHECKED_TABLES))
        for statement in (
            "update applied_ops set op_id=op_id||'x' where user_id='A'",
            "update app_private.member_clinics set clinic_id='B'",
            "update app_private.money_month_close set fields='{}'",
        ):
            def concurrent_change(sql):
                if sql == 'select count(*) n from auth.users':
                    self.cur.execute(statement)
                return self.query(sql)
            with self.assertRaisesRegex(ValueError, 'sync changed'):
                export(self.root, concurrent_change)

    def test_transient_operation_replacement_is_not_verified(self):
        self.cur.execute("insert into applied_ops values ('owner','saved')")

        def incorrect_page(sql):
            rows = self.query(sql)
            if 'as line' in sql and 'from public.applied_ops' in sql and rows:
                rows[0]['line'] = rows[0]['line'].replace('saved', 'zz_different')
            return rows

        with self.assertRaisesRegex(ValueError, 'server row digest mismatch'):
            restore(export(self.root, incorrect_page))

    def test_member_restore_requires_identities_and_reconnects_in_scope(self):
        self.cur.execute("""alter table app_private.tenant_members
              add tenant_id text, add role text, add active boolean, add revoked_at timestamp,
              add permissions jsonb;
            insert into auth.users(id) values('member'),('revoked');
            insert into app_private.tenant_members values
              ('member','center','doctor',true,null,'{"finance":false}'),
              ('revoked','center','secretary',false,now(),'{}');
            insert into app_private.member_clinics values ('member','A'),('member','B'),('revoked','C')""")
        report = restore(export(self.root, self.query, objects=self.objects), postgres=True)
        self.assertEqual(report['images_verified'], 1)
        self.assertEqual(report['postgres_tables'], len(KEYS))
        self.cur.execute("delete from auth.users where id='member'")
        with self.assertRaisesRegex(ValueError, 'missing member identity'):
            restore(export(self.root, self.query), postgres=True)

    def test_private_postgres_restore(self):
        self.cur.execute("insert into applied_ops values ('owner','123'),('second','123')")
        self.cur.execute("update sync_rows set user_id='second' where entity='patients'")
        self.cur.execute("update sync_rows set payload=payload || %s::jsonb where entity='xrays'",
                         (json.dumps({'notes': 'مرحبا\n"quote",\\.\n; DROP TABLE sync_rows;'}),))
        backup = export(self.root, self.query)
        report = restore(backup, postgres=True)
        self.assertEqual(report['postgres_tables'], len(KEYS))
        self.assertEqual(report['unresolved_links'], 2)
        self.assertEqual(report['checked_tables'], len(CHECKED_TABLES))
        self.assertEqual(self.query('select count(*) n from sync_rows')[0]['n'], 2503)
        with mock.patch.dict(os.environ, {'PGHOSTADDR': '127.0.0.1'}):
            with self.assertRaisesRegex(ValueError, 'connection override'):
                restore(backup, postgres=True)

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
        report = restore(tar, postgres=True)
        self.assertEqual(report['postgres_tables'], 0)
        self.assertEqual(report['format'],1)
        self.assertEqual(report['checked_tables'],0)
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

    def test_verified_receipts(self):
        self.install_monitor()
        source = dict(path='.github/workflows/backup.yml',head_branch='main',
                      conclusion='success',event='schedule',head_repository={'full_name':'same/repo'})
        artifact = dict(name='dentshine-backup-42', expired=False, size_in_bytes=1800,
                        created_at='2020-12-28T12:29:00Z', expires_at='2099-12-28T12:29:00Z')
        report = dict(elapsed_ms=30, unresolved_links=7, format=1, object_mirror=False)

        def metadata(path):
            return dict(artifacts=[artifact]) if path.endswith('/artifacts') else source

        def manage(sql, *, write):
            self.assertTrue(write)
            return self.query(sql)

        with mock.patch.dict(os.environ, GITHUB_RUN_ID='77', GITHUB_REPOSITORY='same/repo'), \
                mock.patch.object(backup_receipt, 'fetch', metadata), \
                mock.patch.object(backup_receipt, 'request', manage):
            backup_receipt.receipt(42, report)
            backup_receipt.receipt(42, dict(report, elapsed_ms=40))
            with self.assertRaisesRegex(ValueError,'missing receipt'):
                backup_receipt.receipt(42, dict(report, format=2))
            source.update(event='workflow_dispatch', head_branch='fix/clinic-dec22-performance')
            self.assertFalse(backup_receipt.check_source(source))
            with self.assertRaisesRegex(ValueError, 'invalid manual format'):
                backup_receipt.receipt(42, report)
            for wrong in (dict(head_branch='other'), dict(event='schedule'), dict(conclusion='failure'),
                          dict(head_repository={'full_name':'fork/repo'}), dict(path='other.yml')):
                with self.assertRaisesRegex(ValueError, 'invalid source'):
                    backup_receipt.check_source({**source, **wrong})
            source.update(event='schedule', head_branch='main')
            artifact['expired'] = True
            with self.assertRaises(ValueError):
                backup_receipt.receipt(42, report)
            source['event'] = 'pull_request'
            with self.assertRaisesRegex(ValueError, 'invalid source'):
                backup_receipt.receipt(42, report)
        self.assertEqual(self.query('select elapsed_ms,unresolved_links from app_private.backup_checks'),
                         [{'elapsed_ms':40,'unresolved_links':7}])

    def install_monitor(self):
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
        return name

    def test_owner_sessions_and_backup_privacy(self):
        self.install_monitor()
        self.cur.execute("""
            create table auth.sessions(id uuid,user_id uuid,not_after timestamptz,refreshed_at timestamptz,
                                       created_at timestamptz,user_agent text);
            insert into auth.sessions values
              (gen_random_uuid(),gen_random_uuid(),null,null,now(),'Windows private label');
            insert into auth.sessions select gen_random_uuid(), user_id,null,now(),now(),'Android'
                from auth.sessions;
            insert into auth.sessions values (gen_random_uuid(),gen_random_uuid(),null,null,now(),'foreign');
            alter table app_private.tenant_members alter column user_id type uuid using user_id::uuid;
            create function auth.uid() returns uuid language sql as $$
              select current_setting('test.actor')::uuid $$;
            create function auth.jwt() returns jsonb language sql as $$
              select jsonb_build_object('session_id',current_setting('test.sid')) $$;
            create function clinic_rpc_v5.require_session() returns void language plpgsql as $$
              begin return; end $$;
            revoke usage on schema clinic_rpc_v5 from authenticated;
            select set_config('test.actor',user_id::text,true),set_config('test.sid',id::text,true)
              from auth.sessions where user_agent like 'Windows%';
            insert into app_private.backup_checks values
              (1,now()-interval '1 day',now()+interval '1 day',now(),10,2,false,85);
        """)
        path, = (ROOT/'supabase/migrations').glob('*_phase6_owner_health.sql')
        self.cur.execute(path.read_text())
        call = "select public.owner_health_v6() as h"
        self.cur.execute('set local role authenticated')
        snap = self.query(call)[0]['h']
        self.assertEqual(len(snap['sessions']), 2)
        self.assertEqual(sum(s['current'] for s in snap['sessions']),1)
        self.assertNotIn('unresolved_links',snap['server_backup'])
        self.assertNotIn('private label',json.dumps(snap))
        for change in ("set local role anon",
                       "set local test.sid='invalid';set local role authenticated",
                       "reset role;insert into app_private.tenant_members values(auth.uid());set local role authenticated"):
            self.cur.execute('savepoint identity;'+change)
            with self.assertRaises(psycopg2.errors.InsufficientPrivilege):
                self.query(call)
            self.cur.execute('rollback to identity')
        self.cur.execute('reset role')
        self.cur.execute((ROOT/'supabase/rollback'/path.name).read_text())

    def test_admin_monitor(self):
        name = self.install_monitor()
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
