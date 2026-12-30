#!/usr/bin/env bash
# Use only a private staging directory. Existing m330 archives are supported.
set -euo pipefail
umask 077
: "${BACKUP_PASSPHRASE:?missing backup passphrase}"
dest="${2:?missing private working directory}"
sealed="$dest/backup.tar.gz.enc"
mac="$(dirname "$0")/backup_mac.py"
tag="$dest/backup.hmac"
opened="$dest/opened.tar.gz"
trap 'rm -f -- "$opened"' EXIT
rm -f -- "$dest/report.json"
if [[ "$1" != verify && "$1" != verify-legacy ]]; then
  [[ -s "$1" ]]
  openssl enc -aes-256-cbc -pbkdf2 -iter 600000 -salt -pass env:BACKUP_PASSPHRASE \
    -in "$1" -out "$sealed"
  python3 "$mac" sign "$sealed" "$tag"
  rm -f -- "$1"
  (cd "$dest" && sha256sum backup.tar.gz.enc > backup.sha256)
fi
# Older checksums contain the absolute path on the original runner.
expected=$(cut -c 1-64 "$dest/backup.sha256")
[[ "$expected" =~ ^[0-9a-f]{64}$ ]]
[[ "$expected" == "$(sha256sum "$sealed" | cut -c 1-64)" ]] || exit 1
if [[ "$1" == verify-legacy ]]; then
  [[ ! -e "$tag" ]]
else
  python3 "$mac" verify "$sealed" "$tag"
fi
openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 -pass env:BACKUP_PASSPHRASE \
  -in "$sealed" -out "$opened"
unset BACKUP_PASSPHRASE
python3 "$(dirname "$0")/restore_check.py" "$opened" "$dest/report.json"
