"""Logical clinic backup over HTTPS. Only fixed tables and aggregate diagnostics."""
import base64
from datetime import datetime, timezone
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import sys
import tarfile
import tempfile
import time
import urllib.error
import urllib.request

PROJECT = 'qajgqatflmiiwqznxfha'
LEGACY = ['profiles', 'subscriptions', 'plans', 'devices', 'activation_codes',
          'storage_usage', 'admins', 'user_data', 'device_sync_state', 'applied_ops']
# Only durable state. Do not export service credentials, auth sessions,
# push tokens, transient delivery leases or the derived patient directory.
KEYS = {
    'public.sync_rows': 'user_id entity id',
    'public.profiles': 'id', 'public.subscriptions': 'id', 'public.plans': 'id',
    'public.devices': 'id', 'public.activation_codes': 'id',
    'public.storage_usage': 'user_id', 'public.admins': 'user_id',
    'public.user_data': 'id', 'public.device_sync_state': 'user_id device_id',
    'public.applied_ops': 'user_id op_id', 'public.audit_log': 'id',
    'public.admin_audit': 'id', 'public.archive_horizon': 'user_id',
    'public.archive_log': 'id', 'public.money_month_snapshots': 'user_id clinic_key month',
    'public.storage_by_device': 'user_id device_id',
    'app_private.tenant_members': 'user_id',
    'app_private.member_clinics': 'user_id clinic_id',
    'app_private.clinic_close_zones': 'tenant_id clinic_key',
    'app_private.clinic_close_checkpoint': 'tenant_id month clinic_key',
    'app_private.money_month_close': 'tenant_id month clinic_key',
    'app_private.money_month_close_history': 'tenant_id month clinic_key revision replaced_at',
    'app_private.money_month_reopen': 'reopen_id',
    'app_private.money_month_audit': 'audit_id',
    'app_private.money_close_queue': 'tenant_id month',
    'app_private.money_close_config': 'key',
    'app_private.booking_events': 'event_id',
    'app_private.booking_event_recipients': 'event_id user_id',
    'app_private.booking_receipts': 'event_id user_id',
    'app_private.booking_alert_preferences': 'tenant_id',
    'app_private.qa_exact_clinical_notes': 'tenant_id note_id',
    'app_private.qa_appointment_note_cas_receipts': 'tenant_id mutation_id',
    'auth.users': 'id',
}
AUTH_COLUMNS = 's.id,s.email,s.created_at,s.last_sign_in_at,s.email_confirmed_at'


# The control totals are calculated by PostgreSQL, independently of the
# Python importer. Keep them inside the encrypted manifest, never in the job log.
MONEY_FIELDS = ('amount', 'total', 'totalAmount', 'total_amount', 'paidAmount',
                'paid_amount', 'remaining', 'labValue', 'doctorShare', 'clinicShare',
                '_fullAmount', '_docAmount', 'prosUnitPrice')
# Aggregate exactly the rows in this page. Avoid a second unbounded scan
# over years of patient history or a separate snapshot for control sums.
PAGE_CONTROLS = {
    'public.sync_rows': """
      select 'sync' as section, s.user_id::text as account, s.entity as scope,
             s.clinic_id as clinic, v.key as field, v.value #>> '{}' as amount
      from batch s cross join lateral jsonb_each(s.payload) v
      where not s._deleted and v.key in (""" + ','.join("'" + k + "'" for k in MONEY_FIELDS) + """)
      union all
      select 'sync', s.user_id::text, s.entity, s.clinic_id, 'installments.amount', i.item->>'amount'
      from batch s
      cross join lateral jsonb_array_elements(case when jsonb_typeof(s.payload->'installments')='array'
        then s.payload->'installments' else '[]'::jsonb end) i(item)
      where not s._deleted and (i.item->'_deleted' is null or i.item->'_deleted' in
        ('null'::jsonb, 'false'::jsonb, '0'::jsonb, '""'::jsonb))
    """,
    'app_private.money_month_close': """
      select 'close' as section, c.tenant_id::text as account, c.month as scope,
             c.clinic_key as clinic, v.key as field, v.value::text as amount
      from batch c cross join lateral jsonb_each(c.fields) v
      where jsonb_typeof(v.value)='number'
    """,
}


