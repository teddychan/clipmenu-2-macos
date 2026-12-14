"""Run with python3 scripts/test_run_debug_paths.py from App."""

import subprocess
import unittest


class DebugExportPaths(unittest.TestCase):
    def assert_refused_before_build(self, result):
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("error: refusing output folder", result.stderr)
        self.assertNotIn("Building ClipMenu for export", result.stdout)
        self.assertNotIn("Assembled and signed", result.stdout)

    # run-debug.sh checks /Applications and its Data volume alias directly.
    # Bots cannot exercise those paths because the guard treats them as possible writes.
    # Keep each command literal so the host can inspect it before execution.
    def test_refuses_trailing_applications(self):
        result = subprocess.run(
            ["bash", "scripts/run-debug.sh", "--build-only",
             "/tmp/Applications", "180", "2026-12-14T10:56:59+08:00"],
            capture_output=True, text=True, timeout=10,
        )
        self.assert_refused_before_build(result)

    def test_refuses_trailing_lowercase(self):
        result = subprocess.run(
            ["bash", "scripts/run-debug.sh", "--build-only",
             "/tmp/applications", "180", "2026-12-14T10:56:59+08:00"],
            capture_output=True, text=True, timeout=10,
        )
        self.assert_refused_before_build(result)

    def test_refuses_trailing_uppercase_with_slash(self):
        result = subprocess.run(
            ["bash", "scripts/run-debug.sh", "--build-only",
             "/tmp/APPLICATIONS/", "180", "2026-12-14T10:56:59+08:00"],
            capture_output=True, text=True, timeout=10,
        )
        self.assert_refused_before_build(result)

    def test_refuses_inside_app_bundle(self):
        result = subprocess.run(
            ["bash", "scripts/run-debug.sh", "--build-only",
             "/tmp/ClipMenu.app/export", "180", "2026-12-14T10:56:59+08:00"],
            capture_output=True, text=True, timeout=10,
        )
        self.assert_refused_before_build(result)


if __name__ == "__main__":
    unittest.main()
