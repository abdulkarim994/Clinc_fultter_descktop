#!/usr/bin/env python3
"""Prepare native integration tests in a DISPOSABLE checkout (no secrets)."""
import argparse
import json
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--disposable-checkout", action="store_true", required=True,
                    help="Acknowledge local pubspec and Android debug configuration changes")
parser.parse_args()

root = Path(__file__).resolve().parent.parent
pubspec = root / "pubspec.yaml"
text = pubspec.read_text(encoding="utf-8")
test_dir = root / "integration_test"
target = test_dir / "native_clinic_qa_test.dart"
if target.exists() or "  integration_test:" in text:
    raise SystemExit("Use a fresh disposable checkout; QA files already exist")
if text.count("dev_dependencies:\n") != 1:
    raise SystemExit("Unexpected dev_dependencies block")

# The official integration_test SDK package is opt-in for this dedicated
# checkout so the regular application lockfile and CI are not changed.
pubspec.write_text(
    text.replace("dev_dependencies:\n",
                 "dev_dependencies:\n  integration_test:\n    sdk: flutter\n", 1),
    encoding="utf-8",
)
test_dir.mkdir(exist_ok=True)
target.write_bytes((root / "tool/native_qa/native_clinic_qa_test.dart.in").read_bytes())

# Never embed the checked-in Firebase project configuration in the QA APK.
# Replace in disposable checkout without reading production configuration.
fake = {
    "project_info": {
        "project_number": "100000000001",
        "project_id": "invalid-clinic-native-qa",
        "storage_bucket": "invalid-clinic-native-qa.invalid",
    },
    "client": [
        {
            "client_info": {
                "mobilesdk_app_id": f"1:100000000001:android:{suffix}",
                "android_client_info": {"package_name": package},
            },
            "api_key": [{"current_key": "synthetic-not-a-real-api-key"}],
        }
        for package, suffix in [
            ("com.dental.clinic", "0000000000000001"),
            ("com.dental.clinic.debug", "0000000000000002"),
        ]
    ],
    "configuration_version": "1",
}
(root / "android/app/google-services.json").write_text(
    json.dumps(fake, indent=2) + "\n", encoding="utf-8"
)
# Firebase library content-provider initialization happens before Dart main.
# Suppress it explicitly in the debug-only test build. Keep INTERNET for the
# local Flutter test VM service; the emulator is otherwise offline.
(root / "android/app/src/debug/AndroidManifest.xml").write_text(
    '''<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:tools="http://schemas.android.com/tools">
    <uses-permission android:name="android.permission.INTERNET"/>
    <application>
        <provider android:name="com.google.firebase.provider.FirebaseInitProvider"
            android:authorities="${applicationId}.firebaseinitprovider"
            tools:node="remove"/>
        <meta-data android:name="firebase_messaging_auto_init_enabled"
            android:value="false" tools:replace="android:value"/>
        <meta-data android:name="firebase_analytics_collection_enabled"
            android:value="false" tools:replace="android:value"/>
    </application>
</manifest>
''',
    encoding="utf-8",
)
print("Synthetic native QA prepared. Run flutter pub get, then device tests.")
