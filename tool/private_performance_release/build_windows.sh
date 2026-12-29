#!/usr/bin/env bash
set -euo pipefail
umask 077
: "${RUNNER_TEMP:?Disposable hosted runner required}"
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_OS:-}" == Windows ]]
[[ "$BUILD_NUM" =~ ^[0-9]+$ ]]
scratch=$(mktemp -d "$(cygpath -u "$RUNNER_TEMP")/clinic-win-build.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
python - "$(cygpath -m "$scratch/defines.json")" <<'PY'
import os, json, re, sys, base64
from pathlib import Path
from urllib.parse import urlsplit
try:
    u=urlsplit(os.environ['SUPABASE_URL'])
    assert u.scheme=='https' and u.hostname and not u.username and not u.password and not u.query and not u.fragment
    key=os.environ['SUPABASE_ANON_KEY']
    if not re.fullmatch(r'sb_publishable_[A-Za-z0-9_-]+',key):
        parts=key.split('.')
        assert len(parts)==3 and all(parts)
        p=json.loads(base64.urlsafe_b64decode(parts[1]+'='*(-len(parts[1])%4)))
        assert p.get('role')=='anon'
    data={name:os.environ.get(name,'') for name in ('SUPABASE_URL','SUPABASE_ANON_KEY','R2_WORKER','PHONE_IDENTITY','COLD_FETCH','GOOGLE_WEB_CLIENT_ID')}
    Path(sys.argv[1]).write_text(json.dumps(data),encoding='utf-8')
    print('Public cloud configuration valid. Optional client inputs present: '+', '.join(k for k in data if k not in ('SUPABASE_URL','SUPABASE_ANON_KEY') and data[k]))
except Exception:
    print('::error::Missing or malformed public cloud configuration.')
    raise SystemExit(1)
PY
unset SUPABASE_URL SUPABASE_ANON_KEY R2_WORKER PHONE_IDENTITY COLD_FETCH GOOGLE_WEB_CLIENT_ID
if ! flutter build windows --release --obfuscate --split-debug-info=build/symbols --build-name="1.0.$BUILD_NUM" --build-number="$BUILD_NUM" --dart-define-from-file="$(cygpath -m "$scratch/defines.json")" > "$scratch/build.log" 2>&1; then
  echo '::error::Windows Release compilation failed (private build log withheld).'
  if grep -Eq 'CMake Error|error C[0-9]{4}|LNK[0-9]{4}' "$scratch/build.log"; then echo 'Failure category: native CMake/MSVC/linker.'; fi
  if grep -Eq 'Error: |Compilation failed' "$scratch/build.log"; then echo 'Failure category: Flutter/Dart or dependency.'; fi
  exit 1
fi
test -s build/windows/x64/runner/Release/dental_clinic_flutter.exe
test -s build/windows/x64/runner/Release/flutter_windows.dll
test -s build/windows/x64/runner/Release/data/app.so
test -n "$(find build/symbols -type f -print -quit)"
echo "Verified Release build and private obfuscation symbols for build $BUILD_NUM."
