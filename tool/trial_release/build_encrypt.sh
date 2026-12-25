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
expected_signer=$(openssl dgst -sha256 -r "$scratch/trial-cert.der" | awk '{print tolower($1)}')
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
test -x "$build_tools/aapt" && test -x "$build_tools/apksigner" || {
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
"$build_tools/apksigner" verify --verbose --print-certs "$apk" > "$scratch/signer.log" 2>&1
actual_signer=$(awk -F ': ' '/Signer #1 certificate SHA-256 digest:/ {print tolower($2)}' "$scratch/signer.log")
[[ "$actual_signer" == "$expected_signer" && "$actual_signer" =~ ^[0-9a-f]{64}$ ]] || {
  echo "::error::APK signature did not match the newly generated trial signer."
  exit 1
}
echo 'Verified side-by-side package, non-debuggable release, ARM64 AOT, valid APK signature.'
# Only encrypted authenticated CMS content leaves the runner.
openssl cms -encrypt -binary -aes-256-gcm -in "$apk" -outform DER -out "$scratch/artifact.cms" \
  -recip "$scratch/recipient.pem" -keyopt rsa_padding_mode:oaep \
  -keyopt rsa_oaep_md:sha256 -keyopt rsa_mgf1_md:sha256
test -s "$scratch/artifact.cms"
mv "$scratch/artifact.cms" "$artifact"
echo "Encrypted trial artifact ready; no raw APK is uploaded."
