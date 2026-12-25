#!/usr/bin/env bash
# Boot only the fresh synthetic clinic_qa AVD on an isolated CI runner.
# Official options: https://developer.android.com/studio/run/emulator-acceleration
set -euo pipefail

: "${ANDROID_HOME:?Android SDK root required}"
: "${RUNNER_TEMP:?isolated runner temp directory required}"
emulator="$ANDROID_HOME/emulator/emulator"
adb="$ANDROID_HOME/platform-tools/adb"
log="$RUNNER_TEMP/emulator.log"
pid_file="$RUNNER_TEMP/clinic-qa-emulator.pid"
boot_timeout="${QA_EMULATOR_BOOT_TIMEOUT_SECONDS:-300}"
[[ "$boot_timeout" =~ ^[1-9][0-9]*$ ]] || { echo "::error::Invalid boot timeout"; exit 1; }

test -x "$emulator"
test -x "$adb"
"$emulator" -version

# SDK 37.3.10 emits a structured acceleration status. Do not let set -e
# obscure which preflight failed. Require the reported numeric zero AND KVM
# usable message, even if this SDK returns shell status 1 after the probe.
# The actual launch additionally requires -accel on (never falls back).
accel_rc=0
accel_output="$("$emulator" -accel-check 2>&1)" || accel_rc=$?
printf '%s\n' "$accel_output"
echo "Acceleration preflight exit: $accel_rc"
if (( accel_rc > 1 )) ||
   ! grep -Eq '^0[[:space:]]*$' <<< "$accel_output" ||
   ! grep -Eq '^KVM \(version [0-9]+\) is installed and usable\.[[:space:]]*$' <<< "$accel_output"; then
  echo "::error::KVM acceleration preflight did not prove a usable Linux hypervisor"
  exit 1
fi

# avdmanager and the emulator must see the same isolated AVD home. Capture
# the listing before matching; a failed pipe cannot silently terminate CI.
list_rc=0
avds="$("$emulator" -list-avds 2>&1)" || list_rc=$?
echo "AVD list preflight exit: $list_rc (home: ${ANDROID_AVD_HOME:-default})"
printf '%s\n' "$avds"
if (( list_rc != 0 )) ||
   ! grep -Eq '^[[:space:]]*clinic_qa[[:space:]]*$' <<< "$avds"; then
  echo "::error::The exact synthetic clinic_qa AVD is not discoverable"
  exit 1
fi
"$adb" start-server

# A watchdog distinguishes an exited emulator (immediate failure + stderr)
# from slow boot (bounded wait). Do not retry with weaker isolation/acceleration.
pid=""
cleanup_failure() {
  rc=$?
  if (( rc != 0 )); then
    echo "::group::Synthetic emulator startup log"
    if [[ -f "$log" ]]; then tail -n 200 "$log"; fi
    "$adb" devices -l || true
    echo "::endgroup::"
    if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; fi
  fi
}
trap cleanup_failure EXIT

# Native QA #7 showed software mode selected Lavapipe/llvmpipe Vulkan
# before the emulator exited during its first widget test. Try Android's
# documented SwiftShader GLES compatibility mode, not deprecated indirect.
# VM CPU acceleration remains on, with KVM checked before launch.
nohup "$emulator" -avd clinic_qa -port 5554 -no-window -no-audio \
  -no-boot-anim -no-snapshot -wipe-data -gpu swiftshader -feature -Vulkan -accel on \
  -memory 2048 -cores 2 > "$log" 2>&1 &
pid=$!
printf '%s\n' "$pid" > "$pid_file"
deadline=$((SECONDS + boot_timeout))
state=""
while (( SECONDS < deadline )); do
  if ! kill -0 "$pid" 2>/dev/null || [[ "$(ps -o stat= -p "$pid" | tr -d ' ' || true)" == Z* ]]; then
    if wait "$pid"; then code=0; else code=$?; fi
    echo "::error::Emulator exited before Android boot (exit $code)"
    exit 1
  fi
  state="$(timeout 5 "$adb" -s emulator-5554 get-state 2>/dev/null || true)"
  if [[ "$state" == device ]]; then
    boot="$(timeout 5 "$adb" -s emulator-5554 shell getprop sys.boot_completed 2>/dev/null | tr -d '\r' || true)"
    if [[ "$boot" == 1 ]]; then
      # Only run on the fresh synthetic AVD, with network radios disabled.
      # Confirm the smaller synthetic framebuffer and keep the display awake
      # during the device runner. Logical viewport remains phone-sized.
      "$adb" -s emulator-5554 shell wm size 720x1280
      "$adb" -s emulator-5554 shell wm density 280
      "$adb" -s emulator-5554 shell svc power stayon true
      "$adb" -s emulator-5554 shell input keyevent 82
      "$adb" -s emulator-5554 shell cmd connectivity airplane-mode enable
      "$adb" -s emulator-5554 shell svc wifi disable
      "$adb" -s emulator-5554 shell svc data disable
      echo "Synthetic Android emulator boot complete (PID $pid)"
      exit 0
    fi
  fi
  sleep 3
done
echo "::error::Synthetic emulator did not finish boot within ${boot_timeout}s (ADB state: ${state:-unavailable})"
exit 1
