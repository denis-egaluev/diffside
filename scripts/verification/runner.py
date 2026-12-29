"""Run a fresh Swift plan and inspect the most recent local verification."""
import argparse
import contextlib
import fcntl
import json
import os
from pathlib import Path
import platform
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parent))
from evidence import SUITES, screenshots, scale_metrics, inspect_tests

STATE = Path(".build/verification")
LATEST = STATE / "latest.json"
RESTORE = STATE / "needs-release"
# The desktop is shared even between unrelated checkouts with different TMPDIRs.
DESKTOP = Path(f"/private/tmp/diffside-verify-{os.getuid()}.lock")
WINDOWED = {"windows", "previews-ru", "ui", "scale"}
REPLACES_APP = {"scale", "clt", "updates"}
FORMAT = 1


class Blocked(Exception):
    pass


@contextlib.contextmanager
def reserve(path):
    fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1:
            raise Blocked("Unsafe verification lock")
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Blocked("Desktop busy" if path == DESKTOP else "Checkout busy")
        yield fd
    finally:
        # Children inherit the descriptor. A killed parent cannot release a live build's lock.
        os.close(fd)


def state_directory(create):
    for directory in (STATE.parent, STATE):
        if create:
            directory.mkdir(mode=0o700, exist_ok=True)
        if directory.is_symlink():
            raise Blocked("Refusing to use a linked verification directory")
        if not directory.is_dir():
            raise Blocked("No verification report. Run ./scripts/verify run first.")
    if STATE.stat().st_uid != os.getuid() or STATE.stat().st_mode & 0o077:
        raise Blocked("Use a private .build/verification directory owned by this user")
    if RESTORE.is_symlink() or LATEST.is_symlink():
        raise Blocked("Refusing to use linked verification state")


def save(report):
    with tempfile.NamedTemporaryFile(mode="w", dir=STATE, delete=False) as out:
        json.dump(report, out, sort_keys=True, indent=2)
        out.write("\n")
    os.replace(out.name, LATEST)


def artifacts():
    # Keep only three tool-owned runs. Leave unrelated directories alone.
    old = []
    for path in STATE.glob("run-*"):
        marker = path / ".diffside-run"
        if (len(path.name) == 36 and all(c in "0123456789abcdef" for c in path.name[4:])
                and not path.is_symlink() and path.is_dir() and not marker.is_symlink()
                and marker.is_file() and marker.read_text() == path.name):
            old.append(path)
    for path in sorted(old, key=lambda p: p.stat().st_mtime, reverse=True)[2:]:
        shutil.rmtree(path)
    directory = STATE / ("run-" + uuid.uuid4().hex)
    directory.mkdir(mode=0o700)
    (directory / ".diffside-run").write_text(directory.name)
    return directory


def toolchain():
    def version(*command):
        result = subprocess.run(command, capture_output=True, timeout=30, text=True)
        return result.stdout.strip() if result.returncode == 0 and result.stdout.strip() else "unavailable"
    return {"macOS": platform.mac_ver()[0], "arch": platform.machine(),
            "xcode": version("xcodebuild", "-version"), "swift": version("swiftc", "--version")}


def scope(base, risks):
    args = ["--local"] if base is None else ["--base", base]
    for risk in risks:
        args += ["--risk", risk]
    return args


def snapshot(verifier, args):
    raw = subprocess.check_output([verifier, "_snapshot", *args], timeout=60)
    snap = json.loads(raw)
    plan = snap.pop("plan")
    for key in ("base", "baseCommit", "mergeBase", "head"):
        snap[key] = plan.get(key)
    return snap, plan


def current(verifier, report):
    source = report["source"]
    args = scope(source["base"], report["risks"])
    try:
        return snapshot(verifier, args)[0] == source
    except (OSError, ValueError, subprocess.SubprocessError):
        return False


def stale(report):
    report["status"] = "stale"
    for row in report["checks"]:
        if row["status"] == "passed":
            row["status"] = "stale"


