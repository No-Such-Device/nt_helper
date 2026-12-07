"""Run the Flutter suite, check the per-file time budget, and on main pushes
export a bounded, timing-only report."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from threading import Thread

import time_budget

COMMAND = ["flutter", "test", "--no-pub"]
JOB_NAME = "Test shard {index} of {total}"
MAX_RAW = 16 * 1024 * 1024
MAX_REPORT = 12 * 1024 * 1024
MAX_CASES = 25_000
TEST_PATH = re.compile(r"test/(?:[\w.+@-]+/)*[\w.+@-]+_test\.dart", re.ASCII)
PRIVATE_PATH = re.compile(r"""(?<![\w])(?:file:/{1,3}|[A-Za-z]:[\\/]|/(?:Users|home|private|tmp|var|opt|root)/|\\\\)\S*""")
EVENT_FIELDS = {
    "start": ("protocolVersion",),
    "suite": ("suite",),
    "allSuites": ("count",),
    "testStart": ("test",),
    "testDone": ("testID", "result", "hidden", "skipped"),
    "error": ("testID",),
    "done": ("success",),
}


class TimingError(ValueError):
    pass


def drain(source, capture, durations=None):
    while chunk := os.read(source, 64 * 1024):
        if len(capture) <= MAX_RAW:
            capture.extend(chunk)
        if durations is not None:
            durations.feed(chunk)
    if durations is not None:
        durations.finish()


def run_suite(directory, arguments=(), durations=None):
    command = [*COMMAND, *arguments]
    fifo = directory / "events.fifo"
    capture = bytearray()
    try:
        os.mkfifo(fifo, 0o600)
        anchor = os.open(fifo, os.O_RDWR | os.O_NONBLOCK)
        try:
            reader = os.open(fifo, os.O_RDONLY)
            thread = Thread(target=drain, args=(reader, capture, durations))
            try:
                thread.start()
            except RuntimeError:
                os.close(reader)
                raise
        except (OSError, RuntimeError):
            os.close(anchor)
            raise
    except (OSError, RuntimeError, AttributeError):
        return subprocess.call(command), None

    try:
        status = subprocess.call([*command, "--file-reporter", f"json:{fifo}"])
    finally:
        os.close(anchor)
        thread.join()
        os.close(reader)
    return status, capture if len(capture) <= MAX_RAW else None


def suite_path(value, root):
    if not isinstance(value, str):
        raise TimingError("missing suite path")
    path = value.removeprefix(str(root) + "/")
    if len(path) > 300 or not TEST_PATH.fullmatch(path) or {"..", "."}.intersection(path.split("/")):
        raise TimingError("invalid suite path")
    return path


def case_name(value):
    if not isinstance(value, str):
        raise TimingError("invalid test name")
    name = PRIVATE_PATH.sub("[path withheld]", " ".join(value.split()))
    if not name:
        raise TimingError("empty test name")
    name = "".join(char if char.isprintable() else repr(char)[1:-1] for char in name)
    if len(name) > 600:
        suffix = hashlib.sha256(name.encode()).hexdigest()[:12]
        name = name[:584] + "... " + suffix
    return name


def integer(value, limit):
    if type(value) is not int or not 0 <= value <= limit:
        raise TimingError("invalid numeric field")
    return value


def project_events(raw, root):
    suites = {}
    starts = 0
    for line in raw.splitlines():
        event = json.loads(line)
        kind = event["type"]
        if kind not in EVENT_FIELDS:
            continue
        row = {key: event[key] for key in EVENT_FIELDS[kind]}
        row.update(type=kind, time=integer(event["time"], 6 * 60 * 60 * 1000))
        if kind == "suite":
            suite = row["suite"]
            key = integer(suite["id"], 2**31 - 1)
            source = suite["path"]
            path = suite_path(source, root)
            suites[key] = (source, path)
            row["suite"] = {"id": key, "path": path}
        elif kind == "testStart":
            starts = integer(starts + 1, MAX_CASES)
            test = row["test"]
            suite = integer(test["suiteID"], 2**31 - 1)
            source, path = suites[suite]
            name = test["name"]
            row["test"] = {
                "id": integer(test["id"], 2**31 - 1),
                "suiteID": suite,
                "name": f"loading {path}" if name == f"loading {source}" else case_name(name),
            }
        elif kind in ("testDone", "error"):
            integer(row["testID"], 2**31 - 1)
            if kind == "testDone" and (
                row["result"] not in ("success", "failure", "error")
                or type(row["hidden"]) is not bool or type(row["skipped"]) is not bool
            ):
                raise TimingError("invalid test result")
        elif kind == "allSuites":
            integer(row["count"], MAX_CASES)
        elif kind == "start" and not re.fullmatch(r"0\.1\.\d{1,3}", row["protocolVersion"]):
            raise TimingError("unknown reporter protocol")
        elif kind == "done" and row["success"] is not None and type(row["success"]) is not bool:
            raise TimingError("invalid reporter outcome")
        yield row


def shard_label(shard):
    return "all" if shard is None else f"{shard[0]}/{shard[1]}"


def job_name(shard, local):
    if local:
        return "local"
    return "Tests" if shard is None else JOB_NAME.format(index=shard[0], total=shard[1])


def manifest(root, local, status, shard=None):
    version = json.loads(subprocess.check_output(["flutter", "--version", "--machine"]))
    digest = hashlib.sha256(b"ci-test-timing-v1\nflutter\n" + shard_label(shard).encode() + b"\n")
    for name in (".github/workflows/ci.yml", "pubspec.lock", "dart_test.yaml", "scripts/ci_test_timing.py"):
        digest.update(name.encode() + b"\0" + hashlib.sha256((root / name).read_bytes()).digest())
    image = [os.getenv(name) for name in ("RUNNER_OS", "RUNNER_ARCH", "ImageOS", "ImageVersion")]
    return {
        "version": 1, "repo": "No-Such-Device/nt_helper", "workflow": 392264248,
        "event": "local" if local else "push",
        "run": None if local else int(os.environ["GITHUB_RUN_ID"]),
        "attempt": None if local else int(os.environ["GITHUB_RUN_ATTEMPT"]),
        "sha": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
        "shard": shard_label(shard), "job": job_name(shard, local),
        "jobStatus": "success" if status == 0 else "failure", "workspace": "",
        "toolchain": f"Flutter {version['frameworkVersion']} Dart {version['dartSdkVersion']}",
        "runner": " ".join(image) if not local and all(image) else None,
        "config": digest.hexdigest(),
    }


def pack(raw, directory, output, local, status, shard=None):
    root = Path.cwd().resolve()
    meta = manifest(root, local, status, shard)
    if not local and meta["sha"] != os.environ["GITHUB_SHA"]:
        raise TimingError("checkout differs from the main-push SHA")
    upload = directory / "upload"
    upload.mkdir(mode=0o700)
    metadata = json.dumps(meta, separators=(",", ":")).encode() + b"\n"
    (upload / "manifest.json").write_bytes(metadata)
    length = len(metadata)
    with (upload / "flutter.jsonl").open("wb") as handle:
        for event in project_events(raw, root):
            data = json.dumps(event, separators=(",", ":")).encode() + b"\n"
            length += len(data)
            if length > MAX_REPORT:
                raise TimingError("timing report exceeds size bound")
            handle.write(data)
    upload.rename(output)


def annotate(kind, message, file=None):
    if os.getenv("GITHUB_ACTIONS") == "true":
        location = f" file={time_budget.escape_property(file)}" if file else ""
        print(f"::{kind}{location}::{time_budget.escape_data(message)}", flush=True)
    else:
        print(f"{kind}: {message}", flush=True)


def check_budget(durations, root):
    """Return 1 when a file exceeds its time budget, otherwise 0."""
    if durations.error:
        annotate("warning", f"Test time budget not checked: the reporter stream could not be read ({durations.error}).")
        return 0
    if not durations.events:
        annotate("warning", "Test time budget not checked: the Flutter reporter stream was not captured.")
        return 0
    if not durations.timed:
        annotate("warning", "Test time budget not checked: the reporter stream contained no test timings.")
        return 0
    try:
        budget = time_budget.load_budget(root / time_budget.BUDGET_FILE)
    except (OSError, ValueError) as error:
        annotate("error", f"Test time budget not checked: {error}", time_budget.BUDGET_FILE)
        return 1
    found = time_budget.violations(durations.totals, budget)
    print(f"Test time budget: {len(durations.totals)} files checked, {len(found)} over budget.", flush=True)
    for violation in found:
        message = time_budget.report(violation)
        print(message, flush=True)
        if os.getenv("GITHUB_ACTIONS") == "true":
            print(time_budget.annotation(violation), flush=True)
    return 1 if found else 0


def test_files(paths, root):
    """List test files the way `flutter test` discovers them, relative to root."""
    found = set()
    for path in paths or ["test"]:
        target = root / path
        if target.is_dir():
            for directory, _, names in os.walk(target):
                found.update(
                    Path(directory, name).relative_to(root).as_posix()
                    for name in names
                    if name.endswith("_test.dart") and os.path.isfile(os.path.join(directory, name))
                )
        else:
            found.add(Path(path).as_posix())
    return sorted(found)


def shard_files(files, shard):
    index, total = shard
    return files[index::total]


def roots():
    """Forms of the working directory that Flutter may use in suite paths."""
    found = [str(Path.cwd().resolve()), os.getcwd()]
    logical = os.getenv("PWD")
    try:
        if logical and os.path.samefile(logical, os.getcwd()):
            found.append(logical)
    except OSError:
        pass
    return list(dict.fromkeys(found))


def parse_arguments(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--local", action="store_true", help="label any exported report as a local run")
    parser.add_argument("--total-shards", type=int,
                        help="split the test files (not the tests inside them) into this many shards")
    parser.add_argument("--shard-index", type=int, help="zero-based shard to run")
    parser.add_argument("paths", nargs="*", help="test files or folders (default: the whole suite)")
    args = parser.parse_args(argv)
    if (args.total_shards is None) != (args.shard_index is None) or (
        args.total_shards is not None and not 0 <= args.shard_index < args.total_shards
    ):
        parser.error("--total-shards and --shard-index go together, with 0 <= index < total")
    return args


def main(argv=None):
    args = parse_arguments(sys.argv[1:] if argv is None else argv)
    shard = None if args.total_shards is None else (args.shard_index, args.total_shards)
    root = Path.cwd().resolve()
    arguments = [*args.paths]
    if shard:
        files = test_files(args.paths, root)
        if not files:
            annotate("error", f"No test files found under {' '.join(args.paths) or 'test'}; nothing to shard.")
            return 1
        arguments = shard_files(files, shard)
        print(f"Shard {shard[0]} of {shard[1]}: {len(arguments)} test files.", flush=True)
        if not arguments:
            return 0
    main_push = (os.getenv("GITHUB_EVENT_NAME"), os.getenv("GITHUB_REF")) == ("push", "refs/heads/main")
    destination = Path(os.environ["RUNNER_TEMP"]) if os.getenv("RUNNER_TEMP") else None
    try:
        scratch = tempfile.TemporaryDirectory(prefix="nt-helper-timing-", dir=destination, ignore_cleanup_errors=True)
    except OSError:
        annotate("warning", "Test time budget not checked: no scratch directory for the reporter stream.")
        status = subprocess.call([*COMMAND, *arguments])
        return status if status >= 0 else 128 - status
    with scratch as path:
        directory = Path(path).resolve()
        durations = time_budget.Durations(roots())
        status, raw = run_suite(directory, arguments, durations)
        status = status if status >= 0 else 128 - status
        over_budget = check_budget(durations, root)
        result = status or over_budget
        try:
            if raw and destination and (args.local or main_push):
                pack(raw, directory, destination / "nt-helper-ci-timing", args.local, result, shard)
        except TimingError as error:
            print(f"CI timing report unavailable ({error}).", file=sys.stderr)
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
            print(f"CI timing report unavailable ({type(error).__name__}).", file=sys.stderr)
    return result


if __name__ == "__main__":
    sys.exit(main())