def page_sql(table, batch, order):
    order = order.replace('s.', 't.')
    if table not in PAGE_CONTROLS:
        return f'select row_to_json(t)::text as line from ({batch}) t order by {order}'
    return f"""
      with batch as materialized ({batch}), entries as ({PAGE_CONTROLS[table]}), sums as (
        select section, account, scope, clinic, field, sum(amount::numeric)::text as total
        from entries where amount ~ '^-?[0-9]+([.][0-9]+)?$'
        group by section,account,scope,clinic,field
      )
      select row_to_json(t)::text as line, case when row_number() over (order by {order})=1 then
        (select coalesce(json_agg(json_build_array(section,account,scope,clinic,field,total)), '[]')
         from sums) end as controls
      from batch t order by {order}
    """


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def request(sql, *, write=False):
    ref = os.environ.get('SUPABASE_PROJECT_REF', PROJECT)
    require(re.fullmatch('[a-z0-9]{20}', ref), 'project')
    req = urllib.request.Request(
        f'https://api.supabase.com/v1/projects/{ref}/database/query',
        json.dumps({'query': sql} if write else {'query': sql, 'read_only': True}).encode(),
        {'Authorization': 'Bearer ' + os.environ['SUPABASE_MGMT_TOKEN'],
         'Content-Type': 'application/json', 'User-Agent': 'DentShine-Recovery/2'})
    for delay in (1, 2, 4, None):
        try:
            with urllib.request.urlopen(req, timeout=90) as response:
                rows = json.load(response)
            require(isinstance(rows, list), 'invalid response')
            return rows
        except urllib.error.HTTPError as e:
            if e.code not in (429, 500, 502, 503, 504) or delay is None:
                # Never emit response text: it can include complete SQL and data.
                body = e.read(4096).lower()
                reason = next((message for message in
                    (b'permission denied', b'read-only', b'does not exist', b'timeout',
                     b'not allowed', b'unrecognized', b'not authorized', b'forbidden',
                     b'duplicate key', b'violates check', b'syntax error', b'cloudflare')
                    if message in body), b'other')
                print('Management API', e.code, reason.decode(), file=sys.stderr)
                raise
        except (TimeoutError, urllib.error.URLError):
            if delay is None:
                raise
        time.sleep(delay)


# These receipts, close records and access rules change independently of
# sync_rows. A row count cannot detect one operation replacing another.
CHECKED_TABLES = (
    'public.applied_ops', 'app_private.money_month_close',
    'app_private.money_month_reopen', 'app_private.money_month_audit',
    'app_private.tenant_members', 'app_private.member_clinics',
    'app_private.qa_appointment_note_cas_receipts',
)


def fingerprint(query, *, include_checks=True):
    # Sample all controls in one PostgreSQL statement (one MVCC snapshot).
    # Hash fixed-size row digests in the same key order as capture(). Never
    # concatenate raw payloads in memory or expose the digests in reports.
    extra = ''
    if include_checks:
        parts = []
        for table in CHECKED_TABLES:
            order = ','.join('t.' + k for k in KEYS[table].split())
            parts.append(f"""'{table}', (select encode(sha256(convert_to(coalesce(
                string_agg(encode(sha256(convert_to(row_to_json(t)::text,'UTF8')),
                    'hex'), '' order by {order}), ''), 'UTF8')), 'hex') from {table} t)""")
        extra = ',json_build_object(' + ','.join(parts) + ') as row_checks'
    return query('select count(*) n,coalesce(max(server_seq),0) hi,'
                 'coalesce(sum(server_seq),0)::text total' + extra + ' from public.sync_rows')[0]


def filename(table):
    return table.removeprefix('public.').replace('.', '_') + '.ndjson.gz'