def read_report(verifier):
    state_directory(False)
    if LATEST.is_symlink() or not LATEST.is_file():
        raise Blocked("No verification report. Run ./scripts/verify run first.")
    report = json.loads(LATEST.read_bytes())
    if report["format"] != FORMAT:
        raise Blocked("Unsupported report version. Run verification again.")
    if report["status"] == "running":
        try:
            with reserve(STATE / "checkout.lock"):
                report["status"] = "canceled"
                for row in report["checks"]:
                    if row["status"] == "running":
                        row.update(status="canceled", detail="Interrupted before completion")
        except Blocked:
            return report
    if not current(verifier, report) or report["toolchain"] != toolchain():
        stale(report)
    report["needsRelease"] = RESTORE.exists()
    if report["needsRelease"] and report["status"] == "passed":
        report["status"] = "blocked"
    return report


def commands(check, verifier, args):
    # Only use fixed argument vectors. Plan display text and saved reports are data.
    simple = {
        "docs": [["./scripts/verify", "docs"], [verifier, "_whitespace", *args]],
        "ci": [["actionlint"]],
        "targets": [["./scripts/verify", "targets"]],
        "verification": [["./scripts/verify", "test"]],
        "quick": [["./test.sh"]],
        "windows": [["./test.sh", "windows-en"]],
        "previews-ru": [["./test.sh", "previews-ru"]],
        "ui": [["./test.sh", "ui"]],
        "scale": [["./Tests/scale.sh"]],
        "homebrew": [["./Tests/homebrew.sh"]],
        "clt": [["./build.sh"], ["./Tests/installation.sh"]],
        "updates": [["./build.sh", "universal"], ["./Tests/installation.sh"], ["./Tests/updates.sh"]],
        "release": [["./build.sh"]],
        "localization": [
            ["xcodebuild", "-quiet", "build-for-testing", "-project", "Diffside.xcodeproj",
             "-scheme", "DiffsideHarness", "-testPlan", "Diffside", "-destination",
             "platform=macOS,arch=" + platform.machine(), "-derivedDataPath", str(Path.cwd() / ".build/Xcode"),
             "SWIFT_EMIT_LOC_STRINGS=YES", "DIFFSIDE_UPDATES=DIFFSIDE_SPARKLE"],
            [sys.executable, "-I", "Tests/check-localizations.py"],
        ],
    }
    return simple[check]


def terminate(process):
    # Each step owns a new process group. Never signal unrelated apps or a user's Xcode.
    with contextlib.suppress(ProcessLookupError):
        os.killpg(process.pid, signal.SIGTERM)
    try:
        process.wait(timeout=2)
    except subprocess.TimeoutExpired:
        pass
    with contextlib.suppress(ProcessLookupError):
        os.killpg(process.pid, signal.SIGKILL)
    process.wait()


