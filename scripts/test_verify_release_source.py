"""Use real throwaway Git history and stub only the read-only GitHub response."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from verify_release_source import verify_ci

ROOT = Path(__file__).resolve().parents[1]


class ReleaseSourceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.env = dict(os.environ, GIT_AUTHOR_NAME="Test", GIT_COMMITTER_NAME="Test",
                        GIT_AUTHOR_EMAIL="test@example.com", GIT_COMMITTER_EMAIL="test@example.com")
        self.git("init", "-b", "main")
        (self.root / "pubspec.yaml").write_text("version: 2.67.1+401\n")
        self.git("add", ".")
        self.git("commit", "-m", "fixture")
        self.sha = self.git("rev-parse", "HEAD")
        self.git("update-ref", "refs/remotes/origin/main", self.sha)
        self.git("tag", "v2.67.1")
        self.response = {"workflow_runs": [self.run_record()]}
        self.bin = self.root / "bin"
        self.bin.mkdir()
        gh = self.bin / "gh"
        gh.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$API_ARGUMENTS"\ncat "$API_RESPONSE"\n')
        gh.chmod(0o755)
        self.env.update(PATH=f"{self.bin}:{self.env['PATH']}",
                        API_RESPONSE=str(self.root / "response.json"),
                        API_ARGUMENTS=str(self.root / "arguments"))

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.root, env=self.env,
                                       text=True, stderr=subprocess.STDOUT).strip()

    def run_record(self):
        return dict(id=10, head_sha=self.sha, head_branch="main", event="push",
                    status="completed", conclusion="success")

    def verify(self, tag="v2.67.1"):
        Path(self.env["API_RESPONSE"]).write_text(json.dumps(self.response))
        return subprocess.run(["python3", str(ROOT / "scripts/verify_release_source.py"),
                               "--tag", tag, "--repository", "No-Such-Device/nt_helper"],
                              cwd=self.root, env=self.env, capture_output=True, text=True,
                              timeout=30)

    def test_accepts_exact_merged_tag_and_queries_only_its_ci(self):
        result = self.verify()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.root / "arguments").read_text().splitlines(), [
            "api", "repos/No-Such-Device/nt_helper/actions/workflows/ci.yml/runs"
            f"?head_sha={self.sha}&event=push&per_page=100"])

    def test_valid_queued_tag_survives_main_advancing(self):
        (self.root / "later").touch()
        self.git("add", "later")
        self.git("commit", "-m", "later main")
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        self.git("checkout", "v2.67.1")
        self.assertEqual(self.verify().returncode, 0)

    def test_rejects_unmerged_branch_even_with_successful_ci(self):
        self.git("switch", "-c", "unmerged")
        self.git("commit", "--allow-empty", "-m", "unmerged")
        self.git("tag", "v2.67.2")
        result = self.verify("v2.67.2")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not on merged main", result.stderr)
        self.assertFalse((self.root / "arguments").exists())

    def test_rejects_side_parent_of_merge_and_mismatched_checkout(self):
        self.git("switch", "-c", "feature")
        self.git("commit", "--allow-empty", "-m", "feature")
        feature = self.git("rev-parse", "HEAD")
        self.git("tag", "v2.67.2")
        self.git("switch", "main")
        self.git("merge", "--no-ff", "feature", "-m", "merge")
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")
        self.assertIn("Checkout does not match", self.verify().stderr)
        self.git("checkout", feature)
        self.assertIn("not on merged main", self.verify("v2.67.2").stderr)

    def test_rejects_missing_or_version_mismatched_tag(self):
        for tag in ("v2.67", "v2.67.9", "--all"):
            with self.subTest(tag=tag):
                self.assertNotEqual(self.verify(tag).returncode, 0)
        self.git("tag", "v2.67.3")
        self.assertIn("does not match pubspec", self.verify("v2.67.3").stderr)

    def test_rejects_non_green_or_non_terminal_exact_ci(self):
        for status, conclusion in (("queued", None), ("in_progress", None),
                                   ("completed", "failure"), ("completed", "cancelled"),
                                   ("completed", "skipped"), ("completed", "neutral"),
                                   ("completed", "timed_out"), ("completed", None)):
            with self.subTest(status=status, conclusion=conclusion):
                run = self.run_record()
                run.update(status=status, conclusion=conclusion)
                with self.assertRaises(ValueError):
                    verify_ci(self.sha, {"workflow_runs": [run]})

    def test_unrelated_or_old_green_does_not_authorize_release(self):
        for field, value in (("head_sha", "other"), ("head_branch", "feature"),
                             ("event", "pull_request")):
            with self.subTest(field=field):
                run = self.run_record()
                run[field] = value
                with self.assertRaises(ValueError):
                    verify_ci(self.sha, {"workflow_runs": [run]})
        with self.assertRaises(ValueError):
            verify_ci(self.sha, {"workflow_runs": []})
        failed = self.run_record()
        failed.update(id=11, conclusion="failure")
        with self.assertRaises(ValueError):
            verify_ci(self.sha, {"workflow_runs": [self.run_record(), failed]})
        # A successful earlier attempt of the same run cannot mask a failed rerun.
        failed.update(id=10, run_attempt=2)
        with self.assertRaises(ValueError):
            verify_ci(self.sha, {"workflow_runs": [failed, self.run_record()]})


if __name__ == "__main__":
    unittest.main()
