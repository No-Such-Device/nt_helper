"""Exercise the per-file test time budget and keep its baseline tidy."""
import json
import os
from pathlib import Path
import tempfile
import unittest

import time_budget

REPO = Path(__file__).resolve().parent.parent


def stream(*events):
    return b"\n".join(json.dumps(event).encode() for event in events)


def suite(identifier, path):
    return {"type": "suite", "time": 0, "suite": {"id": identifier, "path": path}}


def start(identifier, suite_id, name, time):
    return {"type": "testStart", "time": time, "test": {"id": identifier, "suiteID": suite_id, "name": name}}


def done(identifier, time, hidden=False):
    return {"type": "testDone", "time": time, "testID": identifier, "result": "success",
            "hidden": hidden, "skipped": False}


class TestFileDurations(unittest.TestCase):
    def test_sums_tests_and_set_up_all_but_not_loading(self):
        root = Path("/work/nt_helper")
        a = "/work/nt_helper/test/a_test.dart"
        events = time_budget.parse_events(stream(
            {"type": "start", "time": 0, "protocolVersion": "0.1.1"},
            suite(0, a),
            suite(1, "test/b_test.dart"),
            start(1, 0, f"loading {a}", 0),
            start(2, 1, "loading test/b_test.dart", 0),
            done(1, 9000, hidden=True),
            done(2, 8000, hidden=True),
            start(3, 0, "(setUpAll)", 9000),
            done(3, 9500, hidden=True),
            start(4, 0, "group case", 9500),
            {"type": "print", "time": 9600, "testID": 4, "message": "{not json}"},
            done(4, 11000),
            start(5, 1, "case", 8000),
            done(5, 8250),
            start(6, 0, "(tearDownAll)", 11000),
            done(6, 11100, hidden=True),
            {"type": "done", "time": 11200, "success": True},
        ))
        self.assertEqual(time_budget.file_durations(events, root),
                         {"test/a_test.dart": 2100, "test/b_test.dart": 250})

    def test_unfinished_tests_and_loading_only_files_count_as_zero(self):
        events = [suite(0, "test/a_test.dart"), start(1, 0, "loading test/a_test.dart", 0),
                  done(1, 5000), start(2, 0, "never finishes", 5000)]
        self.assertEqual(time_budget.file_durations(events, Path("/work")), {"test/a_test.dart": 0})

    def test_stream_split_anywhere_with_unterminated_final_line(self):
        raw = stream(suite(0, "/work/test/a_test.dart"), start(1, 0, "loading /work/test/a_test.dart", 0),
                     done(1, 900), {"type": "print", "time": 1, "message": "x\ny"},
                     start(2, 0, "case", 900), done(2, 1400))
        for size in (1, 7, len(raw)):
            with self.subTest(size=size):
                durations = time_budget.Durations(Path("/work"))
                for offset in range(0, len(raw), size):
                    durations.feed(raw[offset:offset + size])
                durations.finish()
                self.assertEqual((durations.totals, durations.timed, durations.error),
                                 ({"test/a_test.dart": 500}, 1, None))

    def test_suites_without_a_usable_path_are_skipped(self):
        durations = time_budget.Durations("/work")
        durations.feed(stream(
            {"type": "suite", "time": 0, "suite": {"id": 0, "path": None}},
            {"type": "suite", "time": 0, "suite": {"id": 1, "path": 7}},
            {"type": "suite", "time": 0, "suite": {"id": 2}},
            suite(3, "test/b_test.dart"),
            start(1, 0, "case", 0), done(1, 50_000),
            start(2, 1, "case", 0), done(2, 50_000),
            start(3, 2, "case", 0), done(3, 50_000),
            start(4, 3, "case", 0), done(4, 100),
        ))
        durations.finish()
        self.assertEqual((durations.totals, durations.error), ({"test/b_test.dart": 100}, None))

    def test_unexpected_stream_problems_are_recorded_not_raised(self):
        for raw in (b'{"type":"testStart"\n', b'["testDone"]\n', b'{"type":"testStart","test":{"suiteID":9}}\n',
                    b'{"type":"suite","suite":"x"}\n', b'{"type":"testDone","testID":[1]}\n', b"\xff\"suite\"\n"):
            with self.subTest(raw=raw):
                durations = time_budget.Durations("/work")
                durations.feed(raw)
                durations.finish()
                self.assertIsNotNone(durations.error)

    def test_suite_paths_match_through_a_symlinked_checkout(self):
        with tempfile.TemporaryDirectory() as directory:
            real = Path(directory).resolve() / "real"
            real.mkdir()
            link = Path(directory) / "link"
            os.symlink(real, link)
            self.assertEqual(time_budget.relative_path(str(link / "test/a_test.dart"), [real]), "test/a_test.dart")
            self.assertEqual(time_budget.relative_path(str(real / "test/a_test.dart"), [link]), "test/a_test.dart")
        self.assertEqual(time_budget.relative_path("./test/a_test.dart", ["/work"]), "test/a_test.dart")
        self.assertIsNone(time_budget.relative_path(None, ["/work"]))

    def test_unreadable_streams_raise(self):
        with self.assertRaises(ValueError):
            time_budget.parse_events(b"not json")
        with self.assertRaises(ValueError):
            time_budget.parse_events(b"[1]")
        with self.assertRaises(KeyError):
            time_budget.file_durations([start(1, 7, "case", 0)], Path("/work"))