class Run:
    def __init__(self, verifier, options):
        self.verifier = verifier
        self.options = options
        self.args = scope(options.base, options.risk)
        self.canceled = False
        self.locks = []

    def cancel(self, signum, frame):
        self.canceled = True

    def execute(self, row, directory):
        check = row["id"]
        if check == "visual":
            raise Blocked("Manual check required. Inspect both languages, focus and clipping.")
        if check == "mcp":
            quick = self.quick
            if quick.get("status") != "passed":
                raise Blocked("Quick did not establish protocol coverage")
            missing = [key for key, value in quick["clients"].items() if value != "Passed"]
            if missing:
                raise Blocked("Client coverage missing for " + ", ".join(missing))
            row.update(status="passed", detail="Protocol and client tests in Quick. Review docs/mcp.md separately.")
            return

        env = os.environ.copy()
        env.pop("DIFFSIDE_CLT_ONLY", None)
        env.pop("DIFFSIDE_RESULT_BUNDLE", None)
        if check == "clt":
            env["DIFFSIDE_CLT_ONLY"] = "1"
        if check in SUITES:
            bundle = directory / (check + ".xcresult")
            env["DIFFSIDE_RESULT_BUNDLE"] = str(bundle.absolute())
            row["bundlePath"] = str(bundle)
        log = directory / (check + ".log")
        row["log"] = str(log)
        if check in REPLACES_APP and not RESTORE.exists():
            RESTORE.touch(exist_ok=False)
        deadline = time.monotonic() + self.options.timeout
        with log.open("xb") as out:
            for argv in commands(check, self.verifier, self.args):
                restoring = check == "release" and RESTORE.exists()
                if self.canceled and not restoring:
                    row.update(status="canceled", detail="Interrupted")
                    return
                process = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT,
                                           env=env, start_new_session=True, pass_fds=self.locks)
                while process.poll() is None:
                    if self.canceled and not restoring:
                        terminate(process)
                        row.update(status="canceled", detail="Interrupted")
                        return
                    if time.monotonic() >= deadline:
                        terminate(process)
                        row.update(status="failed", detail="Check timed out")
                        return
                    with contextlib.suppress(subprocess.TimeoutExpired):
                        process.wait(timeout=0.2)
                row["exitCode"] = process.returncode
                if process.returncode:
                    row.update(status="failed", detail=f"Command exited {process.returncode}")
                    return
            if check in SUITES:
                if not bundle.is_dir() or bundle.is_symlink():
                    row.update(status="failed", detail="Missing fresh Xcode result bundle")
                    return
                tree = subprocess.check_output(
                    ["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", bundle],
                    stderr=out, timeout=max(0.1, min(60, deadline - time.monotonic())))
                row.update(inspect_tests(check, json.loads(tree)))
                if check in ("windows", "previews-ru") and row["status"] == "passed":
                    language = "en" if check == "windows" else "ru"
                    dest = directory / language
                    subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", bundle,
                                    "--output-path", dest, "--filter", "labels-*.png"],
                                   stdout=out, stderr=out, check=True,
                                   timeout=max(0.1, min(60, deadline - time.monotonic())))
                    row["screenshots"] = screenshots(dest, language)
            else:
                row["status"] = "passed"
                if check == "scale":
                    row["metrics"] = scale_metrics(log.read_text())
        if check == "release":
            RESTORE.unlink(missing_ok=True)

    def perform(self, checkout):
        source, plan = snapshot(self.verifier, self.args)
        rows = [{"id": c["id"], "status": "skipped", "reasons": c["reasons"]} for c in plan["checks"]]
        self.quick = next((r for r in rows if r["id"] == "quick"), {})
        if RESTORE.exists() and not any(r["id"] == "release" for r in rows):
            rows.append({"id": "release", "status": "skipped", "reasons": ["Interrupted build recovery"]})
        report = {"format": FORMAT, "started": int(time.time()), "source": source, "toolchain": toolchain(),
                  "risks": self.options.risk, "status": "running", "checks": rows, "gaps": plan["gaps"]}
        if plan["gaps"] or not rows:
            report.update(status="blocked" if plan["gaps"] else "skipped", needsRelease=RESTORE.exists())
            save(report)
            return report

        self.locks = [checkout]
        directory = artifacts()
        save(report)
        with contextlib.ExitStack() as stack:
            for row in rows:
                check = row["id"]
                if check not in WINDOWED and len(self.locks) > 1:
                    stack.close()
                    self.locks.pop()
                if self.canceled and not (check == "release" and RESTORE.exists()):
                    continue
                if not current(self.verifier, report):
                    stale(report)
                    break
                row["status"] = "running"
                save(report)
                if not self.options.json:
                    print(f"Running {check}", file=sys.stderr, flush=True)
                start = time.monotonic()
                try:
                    if report["toolchain"]["xcode"] == "unavailable" and check in (
                        *SUITES, "localization", "scale", "updates", "release"
                    ):
                        raise Blocked("Xcode is unavailable. Check the selected developer directory.")
                    if check in WINDOWED:
                        if self.options.headless or subprocess.run([self.verifier, "_desktop"], timeout=10).returncode:
                            raise Blocked("Requires an unlocked graphical session and exclusive focus")
                        if len(self.locks) == 1:
                            self.locks.append(stack.enter_context(reserve(DESKTOP)))
                    self.execute(row, directory)
                except (Blocked, FileNotFoundError, PermissionError) as error:
                    row.update(status="blocked", detail=str(error))
                except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
                    row.update(status="failed", detail=f"Check or evidence error ({type(error).__name__})")
                row["seconds"] = round(time.monotonic() - start, 3)
                save(report)
                if not current(self.verifier, report):
                    stale(report)
                    break

        statuses = {row["status"] for row in rows}
        if report["status"] == "stale" or report["toolchain"] != toolchain() or not current(self.verifier, report):
            stale(report)
        elif self.canceled:
            report["status"] = "canceled"
        elif "failed" in statuses:
            report["status"] = "failed"
        elif statuses != {"passed"} or RESTORE.exists():
            report["status"] = "blocked"
        else:
            report["status"] = "passed"
        report.update(finished=int(time.time()), needsRelease=RESTORE.exists())
        save(report)
        return report


