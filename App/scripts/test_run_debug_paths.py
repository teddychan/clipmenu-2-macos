"""Run with python3 scripts/test_run_debug_paths.py from App."""

import subprocess
import unittest
from pathlib import Path


class DebugExportPaths(unittest.TestCase):
    def test_refuses_protected_paths_before_building(self):
        for command in (
            ["bash", "scripts/run-debug.sh", "--build-only", "/tmp/Applications", "180", "2026-12-14T10:56:59+08:00"],
            ["bash", "scripts/run-debug.sh", "--build-only", "/tmp/applications", "180", "2026-12-14T10:56:59+08:00"],
            ["bash", "scripts/run-debug.sh", "--build-only", "/tmp/APPLICATIONS/", "180", "2026-12-14T10:56:59+08:00"],
            ["bash", "scripts/run-debug.sh", "--build-only", "/Applications/clipmenu-export", "180", "2026-12-14T10:56:59+08:00"],
            ["bash", "scripts/run-debug.sh", "--build-only", "/applications/clipmenu-export", "180", "2026-12-14T10:56:59+08:00"],
            ["bash", "scripts/run-debug.sh", "--build-only", "/APPLICATIONS/clipmenu-export", "180", "2026-12-14T10:56:59+08:00"],
            ["bash", "scripts/run-debug.sh", "--build-only", "/System/Volumes/Data/Applications/clipmenu-export", "180", "2026-12-14T10:56:59+08:00"],
            ["bash", "scripts/run-debug.sh", "--build-only", "/tmp/ClipMenu.app/export", "180", "2026-12-14T10:56:59+08:00"],
        ):
            with self.subTest(destination=command[3]):
                result = subprocess.run(
                    command, cwd=Path(__file__).resolve().parents[1],
                    capture_output=True, text=True, timeout=10,
                )
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn("error: refusing output folder", result.stderr)
                self.assertNotIn("Building ClipMenu for export", result.stdout)
                self.assertNotIn("Assembled and signed", result.stdout)


if __name__ == "__main__":
    unittest.main()
