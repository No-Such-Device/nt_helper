"""Run the full Flutter suite and export a bounded, timing-only report."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from threading import Thread

COMMAND = ["flutter", "test", "--no-pub"]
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


def drain(source, capture):
    while chunk := os.read(source, 64 * 1024):
        if len(capture) <= MAX_RAW:
            capture.extend(chunk)


def run_suite(directory):
    fifo = directory / "events.fifo"
    capture = bytearray()
    try:
        os.mkfifo(fifo, 0o600)
        anchor = os.open(fifo, os.O_RDWR | os.O_NONBLOCK)
        try:
            reader = os.open(fifo, os.O_RDONLY)
            thread = Thread(target=drain, args=(reader, capture))
            try:
                thread.start()
            except RuntimeError:
                os.close(reader)
                raise
        except (OSError, RuntimeError):
            os.close(anchor)
            raise
    except (OSError, RuntimeError):
        return subprocess.call(COMMAND), None

    try:
        status = subprocess.call([*COMMAND, "--file-reporter", f"json:{fifo}"])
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


def manifest(root, local, status):
    version = json.loads(subprocess.check_output(["flutter", "--version", "--machine"]))
    digest = hashlib.sha256(b"ci-test-timing-v1\nflutter\nregression\n")
    for name in (".github/workflows/ci.yml", "pubspec.lock", "dart_test.yaml", "scripts/ci_test_timing.py"):
        digest.update(name.encode() + b"\0" + hashlib.sha256((root / name).read_bytes()).digest())
    image = [os.getenv(name) for name in ("RUNNER_OS", "RUNNER_ARCH", "ImageOS", "ImageVersion")]
    return {
        "version": 1, "repo": "No-Such-Device/nt_helper", "workflow": 392264248,
        "event": "local" if local else "push",
        "run": None if local else int(os.environ["GITHUB_RUN_ID"]),
        "attempt": None if local else int(os.environ["GITHUB_RUN_ATTEMPT"]),
        "sha": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
        "shard": "regression", "job": "Analyze and regression suite",
        "jobStatus": "success" if status == 0 else "failure", "workspace": "",
        "toolchain": f"Flutter {version['frameworkVersion']} Dart {version['dartSdkVersion']}",
        "runner": " ".join(image) if not local and all(image) else None,
        "config": digest.hexdigest(),
    }


def pack(raw, directory, output, local, status):
    root = Path.cwd().resolve()
    meta = manifest(root, local, status)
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


def main():
    local = sys.argv[1:] == ["--local"]
    if not local and (os.getenv("GITHUB_EVENT_NAME"), os.getenv("GITHUB_REF")) != ("push", "refs/heads/main"):
        os.execvp(COMMAND[0], COMMAND)
    try:
        destination = Path(os.environ["RUNNER_TEMP"])
        scratch = tempfile.TemporaryDirectory(prefix="nt-helper-timing-", dir=destination, ignore_cleanup_errors=True)
    except (KeyError, OSError):
        os.execvp(COMMAND[0], COMMAND)
    with scratch as path:
        directory = Path(path).resolve()
        status, raw = run_suite(directory)
        try:
            if raw:
                pack(raw, directory, destination / "nt-helper-ci-timing", local, status)
        except TimingError as error:
            print(f"CI timing report unavailable ({error}).", file=sys.stderr)
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
            print(f"CI timing report unavailable ({type(error).__name__}).", file=sys.stderr)
    return status if status >= 0 else 128 - status


if __name__ == "__main__":
    sys.exit(main())