class TestViolations(unittest.TestCase):
    budget = time_budget.Budget(10, {"test/slow_test.dart": 30})

    def test_applies_default_and_explicit_ceilings(self):
        durations = {"test/fast_test.dart": 10_000, "test/over_test.dart": 10_001,
                     "test/slow_test.dart": 29_000, "test/z_test.dart": 45_000}
        self.assertEqual(time_budget.violations(durations, self.budget), [
            time_budget.Violation("test/over_test.dart", 10.001, 10, False),
            time_budget.Violation("test/z_test.dart", 45.0, 10, False),
        ])
        self.assertEqual(time_budget.violations({"test/slow_test.dart": 31_000}, self.budget),
                         [time_budget.Violation("test/slow_test.dart", 31.0, 30, True)])

    def test_report_names_file_time_ceiling_and_remedy(self):
        violation = time_budget.Violation("test/slow_test.dart", 31.04, 30, True)
        message = time_budget.report(violation)
        for text in ("test/slow_test.dart", "31.0 s", "30 s ceiling", "fakeAsync", "pumpAndSettle",
                     "split", "test/time_budget.json"):
            self.assertIn(text, message)
        self.assertIn("(the default)", time_budget.report(time_budget.Violation("test/a_test.dart", 12, 10, False)))

    def test_report_escapes_control_characters_in_paths(self):
        violation = time_budget.Violation("test/a\n::error::b\r_test.dart", 12, 10, False)
        lines = time_budget.report(violation).split("\n")
        self.assertEqual(len(lines), 2)
        self.assertIn("test/a\\n::error::b\\r_test.dart spent", lines[0])
        self.assertFalse(any(line.lstrip().startswith("::") for line in lines))
        self.assertNotIn("\n", time_budget.annotation(violation))

    def test_annotation_is_one_escaped_workflow_command(self):
        line = time_budget.annotation(time_budget.Violation("test/a,b_test.dart", 12, 10, False))
        self.assertTrue(line.startswith("::error file=test/a%2Cb_test.dart,title=Test time budget::"))
        self.assertNotIn("\n", line)
        self.assertEqual(time_budget.escape_data("50%\r\n"), "50%25%0D%0A")


class TestBudgetFile(unittest.TestCase):
    def test_rejects_malformed_budgets(self):
        for data in ([], {"files": {}}, {"default_seconds": 10, "files": {}, "extra": 1},
                     {"default_seconds": 0, "files": {}}, {"default_seconds": True, "files": {}},
                     {"default_seconds": 10, "files": []},
                     {"default_seconds": 10, "files": {"lib/a.dart": 20}},
                     {"default_seconds": 10, "files": {"test/a_test.dart": "20"}}):
            with self.subTest(data=data), self.assertRaises(ValueError):
                time_budget.parse_budget(data)

    def test_checked_in_baseline_is_valid_sorted_and_current(self):
        text = (REPO / time_budget.BUDGET_FILE).read_text(encoding="utf-8")
        budget = time_budget.parse_budget(json.loads(text))
        self.assertEqual(budget.default_seconds, 10)
        self.assertEqual(list(budget.files), sorted(budget.files))
        self.assertEqual(text, json.dumps(json.loads(text), indent=2) + "\n")
        for path, ceiling in budget.files.items():
            with self.subTest(path=path):
                self.assertTrue((REPO / path).is_file(), f"{path} no longer exists; remove its entry")
                self.assertGreater(ceiling, budget.default_seconds, "an entry must raise the default")


if __name__ == "__main__":
    unittest.main()
