"""Only a confirmed artifact plus a completed staging check may create a receipt."""
import json
import os
from pathlib import Path
import sys
from datetime import datetime, timezone
import urllib.request

from clinic_backup import request, require


def fetch(path):
    repo = os.environ['GITHUB_REPOSITORY']
    req = urllib.request.Request('https://api.github.com/repos/' + repo + '/actions/' + path,
                                 headers={'User-Agent':'DentShine-Recovery/2','Authorization': 'Bearer ' + os.environ['GH_TOKEN']})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        print('GitHub metadata API', e.code, file=sys.stderr)
        raise


def check_source(run):
    """Allow old unsigned archives only from the scheduled main workflow."""
    daily = run['head_branch'] == 'main' and run['event'] == 'schedule'
    manual = (run['event'] == 'workflow_dispatch' and
              run['head_branch'] in ('fix/clinic-dec22-performance', 'main'))
    require(run['path'] == '.github/workflows/backup.yml'
            and run['conclusion'] == 'success'
            and (run.get('head_repository') or {}).get('full_name') == os.environ['GITHUB_REPOSITORY']
            and (daily or manual), 'invalid source')
    return daily


def receipt(source, report):
    run = fetch(f'runs/{source}')
    require(run['path'] == '.github/workflows/backup.yml', 'wrong workflow')
    if source != int(os.environ['GITHUB_RUN_ID']):
        daily = check_source(run)
        require(daily or report['format'] == 2, 'invalid manual format')
    artifacts = fetch(f'runs/{source}/artifacts')['artifacts']
    artifact, = [a for a in artifacts if a['name'] == f'dentshine-backup-{source}' and not a['expired']]
    require(artifact['size_in_bytes'] > 0 and
            datetime.fromisoformat(artifact['expires_at']) > datetime.now(timezone.utc),
            'unavailable artifact')
    at = datetime.fromisoformat(artifact['created_at']).isoformat()
    until = datetime.fromisoformat(artifact['expires_at']).isoformat()
    elapsed = int(report['elapsed_ms'])
    missing = int(report['unresolved_links'])
    version = int(report['format'])
    mirror = 'true' if report['object_mirror'] else 'false'
    result = request(f"""insert into app_private.backup_checks(run_id,archived_at,expires_at,
        recovered_at,elapsed_ms,format_version,object_mirror,unresolved_links)
        values ({source},'{at}','{until}',now(),{elapsed},{version},{mirror},{missing})
        on conflict(run_id) do update set recovered_at=excluded.recovered_at,
        elapsed_ms=excluded.elapsed_ms, unresolved_links=excluded.unresolved_links
        where backup_checks.archived_at=excluded.archived_at
          and backup_checks.format_version=excluded.format_version
          and backup_checks.object_mirror=excluded.object_mirror
        returning true as saved""", write=True)
    require(result == [{'saved': True}], 'missing receipt')


if __name__ == '__main__':
    try:
        data = json.loads(Path(sys.argv[2]).read_bytes())
        if sys.argv[1] == 'check-source':
            print('daily' if check_source(data) else 'manual')
        else:
            receipt(int(sys.argv[1]), data)
    except Exception as error:
        sys.exit('Recovery status could not be recorded: ' + type(error).__name__)
