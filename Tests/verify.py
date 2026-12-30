"""Black-box checks for the standalone verifier. Run with ./scripts/verify test."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

VERIFIER = sys.argv.pop(1)
PACKAGE = "Packages/DiffsideCore"
APP, HOST = "Diffside", "DiffsideHarness"
MCP, HELPER = "diffside-mcp", "diffside-test-mcp"
QUICK, WINDOWS = "DiffsideTests", "DiffsideWindowTests"


class Fixture(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(prefix="Diffside verify ")
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.env = {
            "PATH": "/usr/bin:/bin", "HOME": folder.name, "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "Test", "GIT_COMMITTER_NAME": "Test",
            "GIT_AUTHOR_EMAIL": "test@example.invalid", "GIT_COMMITTER_EMAIL": "test@example.invalid",
        }
        if "DEVELOPER_DIR" in os.environ:
            self.env["DEVELOPER_DIR"] = os.environ["DEVELOPER_DIR"]

    def write(self, name, data=""):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(data)

    def verify(self, *args, status=0, data=b""):
        run = subprocess.run([VERIFIER, *args, "--json"], cwd=self.root, env=self.env,
                             input=data, capture_output=True, timeout=15)
        self.assertEqual(run.returncode, status, (run.stdout, run.stderr))
        return json.loads(run.stdout) if run.stdout else run.stderr.decode()


class Guidance(Fixture):
    def test_local_anchors_and_stale_paths(self):
        check = Path(__file__).with_name("check-docs.py")
        self.write("AGENTS.md", "[Test plan](docs/test.md#run-tests)\n`Sources/Review/Old.swift`")
        self.write("docs/test.md", "## Run tests\n[Guide](../AGENTS.md)\n")
        self.write("Sources/Review/Old.swift")
        subprocess.run([sys.executable, "-I", check], cwd=self.root, capture_output=True, check=True)
        self.write("docs/test.md", "## Moved")
        (self.root / "Sources/Review/Old.swift").unlink()
        result = subprocess.run([sys.executable, "-I", check], cwd=self.root, capture_output=True, text=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn("docs/test.md#run-tests", result.stderr)
        self.assertIn("Sources/Review/Old.swift", result.stderr)


class Planner(Fixture):
    def git(self, *args):
        return subprocess.check_output(["/usr/bin/git", *args], cwd=self.root, env=self.env)

    def setUp(self):
        super().setUp()
        self.git("init", "-q", "-b", "main")
        self.write("README.md", "old")
        self.write("Sources/Review/Old.swift", "old")
        self.git("add", ".")
        self.git("commit", "-qm", "base")

    def snapshot(self):
        return {p.relative_to(self.root): p.read_bytes() for p in self.root.rglob("*")
                if p.is_file() and not p.is_symlink()}

    def test_all_layers_and_rename_are_read_only(self):
        self.git("switch", "-qc", "topic")
        (self.root / "Tests/Headless").mkdir(parents=True)
        self.git("mv", "Sources/Review/Old.swift", "Tests/Headless/Moved.swift")
        self.git("commit", "-qm", "rename")
        self.git("switch", "-q", "--detach")
        self.write("README.md", "staged")
        self.git("add", "README.md")
        self.write("README.md", "old")
        self.git("rm", "-q", "Tests/Headless/Moved.swift")
        names = ["MCP/-new file.swift", "MCP/Тест\tA\nB.swift", "MCP/$(touch touched).swift"]
        for name in names:
            self.write(name)
        self.write(".git/info/exclude", "ignored.swift\n")
        self.write("ignored.swift")
        self.write(".git/info/attributes", "*.md filter=sample\n")
        self.git("config", "filter.sample.clean", "touch touched && cat")
        self.git("config", "diff.external", "touch touched")
        self.git("config", "diff.autoRefreshIndex", "true")
        self.write(".git/watch", "#!/bin/sh\ntouch touched\n")
        (self.root / ".git/watch").chmod(0o755)
        self.git("config", "core.fsmonitor", ".git/watch")
        before = self.snapshot()
        plan = self.verify("plan", "--base", "main", "--risk", "ui")
        self.assertEqual(before, self.snapshot())
        self.assertEqual(plan["baseCommit"], plan["mergeBase"])
        self.assertCountEqual(plan["paths"]["branch"], ["Sources/Review/Old.swift", "Tests/Headless/Moved.swift"])
        self.assertCountEqual(plan["paths"]["staged"], ["README.md", "Tests/Headless/Moved.swift"])
        self.assertEqual(plan["paths"]["unstaged"], ["README.md"])
        self.assertCountEqual(plan["paths"]["untracked"], names)
        checks = [c["id"] for c in plan["checks"]]
        self.assertEqual(checks, ["docs", "targets", "quick", "mcp", "windows", "previews-ru", "visual", "scale", "release"])
        self.assertTrue(all(c["requires"] and c["effects"] and c["reasons"] for c in plan["checks"]))

    def test_resave_skipped_without_refreshing_index_or_losing_mode_changes(self):
        executable = "Sources/Review/Tab\tName.swift"
        self.write(executable, "example")
        self.git("add", executable)
        self.git("commit", "-qm", "example")
        self.write("replacement", "old")
        (self.root / "replacement").replace(self.root / "README.md")
        (self.root / executable).chmod(0o755)
        before = self.snapshot()
        plan = self.verify("plan", "--local")
        self.assertEqual(plan["paths"]["unstaged"], [executable])
        self.assertEqual(self.snapshot(), before)

    def test_missing_base_keeps_local_obligations_visible(self):
        self.write("MCP/Reader.swift")
        plan = self.verify("plan", status=2)
        self.assertIn("origin/main", plan["gaps"][0])
        self.assertIn("mcp", [c["id"] for c in plan["checks"]])
        self.assertNotIn("branch", plan["paths"])
        self.assertIn("Usage", self.verify("plan", "--base", "main", "--local", status=2))

    def test_local_scope_and_additive_risks(self):
        self.git("switch", "-qc", "docs")
        self.write("MCP/Reader.swift")
        self.git("add", ".")
        self.git("commit", "-qm", "helper")
        self.assertFalse(self.verify("plan", "--local")["checks"])
        self.write("README.md", "changed")
        self.assertEqual([c["id"] for c in self.verify("plan", "--local")["checks"]], ["docs"])
        plan = self.verify("plan", "--local", "--risk", "updates", "--risk", "scale", "--risk", "ui")
        ids = [c["id"] for c in plan["checks"]]
        self.assertEqual(len(ids), len(set(ids)))
        self.assertEqual(ids[-5:], ["scale", "homebrew", "clt", "updates", "release"])
        self.assertIn("docs", ids)
        self.assertNotIn("mcp", ids)

    def test_isolated_mcp_package(self):
        for name in ("Package.swift", "Package.resolved", "Adapter.swift", "run.sh", "compare.py"):
            self.write("Tests/SwiftMCP/" + name)
        plan = self.verify("plan", "--local")
        self.assertEqual([c["id"] for c in plan["checks"]], ["targets", "quick", "mcp", "release"])

    def test_unknown_path_is_a_gap(self):
        self.write("-mystery")
        self.assertIn("-mystery", self.verify("plan", "--local", status=2)["gaps"][0])

    def test_links_do_not_expand_scope(self):
        (self.root / "Sources/link.swift").symlink_to("../.git/config")
        plan = self.verify("plan", "--local", status=2)
        self.assertIn("Symbolic link", plan["gaps"][0])
        self.assertEqual(["Sources/link.swift"], plan["paths"]["untracked"])

    def test_test_runner_exercises_all_test_targets_without_visual_signoff(self):
        self.write("test.sh")
        plan = self.verify("plan", "--local")
        self.assertEqual([c["id"] for c in plan["checks"]],
                         ["targets", "verification", "quick", "windows", "previews-ru", "release"])
        self.write("Sources/App/Sidebar.swift")
        ids = [c["id"] for c in self.verify("plan", "--local")["checks"]]
        self.assertIn("visual", ids)
        self.assertEqual(ids.count("windows"), 1)

    def test_compares_from_common_ancestor(self):
        start = self.git("rev-parse", "HEAD").decode().strip()
        self.git("switch", "-qc", "upstream")
        self.write("Sources/Review/New.swift")
        self.git("add", ".")
        self.git("commit", "-qm", "upstream only")
        self.git("switch", "-q", "main")
        self.write("README.md", "updated")
        self.git("commit", "-qam", "branch docs")
        plan = self.verify("plan", "--base", "upstream")
        self.assertEqual(start, plan["mergeBase"])
        self.assertNotEqual(start, plan["baseCommit"])
        self.assertEqual(["README.md"], plan["paths"]["branch"])
        self.assertEqual(["docs"], [c["id"] for c in plan["checks"]])


class Targets(Fixture):
    def setUp(self):
        super().setUp()
        self.folders = {
            "Sources": [APP, HOST], "Shared": [APP, HOST, QUICK, MCP, HELPER], "MCP": [MCP, HELPER],
            "Tests/Harness": [HOST], "Tests/Windows": [WINDOWS],
            "Tests/Headless": [QUICK], f"{PACKAGE}/Tests/DiffsideReviewTests": [QUICK],
        }
        self.files = []
        self.clt = []
        for folder, targets in self.folders.items():
            path = f"{folder}/nested/Example.swift"
            self.write(path)
            self.files.append({"kind": "folder", "path": folder, "target-membership": targets})
            self.clt.extend((t, path) for t in targets if t in (APP, MCP))
        for module in ("DiffsideCore", "DiffsideReview"):
            path = f"{PACKAGE}/Sources/{module}/One.swift"
            self.write(path)
            self.clt.append((module, path))
        for path, targets in [("Tests/Fixtures.swift", [QUICK, WINDOWS]),
                              ("Tests/ReviewClient.swift", [QUICK, HOST]),
                              ("Icon.swift", []), ("Tests/ImageFixture.swift", []), ("Tests/AppcastProbe.swift", [])]:
            self.write(path)
            self.files.append({"path": path, "target-membership": [t + "/compile-sources" for t in targets]})
        self.sources = self.files[0]
        self.sources["membership-exceptions"] = [{"target": QUICK, "inclusions": ["nested/Example.swift"]}]
        self.targets = [{"name": t, "build-phases": ["compile-sources"]} for t in (APP, HOST, MCP, HELPER, QUICK, WINDOWS)]
        for t, dependency in zip(self.targets[:2], [MCP, HELPER]):
            t["dependencies"] = [dependency]
            self.files.append({
                "path": f"<PRODUCTS>/{dependency}",
                "target-membership": [{"build-phase": t["name"] + "/copy/Embed MCP server"}],
            })
        for t in self.targets[2:4]:
            t["package-product-members"] = [{"product-name": "DiffsideCore"}]

    def check(self, status):
        self.write("Diffside.xcodeproj/project.xcproj", json.dumps({"files": self.files, "targets": self.targets}))
        data = b"".join(f"{target}\0{path}\0".encode() for target, path in self.clt)
        return self.verify("targets", status=status, data=data)

    def test_synchronized_folders_and_standalone_fixtures(self):
        self.assertFalse(self.check(0)["issues"])

    def test_missing_duplicate_unintended_and_clt(self):
        self.sources["membership-exceptions"].append({"target": HOST, "exclusions": ["nested/Example.swift"]})
        self.folders["MCP"].remove(HELPER)
        self.folders["Shared"].append(APP)
        self.folders["Tests/Harness"].append(APP)
        self.clt.remove((MCP, "Shared/nested/Example.swift"))
        self.clt.append((APP, "Tests/ImageFixture.swift"))
        issues = self.check(1)["issues"]
        for path, target, message in [
            ("Sources", HOST, "missing"), ("MCP", HELPER, "missing"), ("Shared", APP, "duplicate"),
            ("Tests/Harness", APP, "unintended"), ("Shared", MCP, "missing"),
            ("Tests/ImageFixture.swift", APP, "unintended"),
        ]:
            self.assertTrue(any(path in i and target in i and message in i for i in issues), issues)
        self.assertEqual(len(issues), 6)

    def test_stale_inclusion_and_cross_target_dependency(self):
        self.sources["membership-exceptions"][0]["inclusions"].append("missing.swift")
        self.targets[0]["dependencies"] = [HELPER]
        self.files[-1]["target-membership"][0]["build-phase"] = APP + "/copy/Embed MCP server"
        issues = self.check(1)["issues"]
        self.assertTrue(any("stale" in i and "missing.swift" in i for i in issues))
        self.assertTrue(any("dependency" in i and MCP in i for i in issues))
        self.assertTrue(any("unintended" in i and HELPER in i for i in issues))

    def test_unclassified_test_source(self):
        self.write("Tests/Orphan.swift")
        self.assertIn("Tests/Orphan.swift", self.check(2))

    def test_unsupported_layout_and_symlinks(self):
        self.sources["path"] = "../outside"
        self.assertIn("Unsafe", self.check(2))
        self.sources["path"] = "Sources"
        self.targets[0]["build-settings"] = {"EXCLUDED_SOURCE_FILE_NAMES[config=Debug]": "*.swift"}
        self.assertIn("Unsupported", self.check(2))
        del self.targets[0]["build-settings"]
        (self.root / "Sources/link").symlink_to(self.root / "Tests")
        self.assertIn("link", self.check(2))


if __name__ == "__main__":
    unittest.main()
