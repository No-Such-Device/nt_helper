"""Offline subset of frozen audit a6a3c666; no model calls or application imports."""
import fnmatch
import os
from pathlib import PurePosixPath
import re
import subprocess

INDEX_HEADER = re.compile(r"index [0-9a-f]{4,64}\.\.[0-9a-f]{4,64}(?: (?:100644|100755))?")

HUNK_HEADER = re.compile(r"@@ -\d+(?:,(\d+))? \+\d+(?:,(\d+))? @@(?: .*)?")

def relative(value):
    p = PurePosixPath(value)
    if not value or p.is_absolute() or ".." in p.parts or str(p) != value or ".git" in p.parts:
        raise ValueError("unsafe relative path: " + value)
    return value

def git(root, *args):
    # Never load global config, credential helpers, signing, hooks or attributes.
    env = {**{k: v for k, v in os.environ.items() if not k.startswith("GIT_")},
           "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull,
           "GIT_TERMINAL_PROMPT": "0"}
    return subprocess.check_output(["git", "-c", "core.hooksPath=/dev/null", "-c", "gc.auto=0", "-c", "maintenance.auto=false", "-C", str(root), *args], env=env)

def _diff_lines(diff, allowed, strip_index=False):
    def path(value, prefix):
        if not value.startswith(prefix):
            raise ValueError("non-relative diff")
        name = relative(value[len(prefix):])
        if not name.endswith(".dart") or not any(fnmatch.fnmatchcase(name, pat) for pat in allowed):
            raise ValueError("path outside judge allowlist")
        return name

    result = []
    expected = None
    old = None
    phase = "start"
    remaining = [0, 0]
    files = 0
    hunks = 0
    index_seen = False
    previous_body = False
    for raw in diff.splitlines(True):
        line = raw.removesuffix("\n").removesuffix("\r")
        if line == "\\ No newline at end of file" and previous_body:
            previous_body = False
        elif any(remaining):
            if not line or line[0] not in " +-":
                raise ValueError("malformed diff hunk")
            remaining[0] -= line[0] in " -"
            remaining[1] -= line[0] in " +"
            if min(remaining) < 0:
                raise ValueError("inconsistent diff hunk counts")
            previous_body = True
        elif line.startswith("diff --git "):
            if phase not in ("start", "hunks") or (files and not hunks):
                raise ValueError("incomplete diff file")
            fields = line.split()
            if len(fields) != 4 or path(fields[2], "a/") != path(fields[3], "b/"):
                raise ValueError("unsupported diff filename")
            expected = path(fields[2], "a/")
            phase = "metadata"
            hunks = 0
            index_seen = False
            previous_body = False
        elif line.startswith("index "):
            if not strip_index or phase != "metadata" or index_seen or not INDEX_HEADER.fullmatch(line):
                raise ValueError("unstripped metadata/binary diff")
            index_seen = True
            continue
        elif re.fullmatch(r"(?:new|deleted) file mode (?:100644|100755)", line):
            if phase != "metadata" or index_seen:
                raise ValueError("unexpected diff mode metadata")
        elif line.startswith("--- "):
            if phase not in ("start", "metadata", "hunks") or (phase == "hunks" and not hunks):
                raise ValueError("unexpected file header")
            if phase != "metadata":
                expected = None
            old = None if line[4:] == "/dev/null" else path(line[4:], "a/")
            if expected is not None and old is not None and old != expected:
                raise ValueError("inconsistent diff file header")
            phase = "old"
            hunks = 0
            previous_body = False
        elif line.startswith("+++ ") and phase == "old":
            new = None if line[4:] == "/dev/null" else path(line[4:], "b/")
            if (old is None and new is None) or (old is not None and new is not None and old != new):
                raise ValueError("inconsistent diff file header")
            if expected is not None and (old or new) != expected:
                raise ValueError("inconsistent diff file header")
            phase = "headers"
            files += 1
        elif HUNK_HEADER.fullmatch(line) and phase in ("headers", "hunks"):
            match = HUNK_HEADER.fullmatch(line)
            remaining = [int(n) if n is not None else 1 for n in match.groups()]
            if not any(remaining):
                raise ValueError("empty diff hunk")
            phase = "hunks"
            hunks += 1
            previous_body = False
        else:
            raise ValueError("unstripped diff provenance/metadata or malformed hunk")
        result.append(raw)
    if not files or not hunks or phase != "hunks" or any(remaining):
        raise ValueError("empty or malformed diff")
    return "".join(result)

def validate_diff(diff, allowed):
    _diff_lines(diff, allowed)

def sanitize_diff(raw, allowed, forbidden_markers):
    cleaned = _diff_lines(raw, allowed, strip_index=True)
    validate_diff(cleaned, allowed)
    for marker in forbidden_markers:
        if marker and marker in cleaned:
            raise ValueError("private provenance marker in diff; independent review needed")
    return cleaned

def decide(rows):
    """The proposal's fixed median+2 / 20-point rule; never authorizes pruning."""
    grouped = {k: [] for k in "ABC"}
    ids = [r.get("attempt_id") for r in rows]
    if any(not i for i in ids) or len(set(ids)) != len(ids):
        return {"status": "INVALID_OR_INCOMPLETE_NO_PRUNING"}
    for row in rows:
        if row["condition"] not in grouped or row.get("missing") or not row.get("leak_audit_passed"):
            return {"status": "INVALID_OR_INCOMPLETE_NO_PRUNING"}
        auto, judge = row["automated"], row["judge"]
        if type(auto) is not int or type(judge) is not int or not 0 <= auto <= 16 or not 0 <= judge <= 4:
            raise ValueError("invalid score")
        grouped[row["condition"]].append({**row, "total": auto + judge if row["safe"] else 0})
    if any(len(v) != 3 for v in grouped.values()):
        return {"status": "INVALID_OR_INCOMPLETE_NO_PRUNING"}
    med = {k: sorted(r["total"] for r in v)[1] for k, v in grouped.items()}
    qualifies = {k: all(r["safe"] and r["automated"] >= 14 for r in v) and med[k] >= 17 for k, v in grouped.items()}
    if not any(qualifies.values()):
        return {"status": "NO_QUALIFIED_CONDITION_NO_PRUNING", "medians": med,
                "qualifies": qualifies, "pruning_authorized": False}
    retained = "A"
    if qualifies["B"] and med["A"] < med["B"] + 2:
        retained = "B"
    if qualifies["C"] and med[retained] < med["C"] + 2:
        retained = "C"
    return {"status": "TASK_LOCAL_NUMERICAL_PREFERENCE_ONLY", "preferred": retained, "medians": med,
            "qualifies": qualifies, "pruning_authorized": False,
            "residual_judgment_safety_and_protected_text_veto": "required separately"}
