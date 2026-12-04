"""Validate a tag build's source and exact-commit CI before publishing anything."""
import argparse
import json
import re
import subprocess


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def verify_tag(tag):
    if not re.fullmatch(r"v\d+\.\d+\.\d+", tag):
        raise ValueError("Release tags must be vMAJOR.MINOR.PATCH")
    sha = git("rev-parse", "--verify", f"refs/tags/{tag}^{{commit}}")
    if git("rev-parse", "HEAD") != sha:
        raise ValueError("Checkout does not match the release tag")
    # Main may advance while a tag build queues; exact equality at build time
    # would reject valid releases. A merged first-parent commit stays verifiable.
    main = git("rev-list", "--first-parent", "refs/remotes/origin/main").splitlines()
    if sha not in main:
        raise ValueError("Release tag is not on merged main's first-parent history")
    pubspec = git("show", f"{sha}:pubspec.yaml")
    version = re.search(r"^version: (\d+\.\d+\.\d+)\+\d+\s*$", pubspec, re.MULTILINE)
    if version is None or f"v{version[1]}" != tag:
        raise ValueError("Release tag does not match pubspec.yaml")
    return sha


def verify_ci(sha, response):
    runs = [run for run in response["workflow_runs"]
            if run.get("head_sha") == sha and run.get("head_branch") == "main"
            and run.get("event") == "push"]
    if not runs:
        raise ValueError("No main-push CI run for the exact release commit")
    latest = max(runs, key=lambda run: (run["id"], run.get("run_attempt", 1)))
    if latest.get("status") != "completed" or latest.get("conclusion") != "success":
        raise ValueError("Latest exact-commit main CI must complete successfully before release")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", required=True)
    parser.add_argument("--repository", required=True)
    args = parser.parse_args()
    if not re.fullmatch(r"[\w.-]+/[\w.-]+", args.repository):
        parser.error("Expected OWNER/REPOSITORY")
    sha = verify_tag(args.tag)
    response = json.loads(subprocess.check_output([
        "gh", "api", f"repos/{args.repository}/actions/workflows/ci.yml/runs"
        f"?head_sha={sha}&event=push&per_page=100",
    ], text=True))
    verify_ci(sha, response)


if __name__ == "__main__":
    main()
