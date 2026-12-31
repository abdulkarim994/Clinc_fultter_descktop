#!/usr/bin/env bash
# Native synthetic QA dependency warm-up only. Never retry device tests.
set -euo pipefail
log=$(mktemp "${RUNNER_TEMP:-/tmp}/clinic-qa-prewarm.XXXXXX")
trap 'rm -f "$log"' EXIT

for attempt in 1 2 3; do
  echo "Android native QA prewarm attempt $attempt/3"
  if flutter build apk --debug --no-track-widget-creation --target-platform=android-x64 \
      --target=integration_test/native_clinic_qa_test.dart 2>&1 | tee "$log"; then
    exit 0
  else
    # PIPESTATUS is meaningful only immediately after the failed pipeline.
    statuses=("${PIPESTATUS[@]}")
  fi
  exit_code=${statuses[0]}
  if (( statuses[1] != 0 )); then
    exit "${statuses[1]}"
  fi
  # Flutter already retries some Gradle failures. Add only a bounded
  # cooldown for the exact observed official Maven Central HTTP 429; do
  # not retry compilation, assertions, other hosts or arbitrary errors.
  if (( attempt == 3 )) || ! grep -Eq \
    "Could not (GET|HEAD) 'https://repo\.maven\.apache\.org/maven2/[^']+'\. Received status code 429 from server: Too Many Requests" "$log"; then
    exit "$exit_code"
  fi
  # If explicit compilation/test failures or other HTTP errors coexist,
  # fail immediately rather than treating a mixed failure as transient.
  if grep -Eiq 'Compilation failed|Compilation error|(^|[[:space:]])error:|Execution failed for task.*(compile|test)|Received status code (4[0-1][0-9]|42[0-8]|4[3-9][0-9]|5[0-9][0-9])' "$log"; then
    exit "$exit_code"
  fi
  delay=$((60 * attempt))
  echo "::warning::Official Maven Central rate limited dependency warm-up; retrying after ${delay}s."
  sleep "$delay"
done
