"""Host staging only. Exercise the staged runner inside a guest VM."""

import fcntl
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import unittest
from concurrent.futures import ThreadPoolExecutor


SCRIPTS = Path(__file__).resolve().parent


class GuestPayloadStaging(unittest.TestCase):
    def setUp(self):
        # Serialize suite invocations sharing the same literal fixture paths.
        lock = open(__file__, "rb")
        self.addCleanup(lock.close)
        fcntl.flock(lock, fcntl.LOCK_EX)
        self.root = Path("/private/tmp/clipmenu-guest-test")
        if self.root.exists():
            shutil.rmtree(self.root)
        self.root.mkdir(mode=0o700)
        self.zip = self.root / "ClipMenu 2 Debug.zip"
        self.zip.write_bytes(b"lane A fixture")
        self.env = {"PATH": os.environ["PATH"]}

    def tearDown(self):
        shutil.rmtree(self.root)

    def stage_lane_a(self):
        return subprocess.run(
            ["/bin/bash", "App/scripts/stage-guest-payload.sh",
             "/private/tmp/clipmenu-guest-test/ClipMenu 2 Debug.zip",
             "/private/tmp/clipmenu-guest-test/laneA"],
            cwd=SCRIPTS.parent.parent, env=self.env, capture_output=True, text=True, timeout=15,
        )

    def stage_lane_b(self):
        return subprocess.run(
            ["/bin/bash", "App/scripts/stage-guest-payload.sh",
             "/private/tmp/clipmenu-guest-test/second.zip",
             "/private/tmp/clipmenu-guest-test/laneB"],
            cwd=SCRIPTS.parent.parent, env=self.env, capture_output=True, text=True, timeout=15,
        )

    def assert_staged(self, proc, folder, archive):
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(folder.stat().st_mode & 0o777, 0o700)
        self.assertEqual({p.name for p in folder.iterdir()}, {"payload.zip", "run.sh", "SHA256SUMS"})
        expected = ""
        for name, source in [("payload.zip", archive), ("run.sh", SCRIPTS / "guest-run.sh")]:
            contents = source.read_bytes()
            self.assertEqual((folder / name).read_bytes(), contents)
            expected += f"{hashlib.sha256(contents).hexdigest()}  {name}\n"
        self.assertEqual((folder / "SHA256SUMS").read_text(), expected)
        self.assertEqual(proc.stdout, f"{folder}\n{expected}")

    def test_staging(self):
        self.assert_staged(self.stage_lane_a(), self.root / "laneA", self.zip)

    def test_parallel_staging(self):
        second = self.root / "second.zip"
        second.write_bytes(b"lane B fixture")
        with ThreadPoolExecutor(max_workers=2) as pool:
            a = pool.submit(self.stage_lane_a)
            b = pool.submit(self.stage_lane_b)
            self.assert_staged(a.result(), self.root / "laneA", self.zip)
            self.assert_staged(b.result(), self.root / "laneB", second)

    def test_relative_destination(self):
        proc = subprocess.run(
            ["/bin/bash", "App/scripts/stage-guest-payload.sh",
             "/private/tmp/clipmenu-guest-test/ClipMenu 2 Debug.zip", "relative"],
            cwd=SCRIPTS.parent.parent, env=self.env, capture_output=True, text=True, timeout=15,
        )
        self.assertEqual(proc.returncode, 2, proc.stderr)
        self.assertIn("NEW_ABSOLUTE_FOLDER", proc.stderr)

    def test_existing_destination(self):
        folder = self.root / "laneA"
        folder.mkdir()
        proc = self.stage_lane_a()
        self.assertEqual(proc.returncode, 2, proc.stderr)
        self.assertEqual(list(folder.iterdir()), [])

    def test_applications_destination(self):
        proc = subprocess.run(
            ["/bin/bash", "App/scripts/stage-guest-payload.sh",
             "/private/tmp/clipmenu-guest-test/ClipMenu 2 Debug.zip",
             "/private/tmp/clipmenu-guest-test/ApPliCations"],
            cwd=SCRIPTS.parent.parent, env=self.env, capture_output=True, text=True, timeout=15,
        )
        self.assertEqual(proc.returncode, 2, proc.stderr)
        self.assertFalse((self.root / "ApPliCations").exists())

    def test_trailing_slashes(self):
        proc = subprocess.run(
            ["/bin/bash", "App/scripts/stage-guest-payload.sh",
             "/private/tmp/clipmenu-guest-test/ClipMenu 2 Debug.zip",
             "/private/tmp/clipmenu-guest-test/laneA///"],
            cwd=SCRIPTS.parent.parent, env=self.env, capture_output=True, text=True, timeout=15,
        )
        self.assert_staged(proc, self.root / "laneA", self.zip)
        existing = subprocess.run(
            ["/bin/bash", "App/scripts/stage-guest-payload.sh",
             "/private/tmp/clipmenu-guest-test/ClipMenu 2 Debug.zip",
             "/private/tmp/clipmenu-guest-test/laneA///"],
            cwd=SCRIPTS.parent.parent, env=self.env, capture_output=True, text=True, timeout=15,
        )
        self.assertEqual(existing.returncode, 2, existing.stderr)

    def test_symlinked_input(self):
        (self.root / "link").symlink_to(self.zip)
        proc = subprocess.run(
            ["/bin/bash", "App/scripts/stage-guest-payload.sh",
             "/private/tmp/clipmenu-guest-test/link", "/private/tmp/clipmenu-guest-test/laneA"],
            cwd=SCRIPTS.parent.parent, env=self.env, capture_output=True, text=True, timeout=15,
        )
        self.assertEqual(proc.returncode, 2, proc.stderr)
        self.assertFalse((self.root / "laneA").exists())

    def test_oversized_zip(self):
        with self.zip.open("wb") as f:
            f.truncate(2147483649)
        proc = self.stage_lane_a()
        self.assertEqual(proc.returncode, 2, proc.stderr)
        self.assertIn("exceeds 2 GiB", proc.stderr)
        self.assertFalse((self.root / "laneA").exists())


class GuestSignerMatchesDebugSigner(unittest.TestCase):
    """Reads both scripts as text; never runs them."""

    def assignment(self, name, pattern):
        matches = re.findall(pattern, (SCRIPTS / name).read_text(), re.MULTILINE)
        self.assertEqual(len(matches), 1, name)
        self.assertRegex(matches[0], r"\A[0-9A-F]{40}\Z")
        return matches[0]

    def test_signer_sha1_matches(self):
        guest = self.assignment("guest-run.sh", r'^SIGNER_SHA1="?([^"\s]*)"?\s*$')
        debug = self.assignment("run-debug.sh", r'^\s*SIGN_IDENTITY_SHA1="?([^"\s]*)"?\s*$')
        self.assertEqual(guest, debug)


if __name__ == "__main__":
    unittest.main()
