#!/usr/bin/env bash
set -euo pipefail
umask 077
: "${RUNNER_TEMP:?Disposable runner required}"
: "${ANDROID_HOME:?Android SDK required}"
: "${PANEL_RECIPIENT_CERT:?Public delivery certificate required}"
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_OS:-}" == Linux ]]
[[ ! -e android/app/dental_dev.jks ]] || { echo "::error::Unexpected existing signing material."; exit 1; }
scratch=$(mktemp -d "$RUNNER_TEMP/panel-release.XXXXXX")
artifact="$RUNNER_TEMP/control-panel-arm64-release.apk.cms"
cleanup() { rm -f android/app/dental_dev.jks; rm -rf "$scratch" build/app/outputs/apk build/app/outputs/flutter-apk; }
trap cleanup EXIT
rm -f "$artifact"
cp "$PANEL_RECIPIENT_CERT" "$scratch/recipient.pem"; unset PANEL_RECIPIENT_CERT
! grep -q 'PRIVATE KEY' "$scratch/recipient.pem"
openssl x509 -in "$scratch/recipient.pem" -noout -checkend 3600 >/dev/null 2>&1
python3 - "$scratch/defines.json" <<'PY'
import os, re, sys, json, base64
from pathlib import Path
from urllib.parse import urlsplit
try:
    u=urlsplit(os.environ["SUPABASE_URL"])
    assert u.scheme=="https" and u.hostname and not u.username and not u.password and not u.query and not u.fragment
    key=os.environ["SUPABASE_ANON_KEY"]
    if not re.fullmatch(r"sb_publishable_[A-Za-z0-9_-]+",key):
        parts=key.split("."); assert len(parts)==3 and all(parts)
        claim=json.loads(base64.urlsafe_b64decode(parts[1]+"="*(-len(parts[1])%4)))
        assert claim.get("role")=="anon"
    Path(sys.argv[1]).write_text(json.dumps({k:os.environ[k] for k in ("SUPABASE_URL","SUPABASE_ANON_KEY")}))
    print("Validated public client configuration; no elevated key.")
except Exception:
    print("::error::Missing or invalid public client configuration.")
    raise SystemExit(1)
PY
unset SUPABASE_URL SUPABASE_ANON_KEY
# A private fresh internal signer is required because the source's historical
# development key is not available and must not be silently reused.
DENTAL_DEV_STORE_PASSWORD=$(openssl rand -hex 24)
DENTAL_DEV_KEY_PASSWORD="$DENTAL_DEV_STORE_PASSWORD"
export DENTAL_DEV_STORE_PASSWORD DENTAL_DEV_KEY_PASSWORD
echo "::add-mask::$DENTAL_DEV_STORE_PASSWORD"
keytool -genkeypair -storetype JKS -keystore android/app/dental_dev.jks -storepass:env DENTAL_DEV_STORE_PASSWORD -keypass:env DENTAL_DEV_KEY_PASSWORD -alias dental -keyalg RSA -keysize 3072 -validity 3650 -dname 'CN=Clinic Admin internal trial' > "$scratch/keytool.log" 2>&1 || { echo "::error::Panel signer generation failed."; exit 1; }
keytool -exportcert -keystore android/app/dental_dev.jks -storepass:env DENTAL_DEV_STORE_PASSWORD -alias dental -file "$scratch/expected.der" > "$scratch/export.log" 2>&1
for attempt in 1 2 3; do
  if flutter build apk --release --target-platform=android-arm64 --split-per-abi --dart-define-from-file="$scratch/defines.json" > "$scratch/build.log" 2>&1; then break; else status=$?; fi
  if (( attempt == 3 )) || ! grep -Eq "Could not (GET|HEAD) 'https://repo\\.maven\\.apache\\.org/maven2/[^']+'\\. Received status code 429 from server: Too Many Requests" "$scratch/build.log"; then
    echo "::error::Panel Release compilation failed (private log withheld; exit $status)."
    if grep -Eiq 'Compilation error|Compilation failed|Error:' "$scratch/build.log"; then echo "Failure category: compilation or dependency."; fi
    exit "$status"
  fi
  echo 'Official Maven Central rate limit; bounded retry.'
  sleep "$((attempt * 60))"
