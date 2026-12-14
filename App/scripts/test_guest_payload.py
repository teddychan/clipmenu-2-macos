"""Display-free macOS tests for the guest disks."""

import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import unittest
from concurrent.futures import ThreadPoolExecutor
from zipfile import ZipFile, ZipInfo


SCRIPTS = Path(__file__).resolve().parent
DEBUG_ID = "com.dragonapp.clipmenu-2.debug"


class GuestPayload(unittest.TestCase):
    def setUp(self):
        # Serialize independent suite invocations sharing the literal fixture paths.
        lock = open(__file__, "rb")
        self.addCleanup(lock.close)
        fcntl.flock(lock, fcntl.LOCK_EX)
        self.root = Path("/private/tmp/clipmenu-guest-test")
        if self.root.exists():
            shutil.rmtree(self.root)
        self.root.mkdir(mode=0o700)
        self.home = self.root / "home"
        self.home.mkdir()
        self.input = self.root / "Volumes/QAINPUT"
        self.output = self.root / "Volumes/QAOUTPUT"
        self.output.mkdir(parents=True)
        self.zip = self.root / "ClipMenu 2 Debug.zip"
        self.zip.write_bytes(b"fixture")
        self.env = {
            "PATH": os.environ["PATH"],
            "HOME": os.environ["HOME"],
            "CLIPMENU_TEST_ROOT": str(self.root),
            "CLIPMENU_DRY_RUN": "1",
        }

    def tearDown(self):
        shutil.rmtree(self.root)

    def host(self):
        return subprocess.run(
            ["/bin/bash", "App/scripts/stage-guest-payload.sh",
             "/private/tmp/clipmenu-guest-test/ClipMenu 2 Debug.zip", "/private/tmp/clipmenu-guest-test/Volumes/QAINPUT"],
            cwd=SCRIPTS.parent.parent, capture_output=True, text=True, timeout=15,
        )

    def prepare(self, identifier=DEBUG_ID, corrupt=False):
        app = self.root / "ClipMenu 2 Debug.app"
        exe = app / "Contents/MacOS/ClipMenu"
        exe.parent.mkdir(parents=True)
        shutil.copy("/usr/bin/true", exe)
        info = dict(CFBundleIdentifier=identifier, CFBundleExecutable="ClipMenu",
                    CFBundlePackageType="APPL", CFBundleVersion="123",
                    CFBundleShortVersionString="1.2.3")
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-",
                        "/private/tmp/clipmenu-guest-test/ClipMenu 2 Debug.app"], check=True)
        if corrupt:
            exe.write_bytes(b"broken")
        self.zip.unlink()
        subprocess.run(["/usr/bin/ditto", "-c", "-k", "--keepParent",
                        "/private/tmp/clipmenu-guest-test/ClipMenu 2 Debug.app",
                        "/private/tmp/clipmenu-guest-test/ClipMenu 2 Debug.zip"], check=True)
        host = self.host()
        self.assertEqual(host.returncode, 0, host.stderr)

    def stage(self, status="staged"):
        proc = subprocess.run(
            ["/bin/bash", "/private/tmp/clipmenu-guest-test/Volumes/QAINPUT/run.sh",
             "/private/tmp/clipmenu-guest-test/Volumes/QAOUTPUT/result", "laneA"],
            env=self.env, capture_output=True, text=True, timeout=20,
        )
        return self.check_report(proc, "laneA", "stage", status)

    def launch(self, status):
        proc = subprocess.run(
            ["/bin/bash", "/private/tmp/clipmenu-guest-test/home/QA/laneA/run.sh",
             "/private/tmp/clipmenu-guest-test/Volumes/QAOUTPUT/result", "laneA", "run"],
            env=self.env, capture_output=True, text=True, timeout=20,
        )
        return self.check_report(proc, "laneA", "run", status)

    def check_report(self, proc, label, mode, status, folder="result"):
        report = self.output / folder / "result.json"
        self.assertTrue(report.exists(), proc.stderr)
        data = json.loads(report.read_text())
        self.assertEqual(data["status"], status, (data, proc.stderr))
        self.assertEqual(data["label"], label)
        self.assertEqual(data["mode"], mode)
        self.assertEqual(data["exit_code"], proc.returncode)
        self.assertGreaterEqual(data["elapsed_ms"], 0)
        if status == "failed":
            self.assertNotEqual(proc.returncode, 0)
            self.assertTrue(data["reason"])
        else:
            self.assertEqual(proc.returncode, 0)
            self.assertEqual(data["bundle_id"], DEBUG_ID)
            self.assertEqual(data["version"], "1.2.3")
            self.assertEqual(data["build"], "123")
        return data

    def test_host(self):
        host = self.host()
        self.assertEqual(host.returncode, 0, host.stderr)
        self.assertEqual(self.input.stat().st_mode & 0o777, 0o700)
        expected = ""
        for name, source in [("payload.zip", self.zip), ("run.sh", SCRIPTS / "guest-run.sh")]:
            self.assertEqual((self.input / name).read_bytes(), source.read_bytes())
            expected += f"{hashlib.sha256(source.read_bytes()).hexdigest()}  {name}\n"
        self.assertEqual((self.input / "SHA256SUMS").read_text(), expected)
        self.assertEqual(host.stdout, f"{self.input}\n{expected}")

    def test_host_refusals(self):
        relative = subprocess.run(
            ["/bin/bash", "App/scripts/stage-guest-payload.sh",
             "/private/tmp/clipmenu-guest-test/ClipMenu 2 Debug.zip", "relative"],
            cwd=SCRIPTS.parent.parent, capture_output=True, text=True, timeout=15,
        )
        self.assertNotEqual(relative.returncode, 0)
        existing = subprocess.run(
            ["/bin/bash", "App/scripts/stage-guest-payload.sh",
             "/private/tmp/clipmenu-guest-test/ClipMenu 2 Debug.zip", "/private/tmp/clipmenu-guest-test/home"],
            cwd=SCRIPTS.parent.parent, capture_output=True, text=True, timeout=15,
        )
        self.assertNotEqual(existing.returncode, 0)
        applications = subprocess.run(
            ["/bin/bash", "App/scripts/stage-guest-payload.sh",
             "/private/tmp/clipmenu-guest-test/ClipMenu 2 Debug.zip", "/private/tmp/clipmenu-guest-test/ApPliCations"],
            cwd=SCRIPTS.parent.parent, capture_output=True, text=True, timeout=15,
        )
        self.assertNotEqual(applications.returncode, 0)
        (self.root / "link").symlink_to(self.zip)
        linked = subprocess.run(
            ["/bin/bash", "App/scripts/stage-guest-payload.sh",
             "/private/tmp/clipmenu-guest-test/link", "/private/tmp/clipmenu-guest-test/Volumes/QAINPUT"],
            cwd=SCRIPTS.parent.parent, capture_output=True, text=True, timeout=15,
        )
        self.assertNotEqual(linked.returncode, 0)
        with self.zip.open("wb") as f:
            f.truncate(2147483649)
        self.assertNotEqual(self.host().returncode, 0)
        self.assertFalse(self.input.exists())

    def test_stage_then_detach_and_run(self):
        self.prepare()
        self.stage()
        self.stage(status="failed")
        self.launch("failed")
        self.input.rename(self.root / "detached")
        self.launch("dry_run")
        self.assertFalse((self.output / "result/main.png").exists())

    def test_labels_and_hashes(self):
        self.prepare()
        bad = subprocess.run(
            ["/bin/bash", "/private/tmp/clipmenu-guest-test/Volumes/QAINPUT/run.sh",
             "/private/tmp/clipmenu-guest-test/Volumes/QAOUTPUT/result", "A-B"],
            env=self.env, capture_output=True, text=True, timeout=20,
        )
        self.check_report(bad, "A-B", "stage", "failed")
        escape = subprocess.run(
            ["/bin/bash", "/private/tmp/clipmenu-guest-test/Volumes/QAINPUT/run.sh",
             "/private/tmp/clipmenu-guest-test/Volumes/QAOUTPUT/result", "../B"],
            env=self.env, capture_output=True, text=True, timeout=20,
        )
        self.check_report(escape, "../B", "stage", "failed")
        (self.input / "payload.zip").write_bytes(b"changed")
        self.stage(status="failed")
        self.assertFalse((self.home / "QA").exists())

    def test_links(self):
        self.prepare()
        (self.home / "QA").symlink_to(self.root)
        self.stage(status="failed")
        (self.home / "QA").unlink()
        (self.input / "payload.zip").unlink()
        (self.input / "payload.zip").symlink_to(self.zip)
        self.stage(status="failed")
        self.assertFalse((self.home / "QA").exists())

    def test_archive_escape(self):
        with ZipFile(self.zip, "w") as archive:
            archive.writestr("ClipMenu 2 Debug.app/../../escape", "bad")
        self.assertEqual(self.host().returncode, 0)
        self.assertIn("archive", self.stage(status="failed")["reason"])
        self.assertFalse((self.home / "QA/escape").exists())

    def test_archive_link(self):
        link = ZipInfo("ClipMenu 2 Debug.app/Contents/Frameworks/Sparkle.framework/Versions/Current")
        link.external_attr = 0o120777 << 16
        with ZipFile(self.zip, "w") as archive:
            archive.writestr(link, "../../escape")
        self.assertEqual(self.host().returncode, 0)
        self.assertIn("archive", self.stage(status="failed")["reason"])

    def test_embedded_arrow_cannot_move_link_into_sparkle(self):
        link = ZipInfo("ClipMenu 2 Debug.app/Contents/Resources/other")
        link.external_attr = 0o120777 << 16
        with ZipFile(self.zip, "w") as archive:
            archive.writestr(link, "fake ClipMenu 2 Debug.app/Contents/Frameworks/Sparkle.framework/Versions/Current -> B")
        self.assertEqual(self.host().returncode, 0)
        self.assertEqual(self.stage(status="failed")["reason"], "unsafe archive entry")
        self.assertFalse((self.home / "QA/laneA/ClipMenu 2 Debug.app").exists())

    def test_sparkle_relative_link_extracts(self):
        versions = "ClipMenu 2 Debug.app/Contents/Frameworks/Sparkle.framework/Versions"
        link = ZipInfo(f"{versions}/Current")
        link.external_attr = 0o120777 << 16
        with ZipFile(self.zip, "w") as archive:
            archive.writestr(f"{versions}/B/resource", "fixture")
            archive.writestr(link, "B")
        self.assertEqual(self.host().returncode, 0)
        # This framework-only archive should reach the subsequent bundle check.
        self.assertEqual(self.stage(status="failed")["reason"], "invalid Debug bundle")
        current = self.home / "QA/laneA" / versions / "Current"
        self.assertEqual(os.readlink(current), "B")
        self.assertEqual((current / "resource").read_text(), "fixture")

    def test_unset_home_reports_failure(self):
        self.assertEqual(self.host().returncode, 0)
        del self.env["HOME"]
        self.assertIn("HOME", self.stage(status="failed")["reason"])

    def test_local_recheck(self):
        self.prepare()
        self.stage()
        self.input.rename(self.root / "detached")
        (self.home / "QA/laneA/payload.zip").write_bytes(b"changed")
        self.assertIn("checksum", self.launch("failed")["reason"])

    def test_wrong_id(self):
        self.prepare(identifier="example.invalid")
        self.assertIn("bundle", self.stage(status="failed")["reason"])

    def test_bad_signature(self):
        self.prepare(corrupt=True)
        self.assertIn("signature", self.stage(status="failed")["reason"])

    def stage_lane_a(self):
        proc = subprocess.run(
            ["/bin/bash", "/private/tmp/clipmenu-guest-test/Volumes/QAINPUT/run.sh",
             "/private/tmp/clipmenu-guest-test/Volumes/QAOUTPUT/laneA", "laneA"],
            env=self.env, capture_output=True, text=True, timeout=20,
        )
        self.check_report(proc, "laneA", "stage", "staged", "laneA")

    def stage_lane_b(self):
        proc = subprocess.run(
            ["/bin/bash", "/private/tmp/clipmenu-guest-test/Volumes/QAINPUT/run.sh",
             "/private/tmp/clipmenu-guest-test/Volumes/QAOUTPUT/laneB", "laneB"],
            env=self.env, capture_output=True, text=True, timeout=20,
        )
        self.check_report(proc, "laneB", "stage", "staged", "laneB")

    def test_parallel_labels(self):
        self.prepare()
        with ThreadPoolExecutor(max_workers=2) as pool:
            first = pool.submit(self.stage_lane_a)
            second = pool.submit(self.stage_lane_b)
            first.result()
            second.result()
        for label in ["laneA", "laneB"]:
            self.assertTrue((self.home / "QA" / label / "ClipMenu 2 Debug.app").is_dir())


if __name__ == "__main__":
    unittest.main()
