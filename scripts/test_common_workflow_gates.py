"""Check executable CI/release gates, including intentionally bad workflows."""
import copy
import json
import os
from pathlib import Path
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]


def load_workflow(name):
    return json.loads(subprocess.check_output([
        "ruby", "-ryaml", "-rjson", "-e",
        "puts JSON.generate(YAML.load_file(ARGV[0]))",
        str(ROOT / ".github/workflows" / name),
    ], text=True))


def ci_gates(workflow):
    errors = []
    jobs = workflow["jobs"]
    aggregate = jobs["ci-success"]
    if set(jobs) != {"test", "ci-success"} or jobs["test"].get("runs-on") != "ubuntu-24.04":
        errors.append("keep analysis and the full suite together on hosted Ubuntu")
    if aggregate.get("runs-on") != ["self-hosted", "Linux", "X64"]:
        errors.append("preserve the aggregate runner route")
    if workflow.get("concurrency") != {
        "group": "ci-${{ github.workflow }}-${{ github.event_name }}-${{ github.event.pull_request.number || github.sha }}",
        "cancel-in-progress": "${{ github.event_name == 'pull_request' }}",
    }:
        errors.append("cancel superseded PRs only; isolate main/manual commits")
    if aggregate.get("if") != "always()" or aggregate.get("needs") != "test":
        errors.append("aggregate must always inspect the complete test job")
    if workflow.get("permissions") != {"contents": "read"}:
        errors.append("CI permissions must remain read-only")
    triggers = workflow.get("on", workflow.get("true"))
    if set(triggers) != {"pull_request", "push", "workflow_dispatch"} or triggers["push"] != {"branches": ["main"]}:
        errors.append("CI must validate PRs and main pushes")
    steps = jobs["test"]["steps"]
    required = [
        "python3 -m unittest discover -s scripts -p 'test_*.py' -v",
        "flutter pub get",
        "dart run build_runner build --delete-conflicting-outputs",
        "flutter analyze --no-pub --fatal-infos",
        "dart run tool/verify_dart_policies.dart",
    ]
    flutter = [step for step in steps if step.get("uses") == "subosito/flutter-action@v2"]
    if len(flutter) != 1 or flutter[0].get("with") != {
        "channel": "stable", "flutter-version": "${{ env.FLUTTER_VERSION }}",
        "cache": True, "pub-cache": True,
    }:
        errors.append("use the Flutter action's version/lockfile-aware download caches")
    positions = []
    for command in required:
        matches = [(index, step) for index, step in enumerate(steps) if step.get("run") == command]
        if len(matches) != 1:
            errors.append(f"missing unconditional gate: {command}")
            continue
        index, step = matches[0]
        positions.append(index)
        if "if" in step or step.get("continue-on-error"):
            errors.append(f"bypassable gate: {command}")
    if positions != sorted(positions):
        errors.append("codegen, analysis and policies must run in order")
    regression = next(step for step in steps if step.get("name") == "Regression suite")
    if regression.get("continue-on-error") or regression.get("if") != "${{ !cancelled() }}":
        errors.append("full suite must not be optional")
    if regression["run"].splitlines()[-1] != "exec flutter test --no-pub":
        errors.append("default suite must not have selection or exclusions")
    allowed_actions = {
        "actions/checkout@v7", "subosito/flutter-action@v2",
        "actions/upload-artifact@ea165f8d65b6e75b540449e92b4886f43607fa02",
    }
    for step in steps:
        if "uses" in step and step["uses"] not in allowed_actions:
            errors.append("unexpected CI action; normal CI must not build binaries")
        if "run" in step and step["run"] not in required and step is not regression:
            errors.append("unexpected CI command; normal CI must not build platform binaries")
    if "secrets." in json.dumps(workflow):
        errors.append("PR validation must not access signing credentials")
    return errors


def release_gates(workflow):
    setup = workflow["jobs"]["setup"]
    steps = setup["steps"]
    command = 'python3 scripts/verify_release_source.py --tag "$RELEASE_TAG" --repository "$GITHUB_REPOSITORY"'
    gate = [step for step in steps if step.get("run") == command]
    if len(gate) != 1:
        return ["missing exact-source/CI release gate"]
    gate = gate[0]
    errors = []
    triggers = workflow.get("on", workflow.get("true"))
    if set(triggers) != {"push", "workflow_dispatch"} or triggers["push"] != {"tags": ["v*"]}:
        errors.append("release builds must be restricted to version tags/manual dispatch")
    if gate.get("if") != "github.event_name == 'push'" or gate.get("continue-on-error"):
        errors.append("tag pushes must not bypass source/CI verification")
    if gate.get("env") != {"GH_TOKEN": "${{ github.token }}", "RELEASE_TAG": "${{ github.ref_name }}"}:
        errors.append("release gate must use the actual ref and scoped token")
    if setup.get("permissions") != {"contents": "read", "actions": "read"}:
        errors.append("source verification needs only read access")
    routes = {
        "setup": ["self-hosted", "Linux", "X64"],
        "create-release": ["self-hosted", "Linux", "X64"],
        "android": ["self-hosted", "Linux", "X64"],
        "android_aab_play_store": ["self-hosted", "Linux", "X64"],
        "windows": ["self-hosted", "Windows", "X64"],
        "linux": ["self-hosted", "Linux", "X64"],
        "macos": ["self-hosted", "macOS", "ARM64"],
        "macos_testflight": ["self-hosted", "macOS", "ARM64"],
        "ios": ["self-hosted", "macOS", "ARM64"],
    }
    if set(workflow["jobs"]) != set(routes):
        errors.append("preserve all seven distribution routes and publication")
    for name, job in workflow["jobs"].items():
        if job.get("runs-on") != routes.get(name):
            errors.append(f"{name} runner route changed; no hosted build fallbacks")
        if name != "setup":
            needs = job.get("needs", [])
            needs = [needs] if isinstance(needs, str) else needs
            # Existing publish/build jobs all depend directly on setup.
            if name in ("create-release", "android", "android_aab_play_store", "windows", "linux", "macos", "macos_testflight", "ios") and "setup" not in needs:
                errors.append(f"{name} can bypass source verification")
    return errors


class CommonWorkflowGateTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.ci = load_workflow("ci.yml")
        cls.release = load_workflow("tag-build.yml")

    def test_required_common_gates_are_on_the_ci_path(self):
        self.assertEqual(ci_gates(self.ci), [])
        self.assertEqual(release_gates(self.release), [])

    def test_sdk_pin_is_shared_by_ci_release_and_local_fvm(self):
        fvm = json.loads((ROOT / ".fvmrc").read_text())
        self.assertEqual(self.ci["env"]["FLUTTER_VERSION"], fvm["flutter"])
        self.assertEqual(self.release["env"]["FLUTTER_VERSION"], fvm["flutter"])

    def test_ci_aggregate_executes_failure_for_every_non_success_result(self):
        step, = self.ci["jobs"]["ci-success"]["steps"]
        self.assertEqual(step["env"], {"TEST_RESULT": "${{ needs.test.result }}"})
        self.assertFalse(step.get("continue-on-error", False))
        for result in ("success", "failure", "skipped", "cancelled", "", "neutral"):
            with self.subTest(result=result):
                run = subprocess.run(["bash", "-c", step["run"]],
                                     env=dict(os.environ, TEST_RESULT=result),
                                     capture_output=True, text=True, timeout=5)
                self.assertEqual(run.returncode == 0, result == "success")

    def test_mutants_cannot_remove_condition_or_soften_ci_gates(self):
        for command in ("dart run tool/verify_dart_policies.dart", "flutter analyze --no-pub --fatal-infos"):
            for mutation in ("remove", "if", "continue-on-error"):
                with self.subTest(command=command, mutation=mutation):
                    workflow = copy.deepcopy(self.ci)
                    steps = workflow["jobs"]["test"]["steps"]
                    step = next(step for step in steps if step.get("run") == command)
                    if mutation == "remove":
                        steps.remove(step)
                    else:
                        step[mutation] = "false" if mutation == "if" else True
                    self.assertTrue(ci_gates(workflow))
        workflow = copy.deepcopy(self.ci)
        workflow["jobs"]["ci-success"]["if"] = "success()"
        self.assertTrue(ci_gates(workflow))
        workflow = copy.deepcopy(self.ci)
        step = next(step for step in workflow["jobs"]["test"]["steps"] if step.get("name") == "Regression suite")
        step["run"] = "exec flutter test --no-pub test/policies/"
        self.assertTrue(ci_gates(workflow))

    def test_mutants_cannot_move_builds_to_ci_or_add_credentials_or_runner_fallbacks(self):
        for extra in ({"uses": "example/platform-build@v1"}, {"run": "flutter build apk"},
                      {"run": "echo test", "env": {"KEY": "${{ secrets.SIGNING_KEY }}"}}):
            workflow = copy.deepcopy(self.ci)
            workflow["jobs"]["test"]["steps"].append(extra)
            self.assertTrue(ci_gates(workflow))
        for route in ("windows-latest", ["self-hosted", "Linux", "X64"]):
            workflow = copy.deepcopy(self.release)
            workflow["jobs"]["windows"]["runs-on"] = route
            self.assertTrue(release_gates(workflow))
        workflow = copy.deepcopy(self.ci)
        workflow["concurrency"]["cancel-in-progress"] = True
        self.assertTrue(ci_gates(workflow))
        workflow = copy.deepcopy(self.ci)
        workflow["on" if "on" in workflow else "true"]["pull_request_target"] = None
        self.assertTrue(ci_gates(workflow))

    def test_mutants_cannot_bypass_release_validation(self):
        for mutation in ("remove", "if", "continue-on-error", "env"):
            with self.subTest(mutation=mutation):
                workflow = copy.deepcopy(self.release)
                steps = workflow["jobs"]["setup"]["steps"]
                step = next(step for step in steps if step.get("name") == "Verify merged release source and CI")
                if mutation == "remove":
                    steps.remove(step)
                elif mutation == "env":
                    step["env"]["RELEASE_TAG"] = "v0.0.0"
                else:
                    step[mutation] = "false" if mutation == "if" else True
                self.assertTrue(release_gates(workflow))


if __name__ == "__main__":
    unittest.main()