def show(report, machine):
    if machine:
        print(json.dumps(report, indent=2, sort_keys=True))
    else:
        source = report["source"]
        base = source["baseCommit"]
        scope_name = f'base {base[:12]}' if base else ("local only" if source["base"] is None else "unknown base")
        print(f'Verification {report["status"]} · {scope_name} · HEAD {source["head"][:12]} · inputs {source["content"][:12]}')
        print(f'{report["toolchain"]["xcode"].splitlines()[0]} · macOS {report["toolchain"]["macOS"]} · {report["toolchain"]["arch"]}')
        for gap in report["gaps"]:
            print("  " + gap)
        for row in report["checks"]:
            detail = row.get("detail", "")
            if "passedTests" in row:
                detail += f' · {row["passedTests"]} passed, {row["skippedTests"]} skipped'
            missing = row.get("missingSuites", []) + row.get("missingProtocolTests", []) + row.get("missingTests", [])
            if missing:
                detail += " · missing " + ", ".join(missing)
            for name, result in row.get("clients", {}).items():
                detail += f" · {name} {result}"
            if "screenshots" in row:
                detail += " · " + str(Path(row["screenshots"]["Preview"]).parent)
            if "metrics" in row:
                stats = row["metrics"]
                detail += (f' · p95 {stats["p95Ms"]} ms · {stats["blankPreviews"]} blank previews'
                           f' · peak RSS {stats["peakMiB"]} MiB')
            if row["status"] != "passed" and "log" in row:
                detail += " · " + row["log"]
            duration = f'{row["seconds"]:.1f}s' if "seconds" in row else ""
            print(f'  {row["status"]:8} {row["id"]} {duration} {detail}'.rstrip())
        if report.get("needsRelease"):
            print("  Release restoration pending. Review the checkout and rerun verification.")
    return {"passed": 0, "failed": 1, "canceled": 130}.get(report["status"], 2)


def main(verifier, argv):
    parser = argparse.ArgumentParser(prog="./scripts/verify", allow_abbrev=False)
    sub = parser.add_subparsers(dest="action", required=True)
    run = sub.add_parser("run", allow_abbrev=False)
    group = run.add_mutually_exclusive_group()
    group.add_argument("--base", default="origin/main")
    group.add_argument("--local", dest="base", action="store_const", const=None)
    run.add_argument("--risk", action="append", default=[])
    run.add_argument("--timeout", type=int, default=1200, help="Seconds per check")
    run.add_argument("--headless", action="store_true", help="Mark graphical checks as blocked")
    run.add_argument("--json", action="store_true")
    sub.add_parser("report", allow_abbrev=False).add_argument("--json", action="store_true")
    options = parser.parse_args(argv)
    if options.action == "report":
        return show(read_report(verifier), options.json)
    if options.timeout <= 0:
        parser.error("--timeout must be positive")
    state_directory(True)
    with reserve(STATE / "checkout.lock") as checkout:
        job = Run(verifier, options)
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(sig, job.cancel)
        return show(job.perform(checkout), options.json)


def entry(command):
    try:
        with tempfile.TemporaryDirectory(prefix="diffside-verify-") as directory:
            verifier = os.path.join(directory, "verify")
            subprocess.run(["/bin/bash", "scripts/verification/compile.sh", verifier], check=True)
            sys.exit(command(verifier, sys.argv[1:]))
    except (Blocked, OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
        print(f"verify: {error}", file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    entry(main)
