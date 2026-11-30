"""Exercise the optional timing capture independently of the Flutter SDK."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import ci_test_timing as timing


class TestCiTiming(unittest.TestCase):
    def test_drains_oversize_capture_and_keeps_suite_status(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)

            def flutter(command):
                self.assertEqual(command[:3], ["flutter", "test", "--no-pub"])
                fifo = Path(command[-1].removeprefix("json:"))
                fifo.write_bytes(b"x" * (256 * 1024))
                return 1

            with patch.object(timing.subprocess, "call", side_effect=flutter) as run:
                with patch.object(timing, "MAX_RAW", 10):
                    self.assertEqual(timing.run_suite(root), (1, None))
                run.assert_called_once()

    def test_capture_setup_failure_runs_plain_suite_once(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.object(timing.os, "mkfifo", side_effect=OSError):
                with patch.object(timing.subprocess, "call", return_value=0) as run:
                    self.assertEqual(timing.run_suite(Path(directory)), (0, None))
                    run.assert_called_once_with(["flutter", "test", "--no-pub"])

    def test_projects_only_timing_fields(self):
        root = Path("/private/work")
        path = str(root / "test/a_test.dart")
        raw = [
            {"type": "suite", "time": 0, "suite": {"id": 0, "path": path, "other": "secret"}},
            {"type": "testStart", "time": 1, "test": {"id": 1, "suiteID": 0, "name": f"loading {path}"}},
            {"type": "testStart", "time": 2,
             "test": {"id": 2, "suiteID": 0, "name": "case at /home/runner/x\nwith loader"}},
            {"type": "print", "time": 3, "message": "raw stdout"},
            {"type": "error", "time": 4, "testID": 2, "error": "raw error", "stackTrace": path},
            {"type": "testDone", "time": 5, "testID": 2, "result": "error", "hidden": False, "skipped": False},
        ]
        rows = list(timing.project_events(b"\n".join(json.dumps(row).encode() for row in raw), root))
        self.assertEqual(rows[0]["suite"], {"id": 0, "path": "test/a_test.dart"})
        self.assertEqual(rows[1]["test"]["name"], "loading test/a_test.dart")
        self.assertEqual(rows[2]["test"]["name"], "case at [path withheld] with loader")
        self.assertEqual(rows[3], {"type": "error", "time": 4, "testID": 2})
        self.assertEqual(rows[4]["result"], "error")

    def test_rejects_malformed_timing_or_unapproved_paths(self):
        with self.assertRaises(ValueError):
            list(timing.project_events(b'{"type":"done","time":-1,"success":true}', Path("/workspace")))
        with self.assertRaises(ValueError):
            timing.suite_path("/outside/test/a_test.dart", Path("/workspace"))
        with self.assertRaises(ValueError):
            timing.case_name({})

    def test_names_keep_control_characters_out_of_the_export(self):
        self.assertEqual(timing.case_name("case\x00message"), r"case\x00message")
        long_name = "case " + "long " * 200
        self.assertEqual(len(timing.case_name(long_name)), 600)
        self.assertNotEqual(timing.case_name(long_name), timing.case_name(long_name + "different"))


if __name__ == "__main__":
    unittest.main()
