"""Restore a decrypted archive into a new, isolated SQLite staging database.
No network calls. No SQL or paths from archives are executed. Output is aggregate only.
"""
from collections import Counter
from decimal import Decimal, localcontext
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import sqlite3
import sys
import tarfile
import tempfile
import time

from clinic_backup import CHECKED_TABLES, KEYS, LEGACY, MONEY_FIELDS, PROJECT, filename, require


def unpack(archive, root):
    files = {}
    prefix = None
    with tarfile.open(archive, 'r:gz') as tar:
        for item in tar:
            marker = re.fullmatch(r'(backup_[0-9]{8}T[0-9]{6}Z)(?:/([a-zA-Z0-9_.]+))?', item.name)
            require(marker, 'bad archive path')
            prefix = prefix or marker[1]
            require(prefix == marker[1], 'multiple roots')
            key = marker[2]
            if item.isdir() and not key:
                continue
            require(item.isfile() and key and key not in files and key not in ('.', '..'),
                    'invalid member')
            # Staging names are generated here, not taken from the archive.
            dst = root / f'part-{len(files)}'
            sha = hashlib.sha256()
            with tar.extractfile(item) as stream, dst.open('xb') as output:
                for chunk in iter(lambda: stream.read(1 << 20), b''):
                    output.write(chunk)
                    sha.update(chunk)
            files[key] = (dst, sha.hexdigest())
    manifest = json.loads(files.pop('MANIFEST.json')[0].read_bytes())
    require(manifest['project_ref'] == os.environ.get('SUPABASE_PROJECT_REF', PROJECT) and 'backup_' + manifest['created_utc'] == prefix,
            'project or timestamp')
    require(files.keys() == manifest['files'].keys(), 'manifest membership')
    for key, (path, sha) in files.items():
        entry = manifest['files'][key]
        require(sha == entry['sha256'] and path.stat().st_size == entry['bytes'], 'asset integrity')
    return manifest, files


def records(path, legacy):
    with gzip.open(path, 'rt', encoding='utf8') as f:
        if legacy:
            # Recover original JSON tokens, including decimals.
            data = f.read().strip()
            require(data.startswith('[') and data.endswith(']'), 'invalid legacy table')
            decoder = json.JSONDecoder(parse_float=Decimal)
            require(isinstance(decoder.decode(data), list), 'invalid legacy array')
            pos = 1
            while pos < len(data) - 1:
                if data[pos] in ' \r\n\t,':
                    pos += 1
                    continue
                _, end = decoder.raw_decode(data, pos)
                yield data[pos:end]
                pos = end
        else:
            yield from f


def balances(table, row, totals):
    if table == 'app_private.money_month_close':
        group = ('close', row['tenant_id'], row['month'], row['clinic_key'])
        for k, amount in row['fields'].items():
            if isinstance(amount, (Decimal, int)) and not isinstance(amount, bool):
                totals[group + (k,)] += Decimal(amount)
    if table == 'public.sync_rows' and not row['_deleted']:
        payload = row['payload'] or {}
        group = ('sync', row['user_id'], row['entity'], row.get('clinic_id'))

        def add(field, amount):
            if isinstance(amount, bool):
                return
            if isinstance(amount, (int, Decimal)) or (
                    isinstance(amount, str) and re.fullmatch(r'-?[0-9]+(?:[.][0-9]+)?', amount)):
                totals[group + (field,)] += Decimal(amount)

        for field in MONEY_FIELDS:
            add(field, payload.get(field))
        items = payload.get('installments')
        if isinstance(items, list):
            for item in items:
                if isinstance(item, dict) and item.get('_deleted') in (None, False, 0, ''):
                    add('installments.amount', item.get('amount'))


