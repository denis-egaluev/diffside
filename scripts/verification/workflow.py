"""Static verification, local dispatch and task handoffs. Entry points never run candidate code."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from runner import Blocked, entry, read_report

ROOT = Path(__file__).resolve().parents[2]
TOOLS = ROOT / "scripts/verification"
SKILL = Path(".agents/skills/diffside-verify/SKILL.md")
PLANS = {"Quick": {"DiffsideTests"}, "Diffside": {"DiffsideTests", "DiffsideWindowTests", "DiffsideUITests"}}


def trusted_files():
    return [ROOT / "scripts/verify", ROOT / "scripts/clt-sources.sh", ROOT / "Tests/check-docs.py",
            ROOT / "Packages/DiffsideCore/Sources/DiffsideCore/Git.swift",
            *sorted(p for p in TOOLS.iterdir() if p.suffix in (".swift", ".sh", ".py"))]


def fingerprint():
    digest = hashlib.sha256()
    for path in trusted_files():
        digest.update(str(path.relative_to(ROOT)).encode() + b"\0")
        digest.update(hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def obligations(root):
    for name, targets in PLANS.items():
        path = root / (name + ".xctestplan")
        plan = json.loads(path.read_bytes())
        entries = plan["testTargets"]
        if (len(entries) != len(targets) or {e["target"]["name"] for e in entries} != targets
                or any(e.get("enabled") is False or "selectedTests" in e or e.get("skippedTests") for e in entries)
                or not any(c.get("enabled", True) for c in plan["configurations"])):
            raise ValueError(f"Check enabled targets, filters and configurations in {path.name}")
    skill = (root / SKILL).read_text()
    if not skill.startswith("---\nname: diffside-verify\ndescription: ") or "\n---\n" not in skill[4:]:
        raise ValueError("Check diffside-verify discovery metadata")
    for path in ("AGENTS.md", "docs/verification.md", SKILL):
        text = (root / path).read_text()
        if any(f"scripts/verify {action}" not in text for action in ("plan", "run", "report")):
            raise ValueError(f"Update verification commands in {path}")


def commit_objects(verifier, commit, fds=()):
    if not re.fullmatch(r"[a-f0-9]{40}", commit):
        raise Blocked("Pin the complete local commit SHA")
    raw = subprocess.check_output([verifier, "_objects", commit], timeout=30, pass_fds=fds)
    path = json.loads(raw)
    if not os.path.isabs(path) or "\n" in path or "\r" in path:
        raise Blocked("Unsupported object database")
    return path


def checkout(verifier, commit, destination, fds=()):
    # Only the temporary index, files and HEAD are written. No worktree registration,
    # credentials, remotes, global attributes, templates, submodules or filter drivers.
    objects = commit_objects(verifier, commit, fds)
    env = {"PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
           "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "", "GIT_TERMINAL_PROMPT": "0"}
    def git(*args):
        subprocess.run(["/usr/bin/git", "-c", "core.hooksPath=/dev/null", *args], env=env,
                       cwd=destination, timeout=30, check=True, pass_fds=fds)
    git("init", "--template=", "-q", "-b", "inspection")
    (destination / ".git/objects/info/alternates").write_text(objects + "\n")
    git("checkout", "--detach", "--no-recurse-submodules", "-q", commit)


def audit(verifier, root, fds=()):
    # Absolute tool paths and isolated Python imports are deliberate. The working
    # directory supplies documents, JSON and source filenames only.
    def run(*argv, data=None):
        return subprocess.run(argv, cwd=root, input=data, capture_output=True, timeout=45,
                              check=True, pass_fds=fds).stdout
    obligations(root)
    run(sys.executable, "-I", "-B", ROOT / "Tests/check-docs.py")
    inventory = run("/bin/bash", TOOLS / "inventory.sh")
    run(verifier, "targets", data=inventory)
    changed = []
    for path in trusted_files():
        relative = path.relative_to(ROOT)
        candidate = root / relative
        if not candidate.is_file() or candidate.read_bytes() != path.read_bytes():
            changed.append(str(relative))
    return changed


def drift(verifier, commit):
    before = fingerprint()
    try:
        if commit:
            with tempfile.TemporaryDirectory(prefix="diffside-static-") as directory:
                root = Path(directory)
                checkout(verifier, commit, root)
                changed = audit(verifier, root)
        else:
            changed = audit(verifier, ROOT)
    except subprocess.CalledProcessError as error:
        print(repr((error.stderr or error.stdout or b"")[:2400]), file=sys.stderr)
        return 1
    if before != fingerprint():
        raise Blocked("Verifier changed during inspection")
    print("Static checks passed ·", commit or "local files", "· verifier", before[:12])
    if changed:
        print("Review changes to the verifier separately", json.dumps(changed))
        return 2
    return 0


def handoff(report):
    # Rebuild milestones from the local report on resume. Never trust a note as evidence.
    return {"source": report["source"], "toolchain": report["toolchain"], "started": report["started"],
            "status": report["status"], "checks": {r["id"]: r["status"] for r in report["checks"]},
            "needsRelease": report.get("needsRelease", False)}


def main(verifier, args):
    parser = argparse.ArgumentParser(prog="./scripts/verify", allow_abbrev=False)
    actions = parser.add_subparsers(dest="action", required=True)
    actions.add_parser("drift").add_argument("--commit")
    note = actions.add_parser("handoff")
    note.add_argument("--decision", action="append", required=True)
    note.add_argument("--risk", action="append", required=True)
    note.add_argument("--next", required=True)
    actions.add_parser("resume").add_argument("file", type=Path)
    import dispatch
    dispatch.configure(actions.add_parser("queue"))
    options = parser.parse_args(args)
    if options.action == "drift":
        return drift(verifier, options.commit)
    if options.action == "queue":
        return dispatch.main(verifier, options)
    record = handoff(read_report(verifier))
    if options.action == "handoff":
        result = dict(decisions=options.decision, risks=options.risk, next=options.next)
    else:
        saved = json.loads(options.file.read_bytes())
        result = {key: saved[key] for key in ("decisions", "risks", "next")}
        result["matches"] = saved["evidence"] == record and record["status"] not in ("stale", "running")
    print(json.dumps(dict(result, evidence=record), ensure_ascii=False, indent=2))
    return 0 if result.get("matches", True) else 2


if __name__ == "__main__":
    entry(main)
