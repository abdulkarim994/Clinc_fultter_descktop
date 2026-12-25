#!/usr/bin/env bash
# Secret-bearing build output must not be printed or uploaded. This script
# intentionally emits only bounded diagnostics and verification outcomes.
set -euo pipefail
umask 077
: "${RUNNER_TEMP:?Disposable hosted runner required}"
: "${ANDROID_HOME:?Android SDK required}"
: "${TRIAL_OWNER_SHA256:?Exact owner SHA-256 required}"
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_OS:-}" == Linux ]] || exit 1
[[ ! -e android/key.properties && ! -e android/app/dental_dev.jks ]] || {
  echo "::error::Unexpected existing signing material; refusing trial build."
  exit 1
}
scratch=$(mktemp -d "$RUNNER_TEMP/clinic-private-trial.XXXXXX")
artifact="$RUNNER_TEMP/clinic-owner-arm64-release.apk.cms"
rm -f "$artifact"
cleanup() {
  rm -f android/key.properties
  rm -rf "$scratch" build/app/outputs/flutter-apk build/app/outputs/apk
}
trap cleanup EXIT
cp tool/trial_release/recipient-cert.pem "$scratch/recipient.pem"
# Do not accept a private key (only its associated public RSA certificate).
if grep -q 'PRIVATE KEY' "$scratch/recipient.pem"; then
  echo "::error::Recipient input must be a public certificate, never a private key."
  exit 1
fi
openssl x509 -in "$scratch/recipient.pem" -noout -checkend 3600 > /dev/null 2>&1 || {
  echo "::error::Recipient certificate invalid or expires too soon."
  exit 1
}
# Verify RSA OAEP + authenticated content encryption before costly compilation.
printf 'trial encryption probe' | openssl cms -encrypt -binary -aes-256-gcm -outform DER \
  -out "$scratch/probe.cms" -recip "$scratch/recipient.pem" \
  -keyopt rsa_padding_mode:oaep -keyopt rsa_oaep_md:sha256 -keyopt rsa_mgf1_md:sha256 2>/dev/null || {
  echo "::error::Recipient certificate must support RSA-OAEP SHA-256."
  exit 1
}
# Keep all compile-time values in a protected runner-local JSON file. Never
# echo raw or base64-transformed values, including on compiler failure.
python3 - "$scratch/defines.json" <<'PY'
import base64, json, os, re, sys
from pathlib import Path
from urllib.parse import urlsplit

def reject():
    print("::error::Missing or malformed public client configuration, or preview owner digest.", file=sys.stderr)
    raise SystemExit(1)
try:
    digest = os.environ["TRIAL_OWNER_SHA256"]
    if not re.fullmatch(r"[0-9a-f]{64}", digest):
        reject()
    url = urlsplit(os.environ["SUPABASE_URL"])
    if url.scheme != "https" or not url.hostname or url.username or url.password:
        reject()
    key = os.environ["SUPABASE_ANON_KEY"]
    if not re.fullmatch(r"sb_publishable_[A-Za-z0-9_-]+", key):
        parts = key.split(".")
        if len(parts) != 3 or not all(parts):
            reject()
        payload = json.loads(base64.urlsafe_b64decode(parts[1] + "=" * (-len(parts[1]) % 4)))
        if payload.get("role") != "anon":
            reject()  # service-role keys must never be compiled into clients.
    data = {
        "CLINIC_STABILIZATION_PREVIEW": "true",
        "CLINIC_STABILIZATION_PREVIEW_OWNER_UID_SHA256": digest,
        **{name: os.environ[name] for name in ("SUPABASE_URL", "SUPABASE_ANON_KEY")},
        **{name: os.environ.get(name, "") for name in
           ("R2_WORKER", "PHONE_IDENTITY", "COLD_FETCH", "GOOGLE_WEB_CLIENT_ID")},
    }
    Path(sys.argv[1]).write_text(json.dumps(data))
except Exception:
    reject()
PY

