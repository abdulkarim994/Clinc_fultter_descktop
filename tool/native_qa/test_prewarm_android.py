"""Local shell contract: no Flutter, network, real sleep, APK or secrets."""
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("prewarm_android.sh")
RATE = (
    "Could not GET 'https://repo.maven.apache.org/maven2/org/example/test.pom'. "
    "Received status code 429 from server: Too Many Requests"
)


class PrewarmContract(unittest.TestCase):
    def run_case(self, messages, expected_status, expected_sleeps):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp)
            flutter = p / "flutter"
            # Separate lines are each an attempt; status is deliberately
            # non-default to detect swallowed pipeline exit codes.
            flutter.write_text(
                "#!/usr/bin/env python3\n"
                "from pathlib import Path\nimport sys, os, json\n"
                "root=Path(os.environ['RUNNER_TEMP'])\n"
                "assert sys.argv[1:]==['build','apk','--debug','--target-platform=android-x64',"
                "'--target=integration_test/native_clinic_qa_test.dart']\n"
                "count=root/'calls'; i=int(count.read_text()) if count.exists() else 0\n"
                "count.write_text(str(i+1))\n"
                "msg=json.loads((root/'messages').read_text())[i]\n"
                "print(msg)\n"
                "sys.exit(0 if msg=='success' else 17)\n"
            )
            flutter.chmod(0o755)
            sleep = p / "sleep"
            sleep.write_text("#!/bin/sh\nprintf '%s\\n' \"$1\" >> \"$RUNNER_TEMP/sleeps\"\n")
            sleep.chmod(0o755)
            import json
            (p / "messages").write_text(json.dumps(messages))
            env = {**os.environ, "PATH": f"{tmp}:{os.environ['PATH']}", "RUNNER_TEMP": tmp}
            result = subprocess.run(["bash", str(SCRIPT)], env=env, capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, expected_status, result.stdout + result.stderr)
            self.assertEqual((p / "calls").read_text(), str(len(messages)))
            actual = (p / "sleeps").read_text().splitlines() if (p / "sleeps").exists() else []
            self.assertEqual(actual, expected_sleeps)
            self.assertFalse(list(p.glob("clinic-qa-prewarm.*")))

    def test_success(self):
        self.run_case(["success"], 0, [])

    def test_rate_limit_then_success(self):
        self.run_case([RATE, "success"], 0, ["60"])

    def test_bounded_rate_limit(self):
        self.run_case([RATE, RATE, RATE], 17, ["60", "120"])

    def test_retry_then_compilation_failure(self):
        self.run_case([RATE, "Compilation failed"], 17, ["60"])

    def test_non_rate_errors_not_retried(self):
        for msg in ("Compilation failed", RATE.replace("429", "503"),
                    RATE.replace("repo.maven.apache.org", "example.invalid"),
                    RATE + "\nCompilation error", RATE + "\nReceived status code 403 from server"):
            with self.subTest(msg=msg):
                self.run_case([msg], 17, [])


if __name__ == "__main__":
    unittest.main()
