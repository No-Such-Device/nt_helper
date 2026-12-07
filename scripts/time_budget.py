"""Check per-file Flutter test time against the checked-in budget."""
from dataclasses import dataclass
import json
import math
import os
from pathlib import PurePosixPath

BUDGET_FILE = "test/time_budget.json"
GUIDANCE = (
    "Make the test faster before raising its ceiling: drive time with fakeAsync "
    "or pump(duration) instead of real waits, avoid pumpAndSettle on long "
    "animations, share expensive setup in setUpAll, and split oversized files. "
    f"A higher ceiling is an explicit, reviewed entry in {BUDGET_FILE}."
)


@dataclass(frozen=True)
class Budget:
    default_seconds: float
    files: dict

    def ceiling(self, path):
        return self.files.get(path, self.default_seconds)


@dataclass(frozen=True)
class Violation:
    path: str
    seconds: float
    ceiling: float
    explicit: bool


def _seconds(value, what):
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or value <= 0:
        raise ValueError(f"{what} must be a positive number of seconds")
    return value


def parse_budget(data):
    if not isinstance(data, dict) or set(data) != {"default_seconds", "files"}:
        raise ValueError("budget must contain exactly default_seconds and files")
    default = _seconds(data["default_seconds"], "default_seconds")
    files = data["files"]
    if not isinstance(files, dict):
        raise ValueError("files must map test paths to seconds")
    for path, ceiling in files.items():
        if not path.startswith("test/") or not path.endswith("_test.dart"):
            raise ValueError(f"{path} is not a test file path")
        _seconds(ceiling, path)
    return Budget(default, dict(files))


def load_budget(path):
    with open(path, encoding="utf-8") as handle:
        return parse_budget(json.load(handle))


def parse_events(raw):
    events = []
    for line in raw.decode("utf-8").splitlines():
        if line.strip():
            event = json.loads(line)
            if not isinstance(event, dict):
                raise ValueError("reporter event is not an object")
            events.append(event)
    return events


def relative_path(path, roots):
    """Return path relative to the first root containing it, or None if unusable."""
    if not isinstance(path, str) or not path:
        return None
    if not path.startswith("/"):
        return PurePosixPath(path).as_posix()
    for root in roots:
        prefix = str(root).rstrip("/") + "/"
        if path.startswith(prefix):
            return path[len(prefix):]
    real = os.path.realpath(path)
    for root in roots:
        prefix = os.path.realpath(root).rstrip("/") + "/"
        if real.startswith(prefix):
            return real[len(prefix):]
    return path


class Durations:
    """Accumulate each file's test time in milliseconds from a reporter stream.

    The loading entry (compilation) is excluded; setUpAll and tearDownAll count.
    feed() and finish() never raise: an unreadable stream sets `error` instead.
    """

    NEEDED = (b'"suite"', b'"testStart"', b'"testDone"')

    def __init__(self, roots):
        self.roots = [roots] if isinstance(roots, (str, os.PathLike)) else list(roots)
        self.suites = {}
        self.starts = {}
        self.totals = {}
        self.events = 0
        self.timed = 0
        self.error = None
        self._pending = b""

    def feed(self, chunk):
        if self.error:
            return
        lines = (self._pending + chunk).split(b"\n")
        self._pending = lines.pop()
        for line in lines:
            self._line(line)

    def finish(self):
        line, self._pending = self._pending, b""
        self._line(line)

    def _line(self, line):
        if self.error or not line.strip():
            return
        try:
            self.events += 1
            if any(marker in line for marker in self.NEEDED):
                event = json.loads(line)
                if not isinstance(event, dict):
                    raise ValueError("reporter event is not an object")
                self.event(event)
        except Exception as error:  # an unreadable stream must not stop the drain
            self.error = type(error).__name__

    def event(self, event):
        kind = event.get("type")
        if kind == "suite":
            suite = event["suite"]
            source = suite.get("path")
            path = relative_path(source, self.roots)
            self.suites[suite["id"]] = None if path is None else (source, path)
        elif kind == "testStart":
            test = event["test"]
            suite = self.suites[test["suiteID"]]
            if suite is None:
                return
            source, path = suite
            self.totals.setdefault(path, 0)
            if test["name"] != f"loading {source}":
                self.starts[test["id"]] = (path, event["time"])
        elif kind == "testDone" and event["testID"] in self.starts:
            path, started = self.starts.pop(event["testID"])
            self.totals[path] += event["time"] - started
            self.timed += 1


def file_durations(events, roots):
    """Sum each file's test time in milliseconds, excluding its loading entry."""
    durations = Durations(roots)
    for event in events:
        durations.event(event)
    return durations.totals


def violations(durations, budget):
    found = []
    for path, milliseconds in sorted(durations.items()):
        seconds = milliseconds / 1000
        ceiling = budget.ceiling(path)
        if seconds > ceiling:
            found.append(Violation(path, seconds, ceiling, path in budget.files))
    return found


def escape_data(value):
    return value.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")


def escape_property(value):
    return escape_data(value).replace(":", "%3A").replace(",", "%2C")


def printable(value):
    return "".join(char if char.isprintable() else repr(char)[1:-1] for char in value)


def summary(violation):
    source = "its entry in " + BUDGET_FILE if violation.explicit else "the default"
    return (
        f"{printable(violation.path)} spent {violation.seconds:.1f} s in its tests, over "
        f"its {violation.ceiling:g} s ceiling ({source})."
    )


def report(violation):
    return f"Over time budget: {summary(violation)}\n  {GUIDANCE}"


def annotation(violation):
    return (
        f"::error file={escape_property(violation.path)},title=Test time budget::"
        f"{escape_data(summary(violation) + ' ' + GUIDANCE)}"
    )