# New ephemeral trial signing key; never uses original app signing material.
export TRIAL_KEY_PASSWORD
TRIAL_KEY_PASSWORD=$(openssl rand -hex 24)
echo "::add-mask::$TRIAL_KEY_PASSWORD"
keytool -genkeypair -storetype PKCS12 -keystore "$scratch/trial.p12" \
  -storepass:env TRIAL_KEY_PASSWORD -keypass:env TRIAL_KEY_PASSWORD -alias trial \
  -keyalg RSA -keysize 3072 -validity 3650 -dname 'CN=Clinic side-by-side trial' \
  > "$scratch/keytool.log" 2>&1 || { echo "::error::Trial signing key generation failed."; exit 1; }
keytool -exportcert -storetype PKCS12 -keystore "$scratch/trial.p12" \
  -storepass:env TRIAL_KEY_PASSWORD -alias trial -file "$scratch/trial-cert.der" \
  > "$scratch/keytool-export.log" 2>&1 || { echo "::error::Trial signing certificate export failed."; exit 1; }
printf '%s\n' "$TRIAL_KEY_PASSWORD" > "$scratch/signing-password.txt"
printf 'storeFile=%s\nstorePassword=%s\nkeyAlias=trial\nkeyPassword=%s\n' \
  "$scratch/trial.p12" "$TRIAL_KEY_PASSWORD" "$TRIAL_KEY_PASSWORD" > android/key.properties
# Remove the source secrets from the child-process environment. Gradle receives
# only Flutter's private defines file and the ephemeral signing properties.
unset TRIAL_OWNER_SHA256 SUPABASE_URL SUPABASE_ANON_KEY \
  R2_WORKER PHONE_IDENTITY COLD_FETCH GOOGLE_WEB_CLIENT_ID TRIAL_KEY_PASSWORD
export ORG_GRADLE_PROJECT_trialSuffix=true
for attempt in 1 2 3; do
  if flutter build apk --release --target-platform=android-arm64 --split-per-abi \
      --dart-define-from-file="$scratch/defines.json" > "$scratch/build.log" 2>&1; then
    break
  else
    status=$?
  fi
  # Explicit rate limits only; never reveal the secret-bearing build log.
  if (( attempt == 3 )) || ! grep -Eq \
      "Could not (GET|HEAD) 'https://repo\.maven\.apache\.org/maven2/[^']+'\. Received status code 429 from server: Too Many Requests" "$scratch/build.log"; then
    echo "::error::Release compilation failed (private build log withheld, exit $status)."
    exit "$status"
  fi
  if grep -Eiq 'Compilation failed|Compilation error|Execution failed for task.*(compile|test)|Received status code (4[0-1][0-9]|42[0-8]|4[3-9][0-9]|5[0-9][0-9])' "$scratch/build.log"; then
    echo "::error::Release compilation failed with mixed errors; private log withheld."
    exit "$status"
  fi
  echo "::warning::Official Maven Central rate limited dependency resolution; bounded cooldown."
  sleep "$((attempt * 60))"
done
apk=build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
test -s "$apk" || { echo "::error::Expected release APK missing."; exit 1; }
# The SDK build recently installed by Flutter supplies the Android tooling.
build_tools=$(find "$ANDROID_HOME/build-tools" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -1)
test -x "$build_tools/aapt" && test -x "$build_tools/apksigner" && test -x "$build_tools/zipalign" || {
  echo "::error::Android APK verification tools missing."
  exit 1
}
"$build_tools/aapt" dump badging "$apk" > "$scratch/badging.log" 2>&1
grep -Eq "^package: name='com\.dental\.clinic\.debug'([[:space:]]|$)" "$scratch/badging.log"
if grep -Eq '^application-debuggable($|[[:space:]])' "$scratch/badging.log"; then
  echo "::error::APK is debuggable; refusing trial delivery."
  exit 1
fi
python3 - "$apk" <<'PY'
from zipfile import ZipFile
import sys
with ZipFile(sys.argv[1]) as archive:
    libs = {name.split("/")[1] for name in archive.namelist()
            if name.startswith("lib/") and name.endswith(".so")}
    assert libs == {"arm64-v8a"}, "Unexpected native ABI set: " + ",".join(sorted(libs))
    assert "lib/arm64-v8a/libapp.so" in archive.namelist(), "Release Flutter AOT missing"
    assert "lib/arm64-v8a/libflutter.so" in archive.namelist(), "ARM64 Flutter engine missing"
