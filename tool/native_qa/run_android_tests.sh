#!/usr/bin/env bash
# Device-hosted Flutter assertions; only monitor the health of the synthetic
# emulator. No retries, reboots, ADB reconnects, network, or patient data.
set -euo pipefail
: "${ANDROID_HOME:?Android SDK root required}"
: "${RUNNER_TEMP:?isolated runner temp required}"
adb="$ANDROID_HOME/platform-tools/adb"
health="$RUNNER_TEMP/clinic-qa-device-health.log"
emu_pid="$(cat "$RUNNER_TEMP/clinic-qa-emulator.pid")"
test -n "$emu_pid"
: > "$health"

sample_health() {
  local state
  state="$(timeout 5 "$adb" -s emulator-5554 get-state 2>/dev/null || true)"
  {
    date -u '+%Y-%m-%dT%H:%M:%SZ'
    printf 'adb-state=%s\n' "${state:-unavailable}"
    ps -o pid=,stat=,rss=,pcpu= -p "$emu_pid" || true
    free -m || true
    if [[ -r /sys/fs/cgroup/memory.events ]]; then cat /sys/fs/cgroup/memory.events; fi
  } >> "$health"
  [[ "$state" == device ]]
}
if ! kill -0 "$emu_pid" 2>/dev/null || ! sample_health; then
  echo "::error::Synthetic emulator is not healthy before tests"
  exit 1
fi

# Keep normal flutter test (and its reporter/exit status) as the acceptance
# authority. The prewarm setup is not a test result. Poll only observed ADB
# state and resource counters while tests run.
# The headless AVD uses software GLES with Vulkan disabled. Keep the
# integration runner on Skia for that target only. Release builds are unchanged.
flutter test --no-enable-impeller --no-track-widget-creation integration_test/native_clinic_qa_test.dart -d emulator-5554 --reporter expanded &
test_pid=$!
cleanup() {
  if kill -0 "$test_pid" 2>/dev/null; then kill "$test_pid" 2>/dev/null || true; fi
}
trap cleanup EXIT
offline=0
while kill -0 "$test_pid" 2>/dev/null; do
  if ! kill -0 "$emu_pid" 2>/dev/null; then
    echo "::error::Synthetic emulator exited while integration tests were running"
    exit 1
  fi
  if sample_health; then
    offline=0
  else
    offline=$((offline + 1))
    if (( offline >= 3 )); then
      echo "::error::Synthetic emulator stayed offline during integration tests"
      exit 1
    fi
  fi
  sleep 5
done
# Preserve the actual Flutter test result (not the monitoring loop status).
rc=0
wait "$test_pid" || rc=$?
sample_health || true
exit "$rc"
