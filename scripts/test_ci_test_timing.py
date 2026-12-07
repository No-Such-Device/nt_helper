"""Exercise timing capture and the budget run independently of the Flutter SDK."""
import io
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

    def test_budget_survives_a_stream_over_the_capture_cap(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            (root / "test").mkdir()
            (root / "test/time_budget.json").write_text('{"default_seconds": 10, "files": {}}')
            path = str(root / "test/a_test.dart")
            rows = [
                {"type": "suite", "time": 0, "suite": {"id": 0, "path": path}},
                {"type": "testStart", "time": 0, "test": {"id": 1, "suiteID": 0, "name": "case"}},
                {"type": "print", "time": 1, "testID": 1, "message": "noise " * 50_000},
                {"type": "testDone", "time": 12_000, "testID": 1, "result": "success",
                 "hidden": False, "skipped": False},
            ]

            def flutter(command):
                fifo = Path(command[-1].removeprefix("json:"))
                fifo.write_bytes(b"\n".join(json.dumps(row).encode() for row in rows))
                return 0

            durations = timing.time_budget.Durations([root])
            with patch.object(timing.subprocess, "call", side_effect=flutter):
                with patch.object(timing, "MAX_RAW", 1024):
                    self.assertEqual(timing.run_suite(root, (), durations), (0, None))
            self.assertEqual((durations.totals, durations.timed, durations.error), ({"test/a_test.dart": 12_000}, 1, None))
            with patch("sys.stdout", new_callable=io.StringIO) as output:
                self.assertEqual(timing.check_budget(durations, root), 1)
            self.assertIn("test/a_test.dart spent 12.0 s", output.getvalue())

    def test_missing_fifo_support_runs_plain_suite_once(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.object(timing.os, "mkfifo", side_effect=AttributeError):
                with patch.object(timing.subprocess, "call", return_value=0) as run:
                    self.assertEqual(timing.run_suite(Path(directory)), (0, None))
                    run.assert_called_once_with(["flutter", "test", "--no-pub"])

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

    def test_manifest_identifies_its_shard(self):
        def output(command, **_):
            return '{"frameworkVersion":"3","dartSdkVersion":"3"}' if command[0] == "flutter" else "abc\n"

        root = Path(__file__).resolve().parent.parent
        with patch.object(timing.subprocess, "check_output", side_effect=output):
            with patch.dict(timing.os.environ, {"GITHUB_RUN_ID": "7", "GITHUB_RUN_ATTEMPT": "1"}):
                first = timing.manifest(root, False, 0, (0, 4))
                second = timing.manifest(root, False, 1, (1, 4))
                local = timing.manifest(root, True, 0)
        self.assertEqual((first["shard"], first["job"], first["jobStatus"]), ("0/4", "Test shard 0 of 4", "success"))
        self.assertEqual((second["shard"], second["jobStatus"]), ("1/4", "failure"))
        self.assertEqual((local["shard"], local["job"]), ("all", "local"))
        self.assertNotEqual(first["config"], second["config"])

    def test_repository_shards_cover_every_test_file_once(self):
        root = Path(__file__).resolve().parent.parent
        files = timing.test_files([], root)
        shards = [timing.shard_files(files, (index, 4)) for index in range(4)]
        self.assertEqual(sorted(path for shard in shards for path in shard), files)
        self.assertEqual(files, sorted(path.relative_to(root).as_posix() for path in (root / "test").rglob("*_test.dart")))
        self.assertLessEqual(max(map(len, shards)) - min(map(len, shards)), 1)

    def test_workflow_job_name_matches_the_manifest(self):
        workflow = (Path(__file__).resolve().parent.parent / ".github/workflows/ci.yml").read_text()
        expected = timing.JOB_NAME.format(index="${{ matrix.shard }}", total="${{ strategy.job-total }}")
        self.assertIn(f"    name: {expected}\n", workflow)


class TestCiBudgetRun(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        (self.root / "test").mkdir()
        (self.root / "test/time_budget.json").write_text('{"default_seconds": 10, "files": {}}')
        previous = Path.cwd()
        timing.os.chdir(self.root)
        self.addCleanup(timing.os.chdir, previous)
        environment = patch.dict(timing.os.environ, {
            "GITHUB_ACTIONS": "true", "GITHUB_EVENT_NAME": "pull_request",
            "GITHUB_REF": "refs/pull/1/merge", "RUNNER_TEMP": str(self.root),
        })
        environment.start()
        self.addCleanup(environment.stop)

    def stream(self, milliseconds):
        path = str(self.root / "test/a_test.dart")
        return bytearray(b"\n".join(json.dumps(row).encode() for row in [
            {"type": "suite", "time": 0, "suite": {"id": 0, "path": path}},
            {"type": "testStart", "time": 0, "test": {"id": 1, "suiteID": 0, "name": f"loading {path}"}},
            {"type": "testDone", "time": 50_000, "testID": 1, "result": "success", "hidden": True, "skipped": False},
            {"type": "testStart", "time": 50_000, "test": {"id": 2, "suiteID": 0, "name": "case"}},
            {"type": "testDone", "time": 50_000 + milliseconds, "testID": 2, "result": "success",
             "hidden": False, "skipped": False},
        ]))

    def run_main(self, argv, status, raw):
        calls = []

        def suite(directory, arguments, durations):
            calls.append(arguments)
            if raw is not None:
                durations.feed(bytes(raw))
                durations.finish()
            return status, raw

        with patch.object(timing, "run_suite", side_effect=suite), patch.object(timing, "pack") as pack:
            with patch("sys.stdout", new_callable=io.StringIO) as output:
                result = timing.main(argv)
        return result, calls, pack, output.getvalue()

    def test_shards_whole_files_and_passes_paths_through(self):
        for name in ("ui/a_test.dart", "ui/b_test.dart", "ui/deep/c_test.dart", "ui/helper.dart", "x_test.dart"):
            (self.root / "test" / name).parent.mkdir(parents=True, exist_ok=True)
            (self.root / "test" / name).write_text("")
        _, calls, _, _ = self.run_main(["--total-shards", "2", "--shard-index", "1", "test/ui"], 0, self.stream(1))
        self.assertEqual(calls, [["test/ui/b_test.dart"]])
        _, calls, _, _ = self.run_main(["--total-shards", "2", "--shard-index", "0"], 0, self.stream(1))
        self.assertEqual(calls, [["test/ui/a_test.dart", "test/ui/deep/c_test.dart"]])
        _, calls, _, _ = self.run_main(["test/ui"], 0, self.stream(1))
        self.assertEqual(calls, [["test/ui"]])
        result, calls, _, _ = self.run_main(["--total-shards", "4", "--shard-index", "3", "test/ui"], 0, None)
        self.assertEqual((result, calls), (0, []))
        with patch("sys.stderr", new_callable=io.StringIO), self.assertRaises(SystemExit):
            timing.parse_arguments(["--shard-index", "0"])
        with patch("sys.stderr", new_callable=io.StringIO), self.assertRaises(SystemExit):
            timing.parse_arguments(["--total-shards", "4", "--shard-index", "4"])

    def test_within_budget_passes_without_exporting_off_main(self):
        result, _, pack, output = self.run_main([], 0, self.stream(9_000))
        self.assertEqual(result, 0)
        self.assertIn("1 files checked, 0 over budget", output)
        pack.assert_not_called()

    def test_over_budget_fails_a_passing_suite_with_annotation(self):
        result, _, _, output = self.run_main([], 0, self.stream(12_000))
        self.assertEqual(result, 1)
        self.assertIn("test/a_test.dart spent 12.0 s", output)
        self.assertIn("::error file=test/a_test.dart,title=Test time budget::", output)

    def test_no_test_files_at_all_fails_a_sharded_run(self):
        result, calls, _, output = self.run_main(["--total-shards", "4", "--shard-index", "0"], 0, None)
        self.assertEqual((result, calls), (1, []))
        self.assertIn("::error::No test files found under test", output)

    def test_test_failure_status_wins(self):
        self.assertEqual(self.run_main([], 3, self.stream(12_000))[0], 3)
        self.assertEqual(self.run_main([], -9, None)[0], 137)

    def test_missing_or_unreadable_stream_warns_without_failing(self):
        suites_only = json.dumps({"type": "suite", "time": 0, "suite": {"id": 0, "path": "test/a_test.dart"}})
        for raw in (None, bytearray(), bytearray(b"{truncated"), bytearray(b'{"type":"testStart"'),
                    bytearray(b'{"type":"suite","time":0,"suite":{"id":0,"path":null}}\n'
                              b'{"type":"testStart","time":0,"test":{"id":1,"suiteID":0,"name":"case"}}'),
                    bytearray(suites_only.encode())):
            with self.subTest(raw=raw):
                result, _, _, output = self.run_main([], 0, raw)
                self.assertEqual(result, 0)
                self.assertIn("::warning::Test time budget not checked", output)
        self.assertIn("contained no test timings", self.run_main([], 0, bytearray(suites_only.encode()))[3])

    def test_main_push_exports_shard_report_with_final_status(self):
        for name in ("a_test.dart", "b_test.dart"):
            (self.root / "test" / name).write_text("")
        with patch.dict(timing.os.environ, {"GITHUB_EVENT_NAME": "push", "GITHUB_REF": "refs/heads/main"}):
            result, calls, pack, _ = self.run_main(["--total-shards", "2", "--shard-index", "0"], 0, self.stream(12_000))
        self.assertEqual((result, calls), (1, [["test/a_test.dart"]]))
        pack.assert_called_once()
        self.assertEqual(pack.call_args.args[2:], (self.root / "nt-helper-ci-timing", False, 1, (0, 2)))


if __name__ == "__main__":
    unittest.main()