done
apk=build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
test -s "$apk"
build_tools=$(find "$ANDROID_HOME/build-tools" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -1)
test -x "$build_tools/aapt" && test -x "$build_tools/apksigner" && test -x "$build_tools/zipalign"
"$build_tools/aapt" dump badging "$apk" > "$scratch/badging.log" 2>&1
grep -Eq "^package: name='com\\.dental\\.control'([[:space:]]|$)" "$scratch/badging.log"
! grep -Eq '^application-debuggable($|[[:space:]])' "$scratch/badging.log"
python3 - "$apk" "$scratch/defines.json" <<'PY'
import sys, json
from zipfile import ZipFile
from urllib.parse import urlsplit
from pathlib import Path
with ZipFile(sys.argv[1]) as z:
    names=set(z.namelist())
    assert {p.split("/")[1] for p in names if p.startswith("lib/") and p.endswith(".so")}=={"arm64-v8a"}
    assert {"AndroidManifest.xml","lib/arm64-v8a/libapp.so","lib/arm64-v8a/libflutter.so"} <= names
    host=urlsplit(json.loads(Path(sys.argv[2]).read_text())["SUPABASE_URL"]).hostname
    assert host.encode() in z.read("lib/arm64-v8a/libapp.so"), "Cloud host not compiled in"
print("Panel package and sole ARM64 AOT verified; actual cloud endpoint compiled in.")
PY
verify_signer() {
  local candidate="$1" mode
  if "$build_tools/apksigner" verify --verbose --print-certs --print-certs-pem "$candidate" > "$scratch/signer.log" 2>&1; then
    mode=pem
  else
    "$build_tools/apksigner" verify --verbose --print-certs "$candidate" > "$scratch/signer.log" 2>&1 || {
      echo 'Cryptographic APK signature verification did not succeed.'
      return 1
    }
    mode=digest
  fi
  python3 - "$scratch/expected.der" "$scratch/signer.log" "$mode" <<'PYVERIFY'
import base64, hashlib, re, sys
from pathlib import Path
expected = hashlib.sha256(Path(sys.argv[1]).read_bytes()).hexdigest()
report = Path(sys.argv[2]).read_text()
mode = sys.argv[3]
if mode == "pem":
    certs = re.findall(r"-----BEGIN CERTIFICATE-----\s*([\s\S]*?)-----END CERTIFICATE-----", report)
    actual = [hashlib.sha256(base64.b64decode("".join(x.split()), validate=True)).hexdigest() for x in certs]
else:
    digests = re.findall(r"(?im)^\s*Signer\s+#\d+\s+certificate\s+SHA-256\s+digest:\s*([0-9a-f:]+)\s*$", report)
    actual = [x.replace(":", "").lower() for x in digests]
if actual != [expected]:
    print("Signer count/fingerprint mismatch; expected one trial signer. Expected " + expected + "; observed " + ",".join(actual))
    raise SystemExit(1)
PYVERIFY
}
if verify_signer "$apk" && "$build_tools/zipalign" -c -P 16 4 "$apk" > "$scratch/align.log" 2>&1; then
  echo 'Gradle panel APK has intended signer and valid alignment.'
else
  aligned="$apk"
  if ! "$build_tools/zipalign" -c -P 16 4 "$apk" > "$scratch/align.log" 2>&1; then
    aligned="$scratch/aligned.apk"
    "$build_tools/zipalign" -f -P 16 4 "$apk" "$aligned" > "$scratch/align.log" 2>&1
  fi
  signed="$scratch/signed.apk"
  "$build_tools/apksigner" sign --ks android/app/dental_dev.jks --ks-key-alias dental --ks-pass env:DENTAL_DEV_STORE_PASSWORD --key-pass env:DENTAL_DEV_KEY_PASSWORD --out "$signed" "$aligned" > "$scratch/sign.log" 2>&1 || { echo '::error::Explicit panel signing failed.'; exit 1; }
  verify_signer "$signed"; "$build_tools/zipalign" -c -P 16 4 "$signed" > "$scratch/align.log" 2>&1
  apk="$signed"
fi
unset DENTAL_DEV_STORE_PASSWORD DENTAL_DEV_KEY_PASSWORD
"$build_tools/aapt" dump badging "$apk" > "$scratch/final.log" 2>&1
grep -Eq "^package: name='com\\.dental\\.control'([[:space:]]|$)" "$scratch/final.log"
! grep -Eq '^application-debuggable($|[[:space:]])' "$scratch/final.log"
echo 'Verified non-debuggable signed panel ARM64 Release.'
openssl cms -encrypt -binary -aes-256-gcm -in "$apk" -outform DER -out "$scratch/artifact.cms" -recip "$scratch/recipient.pem" -keyopt rsa_padding_mode:oaep -keyopt rsa_oaep_md:sha256 -keyopt rsa_mgf1_md:sha256
test -s "$scratch/artifact.cms"; mv "$scratch/artifact.cms" "$artifact"
echo 'Encrypted panel artifact ready.'
