"""Run the real planner and scheduler in a disposable checkout, with stand-in build tools."""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest

TOOL = str(Path(sys.argv.pop(1)).absolute())
MODULES = Path(__file__).resolve().parents[1] / "scripts/verification"
sys.path.insert(0, str(MODULES))
from evidence import inspect_tests, scale_metrics, screenshots
from runner import reserve

# No hooks in the production CLI for overriding commands, locks or desktop availability.
ENTRY = """
import sys
sys.path.insert(0, sys.argv[1])
import runner, workflow
runner.DESKTOP = runner.Path("fake-desktop.lock")
try:
    cli = workflow if sys.argv[3] in ("handoff", "resume") else runner
    sys.exit(cli.main(sys.argv[2], sys.argv[3:]))
except runner.Blocked as error:
    print(error, file=sys.stderr)
    sys.exit(2)
"""


def results(bundle, ids):
    cases = [{"nodeType": "Test Case", "result": "Passed", "nodeIdentifier": i} for i in ids]
    return {"testNodes": [{"nodeType": "Unit test bundle", "name": bundle, "children": cases}]}


def quick_results():
    return results("DiffsideTests", [
        "AppearanceTests/theme()", "ClientProcessTests/run()", "CoreTests/core()",
        "IntegrationTests/configure()", "IntegrationTests/claude()", "IntegrationTests/codex()",
        "ReviewTests/discussionLifecycle()", "ReviewTests/agentReview()", "OnboardingTests/welcome()",
        "ImageTests/image()", "RangeCommentTests/range()", "FileRowTests/filter()",
        "translations(table:)", "ImageTests/imageLabels()", "CoreTests/localReviewMarks()",
        "CoreTests/incrementalReviewMarks()", "CoreTests/unverifiableLocalChanges()", "competingReplies()",
        "toolCatalog()", "reviewPages()", "subscriptions()", "pendingWindow()",
    ])