PY
# Verify Gradle's signed output first, and only explicitly re-sign if the
# exact intended certificate or aligned output cannot be proven.
verify_exact_signer() {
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
  python3 - "$scratch/trial-cert.der" "$scratch/signer.log" "$mode" <<'PYVERIFY'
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

if verify_exact_signer "$apk" && "$build_tools/zipalign" -c -P 16 4 "$apk" > "$scratch/final-align.log" 2>&1; then
  echo 'Gradle APK already has the exact trial signer and valid alignment.'
else
  aligned="$apk"
  if ! "$build_tools/zipalign" -c -P 16 4 "$apk" > "$scratch/align.log" 2>&1; then
    aligned="$scratch/aligned.apk"
    "$build_tools/zipalign" -f -P 16 4 "$apk" "$aligned" > "$scratch/align.log" 2>&1 || {
      echo "::error::APK alignment failed."; exit 1;
    }
  fi
  signed="$scratch/verified-release.apk"
  # apksigner's file: password source consumes successive lines, so one
  # protected line must be read into one environment variable instead.
  # env: lookup is independent for each argument.
  TRIAL_KEY_PASSWORD=$(<"$scratch/signing-password.txt")
  export TRIAL_KEY_PASSWORD
  if ! "$build_tools/apksigner" sign --ks "$scratch/trial.p12" --ks-type PKCS12 \
    --ks-key-alias trial --ks-pass env:TRIAL_KEY_PASSWORD \
    --key-pass env:TRIAL_KEY_PASSWORD --out "$signed" "$aligned" \
    > "$scratch/sign.log" 2>&1; then
    unset TRIAL_KEY_PASSWORD
    if grep -Eiq 'password|UnrecoverableKey|keystore was tampered' "$scratch/sign.log"; then
      echo "::error::Explicit release signing failed: password or key recovery."
    elif grep -Eiq 'alias|entry' "$scratch/sign.log"; then
      echo "::error::Explicit release signing failed: key alias or entry."
    elif grep -Eiq 'align|zip' "$scratch/sign.log"; then
      echo "::error::Explicit release signing failed: ZIP alignment or archive."
    else
      echo "::error::Explicit release signing failed: unclassified signer error."
    fi
    exit 1
  fi
  unset TRIAL_KEY_PASSWORD
  "$build_tools/zipalign" -c -P 16 4 "$signed" > "$scratch/final-align.log" 2>&1 || {
    echo "::error::Final signed APK alignment failed."; exit 1;
  }
  verify_exact_signer "$signed" || { echo "::error::Final trial certificate verification failed."; exit 1; }
  apk="$signed"
fi
# Keep final package+ABI/AOT assertions after explicit signing as well.
"$build_tools/aapt" dump badging "$apk" > "$scratch/final-badging.log" 2>&1
grep -Eq "^package: name='com\.dental\.clinic\.debug'([[:space:]]|$)" "$scratch/final-badging.log"
if grep -Eq '^application-debuggable($|[[:space:]])' "$scratch/final-badging.log"; then
  echo "::error::Final APK is debuggable.";
  exit 1
fi
python3 - "$apk" <<'PYABI'
from zipfile import ZipFile
import sys
with ZipFile(sys.argv[1]) as archive:
    paths=set(archive.namelist())
    assert {name.split("/")[1] for name in paths if name.startswith("lib/") and name.endswith(".so")} == {"arm64-v8a"}
    assert {"lib/arm64-v8a/libapp.so", "lib/arm64-v8a/libflutter.so"} <= paths
PYABI
echo 'Verified side-by-side package, non-debuggable release, ARM64 AOT, valid APK signature.'
# Only encrypted authenticated CMS content leaves the runner.
openssl cms -encrypt -binary -aes-256-gcm -in "$apk" -outform DER -out "$scratch/artifact.cms" \
  -recip "$scratch/recipient.pem" -keyopt rsa_padding_mode:oaep \
  -keyopt rsa_oaep_md:sha256 -keyopt rsa_mgf1_md:sha256
test -s "$scratch/artifact.cms"
mv "$scratch/artifact.cms" "$artifact"
echo "Encrypted trial artifact ready; no raw APK is uploaded."
