# Synthetic native device acceptance harness

This opt-in harness uses Flutter's official SDK `integration_test` binding
and the app's real clinic widgets and SQLCipher repository. It is distinct
from the existing host widget/unit tests and Android/Windows compile-only CI.

**Not yet executed on a device.** A successful regular CI build or host
widget run is not evidence that these native tests passed. The new workflow is
`Native device QA (synthetic)` (`.github/workflows/native-qa.yml`). Because
manual dispatch is unavailable before a new workflow is on the default
branch, synchronization of **PR #388 only** (head
`fix/clinic-stabilization-2026-12-25`, base
`fix/clinic-stabilization-2026-12-22`, same exact repository) also starts both
jobs. Later pushes supersede in-flight runs; unrelated PRs/forks are skipped.
No default branch merge is required. Manual dispatch is allowed only for the
exact stabilization branch, once GitHub recognizes the workflow.
It does not deploy, sign a release, access Supabase, use repository secrets,
or need a Google account. The explicit fake transport fixture is not a
live-network/API acceptance test.

### Exact local commands (fresh disposable checkout only)

Use the app's pinned Flutter 3.44.8 (Dart 3.12.2) SDK and Android SDK or
Windows Visual Studio C++ desktop tooling:

```sh
git worktree add --detach ../clinic-native-qa HEAD
cd ../clinic-native-qa
python tool/prepare_native_qa.py --disposable-checkout
flutter pub get
flutter devices
```

The preparation command locally adds the SDK integration dev dependency,
materializes the test template under `integration_test/`, replaces the
Firebase configuration with synthetic values, and disables the Android
Firebase initialization provider. It does not change the committed package
lock or any real application's persisted data. Do not commit the generated
files or run the preparation command in your normal checkout.

**Android:** the workflow uses GitHub’s official Ubuntu 26.04 runner SDK
(/usr/local/lib/android/sdk), explicitly adding its command line tools,
platform-tools and emulator directories to PATH. No installer action is
introduced. Use a freshly created/wiped emulator (not a phone running a
real clinic), no signed-in Google account. On a Linux machine with the
Android SDK and available KVM:

```sh
export ANDROID_HOME="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-/usr/local/lib/android/sdk}}"
export PATH="$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH"
sdkmanager --sdk_root="$ANDROID_HOME" --install "platform-tools" "emulator" "system-images;android-35;google_apis;x86_64"
echo no | avdmanager create avd --force --name clinic_qa --package "system-images;android-35;google_apis;x86_64" --device pixel_2
# Local emulator start (same supported rendering/CPU flags as CI):
emulator -accel-check
emulator -avd clinic_qa -port 5554 -wipe-data -no-snapshot -gpu swiftshader -feature -Vulkan -accel on
# In a separate terminal after boot:
adb -s emulator-5554 shell cmd connectivity airplane-mode enable
adb -s emulator-5554 shell svc wifi disable
adb -s emulator-5554 shell svc data disable
flutter test integration_test/native_clinic_qa_test.dart -d emulator-5554 --reporter expanded
```

**Windows:** run in a separate disposable checkout with no real clinic data.
The test never invokes the normal production main or opens its database.

```powershell
flutter config --enable-windows-desktop
flutter test integration_test/native_clinic_qa_test.dart -d windows --reporter expanded
```

On exit remove only your disposable worktree (from the original checkout).
Generated files are intentionally not tracked in the production build.

### Scenarios

* Thin patient directory service: synthetic 45 rows, first 20 then 40 then
  45 ordered unique results, exactly 20 requested per page, no full
  historical pull. This exercises the actual session logic on the native
  engine, not a physical swipe gesture or live Supabase performance.
* Actual shared profile screen: first open makes one summary request and
  zero visit/section requests; switching to visits displays skeleton,
  switching away cancels it, and opening appointments issues only its
  section request. Synthetic read-only preview leaves the local replica
  unchanged.
* Appointment local transition: only a confirmed local save materializes the
  exact registry record and activation marker. No external appointment
  service is contacted.
* Native encrypted SQLite: create a synthetic dirty visit, close the actual
  DB handle, reopen it, and verify dirty amount and exact active marker
  generation persist. This is a real native library/DB reopen, not a test of
  OS process death or cross-device network sync.

The runner uses native integration binding and fails if the native engine,
plugin, SQLCipher library or assertions fail. Neither the harness nor a
future green native run validates production auth, production latency,
multi-device synchronization, automatic cache eviction, physical phone
hardware, or full OS process restart; those remain separate acceptance
work. The preparation script and YAML can be checked separately without
launching either device runner.


### Measurement output (synthetic only)

Native device logs emit single-line `NATIVE_QA_METRIC` JSON for directory
pages, read-only first-open and offline active basic reopen, and encrypted
database create/edit/reopen operations. Each records a
real Stopwatch elapsed microsecond count on that device, fake-transport call
counts, and optional process resident memory in bytes before/after where available.
Profile metrics wait until the expected real widget is present, then record
summary/visit/section synthetic call counts and a process RSS sample. SQLite's
main-file byte count excludes WAL and other files. RSS is whole-process,
not a widget's exclusive memory or proof of leak absence. The same assertions
remain mandatory; timing and RSS have no pass/fail threshold. These are
synthetic native observations, not HTTP bandwidth, production before/after
comparison, or latency guarantees. No patient identifiers or payload content
are logged.


CI startup uses an explicit process watchdog (`tool/native_qa/start_android_emulator.sh`):
it starts ADB first, checks KVM acceleration, uses the supported software
GPU backend instead of deprecated `swiftshader_indirect`, rejects early
process exits, limits boot to 300 seconds, and prints emulator stderr on
failure. It does not retry automatically or disable CPU acceleration.
Official options: https://developer.android.com/studio/run/emulator-acceleration

Ubuntu CI also installs the distribution's signed runtime libraries for
PulseAudio, ALSA, graphics and XCB because the hosted runner is missing
`libpulse.so.0` even when emulator audio is disabled. It prints targeted
`ldd` diagnostics before starting the official SDK emulator; no extra package
repositories or third-party installer scripts are used.

Native run #5 reached actual Android boot, compiled and installed the APK,
and started the first case, then ADB reported the device offline. This is
an incomplete acceptance run, not evidence of passing Android tests. The
next runner warms the debug x64 build and native dependencies before starting
the emulator, retains the real integration-test runner, uses 720x1280 pixels
at 280 dpi (roughly the same phone-sized logical viewport as the previous
1080x1920/420), keeps the temporary emulator awake, and samples ADB state,
emulator RSS, host free memory, and cgroup memory events. It fails if the
emulator exits or stays offline; it does not reconnect or retry tests.
Flutter 3.44.8's test command has no prebuilt application binary flag,
so the warm build is not a substitute for the final test wrapper.

Native QA #7 lost the API 35 emulator after startup, with no host OOM evidence and Lavapipe/llvmpipe active. A single controlled GLES compatibility run uses documented `-gpu swiftshader -feature -Vulkan`; all tests, KVM and radio isolation remain unchanged. If that run also loses the emulator, report the hosted-device blocker rather than repeat speculative attempts. This is not a production graphics setting.
