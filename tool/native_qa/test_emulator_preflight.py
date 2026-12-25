#!/usr/bin/env python3
"""Synthetic shell witness: no real emulator, SDK, device or network."""
import os
from pathlib import Path
import signal
import subprocess
import tempfile

SCRIPT = Path(__file__).with_name("start_android_emulator.sh")
EMULATOR = """#!/bin/bash
case "$1" in
  -version) echo 'SDK 37.3.10';;
  -accel-check)
    if [[ "$MODE" == bad_accel ]]; then
      printf 'accel:\\n1\\nKVM unavailable\\naccel\\n'
      exit 0
    fi
    printf 'accel:\\n0\\nKVM (version 12) is installed and usable.\\naccel\\n'
    if [[ "$MODE" == abnormal_exit ]]; then exit 2; fi
    exit 1
    ;;
  -list-avds)
    [[ "$MODE" == missing_avd ]] && exit 0
    printf 'clinic_qa\\r\\n'
    ;;
  -avd)
    printf '%s\\n' "$*" > "$RUNNER_TEMP/emulator-args"
    exec sleep 20
    ;;
  *) exit 1;;
esac
"""
ADB = """#!/bin/bash
printf '%s\\n' "$*" >> "$RUNNER_TEMP/adb-calls"
if [[ "$*" == *get-state* ]]; then echo device
elif [[ "$*" == *sys.boot_completed* ]]; then echo 1
fi
"""


def run(mode: str, message: str, success: bool) -> None:
    with tempfile.TemporaryDirectory() as t:
        root = Path(t)
        sdk = root / "sdk"
        emulator = sdk / "emulator" / "emulator"
        adb = sdk / "platform-tools" / "adb"
        for path, content in ((emulator, EMULATOR), (adb, ADB)):
            path.parent.mkdir(parents=True)
            path.write_text(content)
            path.chmod(0o755)
        env = {
            **os.environ,
            "ANDROID_HOME": str(sdk),
            "RUNNER_TEMP": str(root),
            "ANDROID_AVD_HOME": str(root / "isolated-avd"),
            "QA_EMULATOR_BOOT_TIMEOUT_SECONDS": "5",
            "MODE": mode,
        }
        result = subprocess.run(
            ["bash", str(SCRIPT.resolve())], env=env,
            text=True, capture_output=True, timeout=10,
        )
        try:
            assert (result.returncode == 0) == success, result
            assert message in result.stdout, result
            if success:
                assert "Acceleration preflight exit: 1" in result.stdout
                args = (root / "emulator-args").read_text()
                assert "-accel on" in args and "-avd clinic_qa" in args
                calls = (root / "adb-calls").read_text()
                assert "airplane-mode enable" in calls
                assert "svc wifi disable" in calls and "svc data disable" in calls
            else:
                assert not (root / "emulator-args").exists()
        finally:
            pid_path = root / "clinic-qa-emulator.pid"
            if pid_path.exists():
                try:
                    os.kill(int(pid_path.read_text()), signal.SIGTERM)
                except ProcessLookupError:
                    pass
        print(f"PASS {mode}")


if __name__ == "__main__":
    run("usable_exit_one", "boot complete", True)
    run("bad_accel", "KVM acceleration preflight did not prove", False)
    run("abnormal_exit", "KVM acceleration preflight did not prove", False)
    run("missing_avd", "exact synthetic clinic_qa AVD is not discoverable", False)