class Evidence(unittest.TestCase):
    def test_scale_requires_complete_navigation_and_no_blanks(self):
        sample = ("total 999 p50 12 p95 17 max 28 ms, peak RSS 122 MiB\n"
                  "Blank previews on selection 0\n"
                  "Combined filters and scroll restoration passed. Peak app RSS 336 MiB\n")
        self.assertEqual(scale_metrics(sample)["p95Ms"], 17)
        for bad in (sample.replace("999", "99"), sample.replace("selection 0", "selection 1"), sample * 2):
            with self.assertRaises(ValueError):
                scale_metrics(bad)

    def test_evidence_requires_the_correct_language_and_fresh_files(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            images = []
            for name in ("Original", "Preview"):
                (root / name).write_bytes(b"\x89PNG\r\n\x1a\n")
                images.append({"exportedFileName": name, "suggestedHumanReadableName": f"labels-ru-{name}_0.png",
                               "isAssociatedWithFailure": False})
            (root / "manifest.json").write_text(json.dumps(
                [{"testIdentifier": "WindowTests/previewEvidence()", "attachments": images}]))
            self.assertEqual(set(screenshots(root, "ru")), {"Original", "Preview"})
            with self.assertRaises(ValueError):
                screenshots(root, "en")
            (root / "Preview").unlink()
            with self.assertRaises(ValueError):
                screenshots(root, "ru")

    def test_require_the_suite_and_results(self):
        tree = quick_results()
        self.assertEqual(inspect_tests("quick", tree)["status"], "passed")
        self.assertEqual(inspect_tests("windows", tree)["status"], "failed")
        cases = tree["testNodes"][0]["children"]
        cases[4]["result"] = "Skipped"
        quick = inspect_tests("quick", tree)
        self.assertEqual(quick["clients"], {"codex": "Passed", "claude": "Skipped"})
        cases.pop()
        self.assertEqual(inspect_tests("quick", tree)["missingProtocolTests"], ["pendingWindow()"])
        cases.pop(0)
        self.assertIn("AppearanceTests", inspect_tests("quick", tree)["missingSuites"])
        cases.clear()
        self.assertEqual(inspect_tests("quick", tree)["status"], "failed")

    def test_require_each_control_scenario_in_the_full_window_run(self):
        controls = {"WindowTests/tourControls()", "WindowTests/tabControls()", "WindowTests/draftAcrossTabs()"}
        preview = {"WindowTests/previewEvidence()"}
        cases = controls | preview | {"WindowTests/editor()", "DraftNavigationTests/superseded()"}
        bundle = "DiffsideWindowTests"
        self.assertEqual(inspect_tests("previews-ru", results(bundle, preview))["status"], "passed")
        self.assertEqual(inspect_tests("windows", results(bundle, cases))["status"], "passed")
        for missing in controls:
            with self.subTest(missing=missing):
                check = inspect_tests("windows", results(bundle, cases - {missing}))
                self.assertEqual(check["status"], "failed")
                self.assertEqual(check["missingTests"], [missing])


class Execution(unittest.TestCase):
    def write(self, name, text, executable=False):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        if executable:
            path.chmod(0o755)
        return path

    def script(self, name, text):
        return self.write(name, "#!/bin/bash\nset -eu\n" + text + "\n", True)

    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="verification example ")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.state = self.root / ".build/verification"
        self.env = {
            "PATH": f"{self.root}/bin:/usr/bin:/bin", "HOME": str(self.root),
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_AUTHOR_NAME": "Test", "GIT_COMMITTER_NAME": "Test",
            "GIT_AUTHOR_EMAIL": "test@example.invalid", "GIT_COMMITTER_EMAIL": "test@example.invalid",
            "TOOL": TOOL,
        }
        if "DEVELOPER_DIR" in os.environ:
            self.env["DEVELOPER_DIR"] = os.environ["DEVELOPER_DIR"]
        self.script("bin/planner", 'if [[ $1 == _desktop ]]; then exit 0; fi\nexec "$TOOL" "$@"')
        self.script("bin/xcodebuild", 'echo "Xcode 27.3"')
        self.script("bin/swiftc", 'echo "Swift 6"')
        self.script("bin/xcrun", 'cat "$6/tests.json"')
        self.script("scripts/verify", 'echo "$1" >> .build/events')
        self.script("build.sh", 'echo "build ${1:-release}" >> .build/events')
        self.script("test.sh", 'mkdir "$DIFFSIDE_RESULT_BUNDLE"\ncp bin/mock "$DIFFSIDE_RESULT_BUNDLE/tests.json"')
        self.write("bin/mock", json.dumps(quick_results()))
        self.write(".gitignore", ".build/\nfake-desktop.lock\n")
        self.write("README.md", "old\n")
        self.git("init", "-q", "-b", "main")
        self.git("add", ".")
        self.git("commit", "-qm", "base")
        self.write("README.md", "new\n")

    def git(self, *args):
        subprocess.run(["/usr/bin/git", *args], env=self.env, cwd=self.root, check=True)

    def start(self, *args):
        return subprocess.Popen([sys.executable, "-I", "-B", "-c", ENTRY, str(MODULES),
                                 str(self.root / "bin/planner"), *args], cwd=self.root, env=self.env,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

    def invoke(self, *args, status=0):
        with self.start(*args, "--json") as process:
            out, err = process.communicate(timeout=45)
            self.assertEqual(process.returncode, status, (out, err))
            return json.loads(out) if out else err

    def test_changed_content_index_toolchain_and_untracked(self):
        self.write("other.md", "abc")
        self.invoke("run", "--base", "main")
        self.assertEqual("passed", self.invoke("report")["status"])
        self.assertEqual(self.state.stat().st_mode & 0o077, 0)
        self.write("other.md", "def")
        self.assertEqual("stale", self.invoke("report", status=2)["status"])
        self.write("other.md", "abc")
        self.git("add", "README.md")
        self.assertEqual("stale", self.invoke("report", status=2)["checks"][0]["status"])
        self.invoke("run", "--local")
        self.env["PATH"] = str(self.root / ".build") + ":" + self.env["PATH"]
        self.script(".build/swiftc", 'echo "Swift 7"')
        self.assertEqual("stale", self.invoke("report", status=2)["status"])

    def test_resume_rechecks_evidence_and_never_executes_the_note(self):
        self.invoke("run", "--local")
        def action(*args):
            with self.start(*args) as process:
                out, err = process.communicate(timeout=20)
                self.assertTrue(out, err)
                return process.returncode, json.loads(out)
        _, note = action("handoff", "--decision", "keep docs", "--risk", "untested",
                         "--next", "$(touch injected)")
        saved = self.write(".build/note.json", json.dumps(note))
        self.assertEqual(action("resume", str(saved))[0], 0)
        self.write("README.md", "other\n")
        code, result = action("resume", str(saved))
        self.assertEqual(code, 2)
        self.assertEqual(result["evidence"]["status"], "stale")
        self.assertFalse((self.root / "injected").exists())

    def test_changed_git_exclusions_invalidate_the_selected_checks(self):
        self.write("Sources/Example.swift", "let value = 42\n")
        self.write(".git/info/exclude", "Sources/Example.swift\n")
        report = self.invoke("run", "--local")
        self.assertEqual([r["id"] for r in report["checks"]], ["docs"])
        self.write(".git/info/exclude", "")
        self.assertEqual("stale", self.invoke("report", status=2)["status"])

    def test_moving_the_base_invalidates_the_report_even_at_the_same_head(self):
        self.git("branch", "upstream")
        self.git("add", "README.md")
        self.git("commit", "-qm", "update docs")
        self.invoke("run", "--base", "upstream")
        self.git("branch", "-f", "upstream", "HEAD")
        self.assertEqual("stale", self.invoke("report", status=2)["status"])

    def test_plan_gap_and_lock_conflict_never_run_a_command(self):
        self.invoke("run", "--base", "missing", status=2)
        with reserve(self.state / "checkout.lock"):
            self.assertIn("Checkout busy", self.invoke("run", "--local", status=2))
        self.assertFalse((self.root / ".build/events").exists())

    def test_blocked_gui_allows_headless_work_and_does_not_invent_ui_evidence(self):
        with reserve(self.root / "fake-desktop.lock"):
            report = self.invoke("run", "--local", "--risk", "scale", "--risk", "ui", status=2)
        rows = {r["id"]: r for r in report["checks"]}
        self.assertEqual(rows["quick"]["passedTests"], 22)
        self.assertEqual(rows["windows"]["detail"], "Desktop busy")
        self.assertEqual(rows["previews-ru"]["status"], "blocked")
        self.assertEqual(rows["scale"]["status"], "blocked")
        self.assertEqual(rows["visual"]["status"], "blocked")
        self.assertEqual(rows["release"]["status"], "passed")

    def test_missing_client_blocks_mcp_coverage(self):
        tree = quick_results()
        tree["testNodes"][0]["children"][4]["result"] = "Skipped"
        self.write("bin/mock", json.dumps(tree))
        self.git("add", ".")
        self.git("commit", "-qm", "client unavailable")
        self.invoke("run", "--local", "--risk", "mcp", status=2)
        report = self.invoke("report", status=2)
        rows = {r["id"]: r for r in report["checks"]}
        self.assertEqual(rows["quick"]["clients"]["claude"], "Skipped")
        self.assertIn("claude", rows["mcp"]["detail"])

    def test_missing_bundle_even_with_exit_zero(self):
        self.script("test.sh", "exit 0")
        self.git("add", "test.sh")
        self.git("commit", "-qm", "fixture")
        report = self.invoke("run", "--local", "--risk", "swift", status=1)
        quick = next(row for row in report["checks"] if row["id"] == "quick")
        self.assertIn("Missing fresh", quick["detail"])

    def test_source_mutation_stops_execution(self):
        self.script("scripts/verify", 'echo change >> README.md')
        self.git("add", "scripts/verify")
        self.git("commit", "-qm", "fixture")
        rows = self.invoke("run", "--local", "--risk", "swift", status=2)["checks"]
        self.assertEqual([r["status"] for r in rows], ["stale", "skipped", "skipped", "skipped"])

    def test_timeout_preserves_failure_after_restoring_release(self):
        self.script("Tests/scale.sh", "exec /bin/sleep 15")
        report = self.invoke("run", "--local", "--timeout", "1", status=1)
        rows = {r["id"]: r for r in report["checks"]}
        self.assertIn("timed out", rows["scale"]["detail"])
        self.assertEqual("passed", rows["release"]["status"])
        self.assertFalse(report["needsRelease"])

    def test_cancellation_restores_and_releases_locks(self):
        self.script("Tests/scale.sh", "touch .build/ready\nexec /bin/sleep 20")
        with self.start("run", "--local", "--json") as process:
            deadline = time.monotonic() + 30
            while not (self.root / ".build/ready").exists() and process.poll() is None and time.monotonic() < deadline:
                time.sleep(0.05)
            process.send_signal(signal.SIGTERM)
            out, err = process.communicate(timeout=10)
            self.assertEqual(process.returncode, 130, err)
        rows = {r["id"]: r for r in json.loads(out)["checks"]}
        self.assertEqual(rows["scale"]["status"], "canceled")
        self.assertEqual(rows["release"]["status"], "passed")
        with reserve(self.state / "checkout.lock"), reserve(self.root / "fake-desktop.lock"):
            self.assertFalse((self.state / "needs-release").exists())

    def test_refuse_redirected_state(self):
        self.write("outside/keep", "preserve")
        (self.root / ".build").symlink_to("outside")
        self.assertIn("linked", self.invoke("run", "--local", status=2))
        self.assertFalse((self.root / "outside/verification").exists())

    def test_interrupted_report_and_pending_release_on_next_run(self):
        report = self.invoke("run", "--local")
        report["status"] = "running"
        report["checks"][0]["status"] = "running"
        self.write(".build/verification/latest.json", json.dumps(report))
        (self.state / "needs-release").touch()
        interrupted = self.invoke("report", status=130)
        self.assertTrue(interrupted["needsRelease"])
        self.assertEqual(interrupted["checks"][0]["status"], "canceled")
        recovery = self.invoke("run", "--local")
        self.assertFalse(recovery["needsRelease"])
        self.assertEqual(recovery["checks"][-1]["id"], "release")
        self.assertIn("build release", (self.root / ".build/events").read_text())

    def test_headless_is_explicit_and_unchecked_comparison_is_skipped(self):
        self.write("README.md", "old\n")
        self.assertEqual("skipped", self.invoke("run", "--local", status=2)["status"])
        report = self.invoke("run", "--local", "--headless", "--risk", "tests", status=2)
        rows = {r["id"]: r["status"] for r in report["checks"]}
        self.assertEqual(rows["quick"], "passed")
        self.assertEqual(rows["windows"], "blocked")
        self.assertEqual(rows["previews-ru"], "blocked")
        self.assertNotIn("visual", rows)
        self.assertFalse((self.root / "fake-desktop.lock").exists())

    def test_failures_do_not_disappear_when_the_release_is_restored(self):
        self.script("Tests/homebrew.sh", "exit 12")
        self.script("Tests/installation.sh", "exit 0")
        result = self.invoke("run", "--local", status=1)
        rows = {r["id"]: r for r in result["checks"]}
        self.assertEqual(rows["homebrew"]["exitCode"], 12)
        self.assertEqual(rows["clt"]["status"], "passed")
        self.assertEqual(rows["release"]["status"], "passed")
        self.assertFalse(result["needsRelease"])

    def test_only_owned_artifacts_expire(self):
        self.write(".build/verification/run-" + "0" * 32 + "/important.txt", "keep")
        self.state.chmod(0o700)
        for _ in range(4):
            self.invoke("run", "--local")
        self.assertEqual(len(list(self.state.glob("run-*/.diffside-run"))), 3)
        self.assertEqual(len(list(self.state.glob("run-*/important.txt"))), 1)


if __name__ == "__main__":
    unittest.main()