def replay(db, archive, root, *, postgres=False):
    manifest, files = unpack(archive, root)
    version = manifest.get('format', 1)
    require(version in (1, 2), 'unsupported')
    legacy = version == 1
    tables = ({'public.sync_rows': 'sync_rows.ndjson.gz', 'auth.users': 'auth_users.json.gz',
               **{'public.' + t: t + '.json.gz' for t in LEGACY}}
              if legacy else {k: filename(k) for k in KEYS})
    db.executescript("""
        create table rows_data(section text, pk text, raw text not null, primary key(section,pk));
        create table objects(key text primary key, sha text, body blob);
        create table links(owner text,patient text,kind text,asset text,checksum text);
        create table patients(owner text,patient text,primary key(owner,patient));
    """)
    mirror = manifest.get('object_mirror') is True
    for label in set(files) - set(tables.values()):
        meta = manifest['files'][label]
        require(mirror and label == 'object_' + hashlib.sha256(meta['key'].encode()).hexdigest(),
                'unexpected entry')
        db.execute('insert into objects values (?,?,?)',
                   (meta['key'], meta['sha256'], files[label][0].read_bytes()))
    expected = Counter()
    # The earliest v2 exports predate independent receipt checks. Keep them
    # readable and distinguish their coverage in the aggregate report.
    checks = manifest.get('sync', {}).get('row_checks', {})
    if 'row_checks' in manifest.get('sync', {}):
        require(not legacy and isinstance(checks, dict) and set(checks) == set(CHECKED_TABLES),
                'incomplete row checks')
    total = high = number = 0
    for table, label in tables.items():
        count = 0
        for line in records(files[label][0], legacy and table != 'public.sync_rows'):
            row = json.loads(line, parse_float=Decimal)
            key = [row[k] for k in KEYS[table].split()]
            require(all(k is not None for k in key), 'missing key')
            db.execute('insert into rows_data values (?,?,?)', (table, json.dumps(key), line))
            balances(table, row, expected)
            count += 1
            if table != 'public.sync_rows':
                continue
            owner, kind, rid = key
            seq = row['server_seq']
            number += 1
            total += seq
            high = max(high, seq)
            if row['_deleted']:
                continue
            payload = row['payload'] or {}
            if kind == 'patients':
                db.execute('insert into patients values (?,?)', (owner, rid))
            elif payload.get('patient_id') or kind == 'xrays':
                db.execute('insert into links values (?,?,?,?,?)',
                           (owner, payload.get('patient_id'), kind,
                            payload.get('file_key') or rid, payload.get('checksum')))
        require(count == manifest['files'][label]['rows'], 'wrong row count')
    require(number == manifest['sync_rows_expected'], 'missing sync rows')
    if not legacy:
        stamp = manifest['sync']
        require((number, high, total) == (int(stamp['n']), int(stamp['hi']), int(stamp['total'])),
                'sync sequence mismatch')
    db.commit()
    require(db.execute('pragma integrity_check').fetchone() == ('ok',), 'staging integrity')
    for table, expected_hash in checks.items():
        # Insertion order reproduces the server's key ordering, including
        # typed timestamps, numeric keys and the server's text collation.
        check = hashlib.sha256()
        for raw, in db.execute('select raw from rows_data where section=? order by rowid', (table,)):
            row_hash = hashlib.sha256(raw.removesuffix('\n').encode('utf8')).hexdigest()
            check.update(row_hash.encode('ascii'))
        require(check.hexdigest() == expected_hash, 'server row digest mismatch')
    actual = Counter()
    for table, raw in db.execute('select section,raw from rows_data where section in (?,?)',
                                 ('app_private.money_month_close', 'public.sync_rows')):
        balances(table, json.loads(raw, parse_float=Decimal), actual)
    require(dict(actual) == dict(expected), 'balances mismatch')
    if not legacy:
        controls = Counter()
        for row in manifest['controls']:
            controls[tuple(row[:-1])] += Decimal(row[-1])
        require(dict(controls) == dict(actual),
                'server balances mismatch')
    unresolved = db.execute("""select count(*) from links l where l.patient is not null
        and not exists (select 1 from patients p
          where p.owner=l.owner and p.patient=l.patient)""").fetchone()[0]
    checked = cold_rows = 0
    if mirror:
        from restore_images import verify_cold_archive
        keys = {key for key, in db.execute("select key from objects")}
        for owner in {key.split('/')[0] for key in keys}:
            cold_rows += verify_cold_archive(owner, keys,
                lambda key: db.execute('select body from objects where key=?', (key,)).fetchone()[0])
        logged = db.execute("select count(*) from rows_data where section='public.archive_log'").fetchone()[0]
        require(not logged or cold_rows, 'archive metadata without bundles')
        for owner, key, checksum in db.execute("select owner,asset,checksum from links where kind='xrays'"):
            require(key.startswith(owner + '/') and '/thumb/' not in key, 'object scope')
            full = owner + '/full/' + key[len(owner) + 1:]
            item = db.execute('select sha,body from objects where key in (?,?) order by key=? desc limit 1',
                              (key, full, key)).fetchone()
            require(item and hashlib.sha256(item[1]).hexdigest() == item[0], 'missing image')
            if checksum:
                require(item[0] == checksum, 'image mismatch')
            checked += 1
    postgres_tables = 0
    if postgres and not legacy:
        from restore_postgres import verify_postgres
        postgres_tables = verify_postgres(db, actual, (number, high, total), unresolved)
    return dict(format=version, tables=len(tables), rows=number, balances=len(actual), cold_rows=cold_rows,
                unresolved_links=unresolved, images_verified=checked, object_mirror=mirror,
                checked_tables=len(checks), postgres_tables=postgres_tables)


def restore(archive, *, postgres=False):
    start = time.monotonic()
    with tempfile.TemporaryDirectory() as tmp, localcontext() as ctx:
        ctx.prec = 80
        db = sqlite3.connect(Path(tmp) / 'recovery.sqlite')
        try:
            result = replay(db, archive, Path(tmp), postgres=postgres)
        finally:
            db.close()
    return dict(result, elapsed_ms=round((time.monotonic() - start) * 1000))


if __name__ == '__main__':
    try:
        report = restore(Path(sys.argv[1]), postgres=os.environ.get('RESTORE_POSTGRES') == '1')
        Path(sys.argv[2]).write_text(json.dumps(report))
        print('Isolated restore verified. Format', report['format'], 'tables', report['tables'],
              'elapsed_ms', report['elapsed_ms'], 'checked_tables', report['checked_tables'],
              'postgres_tables', report['postgres_tables'])
    except Exception as error:
        sys.exit('Restore failed: ' + type(error).__name__)
