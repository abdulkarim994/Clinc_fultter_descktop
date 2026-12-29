#!/usr/bin/env bash
# The output contains sensitive data. Use only a private temporary directory.
set -euo pipefail
umask 077
: "${SUPABASE_MGMT_TOKEN:?missing Supabase management credential}"
exec python3 "$(dirname "$0")/clinic_backup.py" export "${1:?supply a private output directory}"
