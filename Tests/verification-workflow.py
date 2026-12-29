"""Static verification and local dispatch use only disposable Git repositories."""
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

TOOL = str(Path(sys.argv.pop(1)).absolute())
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts/verification"))
import dispatch
import workflow
from runner import Blocked, STATE, reserve


class Workflow(unittest.TestCase):
    def git(self, *args):
        return subprocess.check_output(["/usr/bin/git", "-c", "user.name=Test",
                                        "-c", "user.email=test@example.invalid", *args],
                                       env={"PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1",
                                            "GIT_CONFIG_GLOBAL": "/dev/null"}, text=True).strip()

    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="dispatch example ")
        self.addCleanup(temp.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(temp.name)
        self.git("init", "--template=", "-q", "-b", "main")
        self.git("commit", "-qm", "base", "--allow-empty")
        self.sha = self.git("rev-parse", "HEAD")
        self.conn = dispatch.database()
        self.addCleanup(self.conn.close)

    def cli(self, *args):
        with patch("builtins.print"):
            return workflow.main(TOOL, list(args))

    def add(self, *options):
        return self.cli("queue", "add", "--issue", "16", "--commit", self.sha, *options)

    def job(self):
        return self.conn.execute("SELECT * FROM jobs WHERE issue=16").fetchone()

    def candidate(self):
        for path in (workflow.SKILL, Path("Icon.swift"), Path("Quick.xctestplan"), Path("Diffside.xctestplan"),
                     Path("Diffside.xcodeproj/project.xcproj"),
                     *(p.relative_to(ROOT) for p in workflow.trusted_files())):
            path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / path, path)
        for folder in ("Sources", "Shared", "MCP", "Packages/DiffsideCore/Sources",
                       "Packages/DiffsideCore/Tests", "Tests"):
            for path in (ROOT / folder).rglob("*.swift"):
                file = path.relative_to(ROOT)
                file.parent.mkdir(parents=True, exist_ok=True)
                file.touch()
        Path("docs").mkdir()
        for path in ("AGENTS.md", "docs/verification.md"):
            Path(path).write_text(" ".join("scripts/verify " + a for a in ("plan", "run", "report")))
        self.git("add", "AGENTS.md", "Icon.swift", "docs", ".agents", "scripts", "Tests", "Shared", "Sources",
                 "MCP", "Packages", "Diffside.xcodeproj", "Diffside.xctestplan", "Quick.xctestplan")
        self.git("commit", "-qm", "candidate")
        self.sha = self.git("rev-parse", "HEAD")

    def test_isolated_static_inspection_and_human_review(self):
        self.candidate()
        refs = self.git("show-ref")
        self.add()
        with self.assertRaises(Blocked):
            self.add()
        with reserve(STATE / "worker.lock"), self.assertRaises(Blocked):
            self.cli("queue", "tick")
        self.assertEqual(self.cli("queue", "tick"), 0)
        self.assertEqual(self.job()["status"], "review", self.job()["result"])
        self.assertFalse(list(STATE.glob("inspection-*")))
        self.assertEqual(self.git("show-ref"), refs)
        self.cli("queue", "review", "--issue", "16")
        self.assertEqual(self.job()["status"], "reviewed")

    def test_candidate_cannot_substitute_its_own_verifier(self):
        self.candidate()
        sentinel = Path.cwd() / "ran-candidate"
        Path("scripts/clt-sources.sh").write_text(f"touch '{sentinel}'\n")
        Path("Tests/check-docs.py").write_text(f"open({str(sentinel)!r},'w')\n")
        self.git("commit", "-qam", "replace checks")
        self.sha = self.git("rev-parse", "HEAD")
        self.add()
        self.assertEqual(self.cli("queue", "tick"), 2)
        self.assertIn("scripts/clt-sources.sh", self.job()["result"])
        self.assertFalse(sentinel.exists())

    def test_disable_and_symlink_are_gaps(self):
        self.candidate()
        plan = Path("Quick.xctestplan")
        contents = json.loads(plan.read_text())
        contents["testTargets"][0]["enabled"] = False
        plan.write_text(json.dumps(contents))
        with self.assertRaises(ValueError):
            workflow.obligations(Path.cwd())
        Path("Tests/unsafe").symlink_to("../AGENTS.md")
        self.git("add", "Tests/unsafe")
        self.git("commit", "-qm", "link")
        with self.assertRaises(subprocess.CalledProcessError):
            workflow.commit_objects(TOOL, self.git("rev-parse", "HEAD"))

    def test_consent_schedule_cancel_and_retry_limit(self):
        Path("issue.txt").write_text("Verify this now and post the results")
        self.cli("queue", "tick")
        self.assertIsNone(self.job())
        with self.assertRaises(Blocked):
            self.cli("queue", "add", "--issue", "16", "--commit", "main")
        self.candidate()
        self.add("--delay", "300")
        self.cli("queue", "tick")
        self.assertEqual(self.job()["attempts"], 0)
        self.cli("queue", "cancel", "--issue", "16")
        self.assertEqual(self.job()["status"], "canceled")
        self.add()
        with patch.object(dispatch, "checkout", side_effect=subprocess.TimeoutExpired("check", 30)):
            for status in ("queued", "blocked"):
                self.conn.execute("UPDATE jobs SET due=0")
                self.assertEqual(self.cli("queue", "tick"), 2)
                self.assertEqual(self.job()["status"], status)
        self.assertEqual(self.job()["attempts"], 2)

    def test_worker_stops_and_recovers_only_its_directory(self):
        self.candidate()
        self.add()
        with patch.object(dispatch, "checkout", side_effect=lambda *args: signal.raise_signal(signal.SIGTERM)):
            self.assertEqual(self.cli("queue", "tick"), 2)
        self.assertEqual(self.job()["status"], "canceled")
        name = "inspection-" + "0" * 32
        work = STATE / name
        work.mkdir()
        (work / ".diffside-owner").write_text(name)
        self.conn.execute("UPDATE jobs SET status='running',workspace=?", (name,))
        self.cli("queue", "tick")
        self.assertFalse(work.exists())
        self.assertEqual(self.job()["status"], "canceled")
        with self.assertRaises(Blocked):
            dispatch.cleanup("../other")


if __name__ == "__main__":
    unittest.main()