def capture(query, table, path, page=1000, controls=None):
    keys = KEYS[table].split()
    select = AUTH_COLUMNS if table == 'auth.users' else 's.*'
    order = ','.join('s.' + k for k in keys)
    cursor = None
    count = 0
    expected = int(query(f'select count(*) n from {table}')[0]['n'])
    with gzip.open(path, 'wb') as out:
        while True:
            after = ''
            if cursor is not None:
                token = base64.b64encode(json.dumps(cursor).encode()).decode()
                # Deserialize the cursor with the server's exact SQL types.
                cols = ','.join('c.' + k for k in keys)
                after = (f"where ({order}) > (select {cols} from jsonb_populate_record("
                         f"null::{table},convert_from(decode('{token}','base64'),'UTF8')::jsonb) c)")
            batch = f'select {select} from {table} s {after} order by {order} limit {page}'
            rows = query(page_sql(table, batch, order))
            if not rows:
                break
            if table in PAGE_CONTROLS and controls is not None:
                require(isinstance(rows[0]['controls'], list), 'missing controls')
                controls.extend(rows[0]['controls'])
            for item in rows:
                # Do not round PostgreSQL numeric fields through Python floats.
                out.write(item['line'].encode('utf-8') + b'\n')
            last = json.loads(rows[-1]['line'])
            nxt = {k: last[k] for k in keys}
            count += len(rows)
            require(nxt != cursor and count <= expected, 'unstable cursor')
            cursor = nxt
    require(count == expected, 'incomplete table')
    return count


def digest(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()


def export(root, query=request, page=1000, objects=None):
    stamp = datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    name = f'backup_{stamp}'
    files = {}
    controls = []
    with tempfile.TemporaryDirectory(dir=root) as work:
        work = Path(work)
        for table in KEYS:
            file = work / filename(table)
            if table == 'public.sync_rows':
                before = fingerprint(query)
            count = capture(query, table, file, page, controls)
            if table == 'public.sync_rows':
                require({k: before[k] for k in ('n', 'hi', 'total')} ==
                        fingerprint(query, include_checks=False) and int(before['n']) == count,
                        'sync changed during export')
            files[file.name] = {'rows': count, 'sha256': digest(file),
                                'bytes': file.stat().st_size}
        # A scoped object mirror may be supplied by an isolated recovery runner.
        # Never follow links or use patient-provided keys as archive paths.
        if objects is not None:
            require(objects.is_dir() and not objects.is_symlink(), 'missing mirror')
            require(not root.resolve().is_relative_to(objects.resolve()), 'nested export')
            for src in sorted(objects.rglob('*')):
                require(not src.is_symlink(), 'object symlink')
                if src.is_dir():
                    continue
                require(src.is_file(), 'not a file')
                key = src.relative_to(objects).as_posix()
                label = 'object_' + hashlib.sha256(key.encode()).hexdigest()
                target = work / label
                import shutil
                shutil.copyfile(src, target)
                files[label] = {'key': key, 'sha256': digest(target),
                                'bytes': target.stat().st_size}
        require(set(before['row_checks']) == set(CHECKED_TABLES), 'missing row checks')
        require(before == fingerprint(query), 'sync changed during export')
        manifest = {'format': 2, 'created_utc': stamp,
                    'project_ref': os.environ.get('SUPABASE_PROJECT_REF', PROJECT),
                    'sync_rows_expected': int(before['n']), 'files': files,
                    'sync': before, 'controls': controls, 'object_mirror': objects is not None}
        (work / 'MANIFEST.json').write_text(json.dumps(manifest), encoding='utf8')
        target = root / (name + '.tar.gz')
        with tarfile.open(work / 'sealed.tmp', 'w:gz') as tar:
            for label in ['MANIFEST.json', *files]:
                tar.add(work / label, arcname=name + '/' + label)
        os.replace(work / 'sealed.tmp', target)
        return target


if __name__ == '__main__':
    os.umask(0o077)
    try:
        if sys.argv[1] == 'export':
            mirror = os.environ.get('BACKUP_OBJECT_DIR')
            export(Path(sys.argv[2]), objects=Path(mirror) if mirror else None)
        else:
            raise ValueError('command')
    except Exception as error:
        # Management errors may contain SQL, payloads or account information.
        sys.exit('Backup incomplete: ' + type(error).__name__)
