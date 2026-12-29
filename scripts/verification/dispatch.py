"""Opt-in local queue for static inspection only. No issue body, network or agent."""
import json
import os
from pathlib import Path
import re
import shutil
import signal
import sqlite3
import subprocess
import time
import uuid

from runner import Blocked, STATE, reserve, state_directory
from workflow import audit, checkout, commit_objects, fingerprint


def configure(parser):
    commands = parser.add_subparsers(dest="operation", required=True)
    add = commands.add_parser("add")
    add.add_argument("--commit", required=True)
    add.add_argument("--delay", type=int, default=0, help="Seconds until eligible")
    for cmd in (add, commands.add_parser("cancel"), commands.add_parser("review")):
        cmd.add_argument("--issue", type=int, required=True)
    commands.add_parser("list")
    commands.add_parser("tick")


def database():
    state_directory(True)
    db = STATE / "queue.sqlite3"
    if db.is_symlink() or (db.exists() and (not db.is_file() or db.stat().st_nlink != 1)):
        raise Blocked("Invalid queue database")
    conn = sqlite3.connect(db, isolation_level=None)
    conn.row_factory = sqlite3.Row
    conn.execute("""CREATE TABLE IF NOT EXISTS jobs (
        issue INTEGER PRIMARY KEY, sha TEXT, owner INTEGER, verifier TEXT, due INTEGER,
        status TEXT, attempts INTEGER DEFAULT 0, workspace TEXT, result TEXT)""")
    return conn


def cleanup(name):
    if not name or not re.fullmatch("inspection-[a-f0-9]{32}", name):
        raise Blocked("Invalid job workspace")
    path = STATE / name
    if not path.exists():
        return
    marker = path / ".diffside-owner"
    if path.is_symlink() or marker.is_symlink() or not marker.is_file() or marker.read_text() != name:
        raise Blocked("Cannot confirm ownership of interrupted workspace")
    shutil.rmtree(path)


def settle(conn, issue, status, result):
    # A cancellation arriving between the last check and commit wins.
    conn.execute("""UPDATE jobs SET status = CASE WHEN status='stopping' THEN 'canceled' ELSE ? END,
                 result=?, workspace=NULL WHERE issue=?""", (status, result, issue))


def tick(conn, verifier, lock):
    # The worker lock survives in child processes. Only a subsequent owner may
    # reconcile a hard stop, and only its recorded private directory is eligible.
    uid = os.getuid()
    for old in conn.execute("SELECT * FROM jobs WHERE status IN ('running','stopping') AND owner=?", (uid,)):
        cleanup(old["workspace"])
        settle(conn, old["issue"], "canceled", "Interrupted before review")
    name = "inspection-" + uuid.uuid4().hex
    row = conn.execute("""UPDATE jobs SET status='running', attempts=attempts+1, workspace=?
        WHERE issue=(SELECT issue FROM jobs WHERE status='queued' AND owner=? AND due<=?
        AND attempts<2 ORDER BY due, issue LIMIT 1) RETURNING *""", (name, uid, int(time.time()))).fetchone()
    if not row:
        print("No eligible tasks")
        return 0
    issue = row["issue"]
    parent = STATE / name
    stopped = False

    def stop(signum, frame):
        nonlocal stopped
        stopped = True

    def canceled():
        return stopped or conn.execute("SELECT status FROM jobs WHERE issue=?", (issue,)).fetchone()[0] == "stopping"

    signals = {sig: signal.signal(sig, stop) for sig in (signal.SIGINT, signal.SIGHUP, signal.SIGTERM)}
    status, result = "review", "Static checks passed"
    try:
        if fingerprint() != row["verifier"]:
            raise Blocked("Trusted verifier changed. Review eligibility again.")
        parent.mkdir(mode=0o700)
        (parent / ".diffside-owner").write_text(name)
        work = parent / "tree"
        work.mkdir()
        if not canceled():
            checkout(verifier, row["sha"], work, (lock,))
        if not canceled():
            changed = audit(verifier, work, (lock,))
            if changed:
                status, result = "blocked", "Review verifier changes " + json.dumps(changed)
            if fingerprint() != row["verifier"]:
                raise Blocked("Verifier changed during inspection")
    except subprocess.TimeoutExpired:
        status = "queued" if row["attempts"] < 2 else "blocked"
        result = "Timeout"
        conn.execute("UPDATE jobs SET due=? WHERE issue=?", (int(time.time()) + 60, issue))
    except subprocess.CalledProcessError as error:
        detail = (error.stderr or error.stdout or b"Check unavailable").decode(errors="replace")[:400]
        status, result = "blocked", "Static inspection failed. " + detail
    except (Blocked, OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError) as error:
        status, result = "blocked", str(error)[:400]
    finally:
        if canceled():
            status, result = "canceled", "Canceled by owner"
        cleanup(name)
        settle(conn, issue, status, result)
        for sig, previous in signals.items():
            signal.signal(sig, previous)
    final = conn.execute("SELECT status, result FROM jobs WHERE issue=?", (issue,)).fetchone()
    print(json.dumps(dict(final)))
    return 0 if final["status"] == "review" else 2


def main(verifier, options):
    issue = getattr(options, "issue", 1)
    if not 0 < issue < 2**31:
        raise Blocked("Use a positive local issue number")
    conn = database()
    try:
        op = options.operation
        uid = os.getuid()
        if op == "tick":
            with reserve(STATE / "worker.lock") as lock:
                return tick(conn, verifier, lock)
        if op == "add":
            if not 0 <= options.delay <= 604800:
                raise Blocked("Use a delay of zero to seven days")
            commit_objects(verifier, options.commit)
            changed = conn.execute("""INSERT INTO jobs(issue, sha, owner, verifier, due, status)
                VALUES(?,?,?,?,?,'queued') ON CONFLICT(issue) DO UPDATE SET sha=excluded.sha,
                verifier=excluded.verifier, due=excluded.due, status='queued', attempts=0, result=NULL
                WHERE jobs.owner=excluded.owner AND jobs.status IN ('canceled','reviewed','blocked')""",
                                   (issue, options.commit, uid, fingerprint(), int(time.time()) + options.delay))
            if not changed.rowcount:
                raise Blocked("Already queued or awaiting review")
        if op in ("cancel", "review"):
            if op == "cancel":
                query = """UPDATE jobs SET status=CASE WHEN status='running' THEN 'stopping' ELSE 'canceled' END
                           WHERE issue=? AND owner=? AND status IN ('queued','running')"""
            else:
                query = "UPDATE jobs SET status='reviewed' WHERE issue=? AND owner=? AND status='review'"
            if not conn.execute(query, (issue, uid)).rowcount:
                raise Blocked("Job is not eligible for this transition")
        print(json.dumps([dict(r) for r in conn.execute("SELECT * FROM jobs WHERE owner=? ORDER BY due", (uid,))],
                         indent=2))
        return 0
    finally:
        conn.close()
