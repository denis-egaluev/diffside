"""Compare two trusted, test-only Diffside MCP helpers over stdio."""
import argparse
from contextlib import closing
from datetime import datetime
import difflib
import json
from pathlib import Path
import select
import sqlite3
import subprocess
import tempfile
import time
from uuid import UUID

VERSIONS = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")
TOOLS = {"create_thread", "open_diff", "list_threads", "watch_threads", "list_reviews", "get_review", "reply"}


def require(condition, message):
    if not condition:
        raise AssertionError(message)


def acknowledge(database, process):
    # The test helper runs /usr/bin/true. Stand in for the app consuming its one queued request.
    with closing(sqlite3.connect(database, isolation_level=None)) as db:
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            if db.execute("SELECT id FROM navigation").fetchone():
                # Once the queue entry exists, both servers must handle a ping before
                # open_diff can finish. pendingWindow separately tests arrival order.
                process.stdin.write('{"jsonrpc":"2.0","id":0,"method":"ping"}\n')
                process.stdin.flush()
                require(select.select([process.stdout], [], [], 3)[0], "Ping timed out")
                ping = json.loads(process.stdout.readline())
                require(ping == {"jsonrpc": "2.0", "id": 0, "result": {}}, ping)
                require(db.execute("DELETE FROM navigation").rowcount == 1, "Unexpected queue")
                return
            time.sleep(0.01)
    raise TimeoutError("open_diff did not enqueue a navigation request")


def canonical(transcript):
    # Preserve references between calls while ignoring generated UUIDs and wall-clock time.
    ids = {}

    def normalize(obj):
        for key, value in obj.items():
            if key in ("date", "updated"):
                datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ")
                obj[key] = "<timestamp>"
            if key in ("id", "review_id", "thread_id", "after_message_id") and isinstance(value, str):
                UUID(value)
                obj[key] = ids.setdefault(value, f"uuid-{len(ids)}")
        return obj

    encoded = json.dumps(transcript, sort_keys=True)
    return json.dumps(json.loads(encoded, object_hook=normalize), indent=2, ensure_ascii=False).splitlines()


def exercise(process, database, tree, version, sdk):
    transcript = []

    def request(method, params, *, notification=False, opening=False):
        packet = {"jsonrpc": "2.0", "method": method, "params": params}
        if not notification:
            packet["id"] = len(transcript) + 1
        process.stdin.write(json.dumps(packet) + "\n")
        process.stdin.flush()
        if notification:
            return
        if opening:
            acknowledge(database, process)
        require(select.select([process.stdout], [], [], 10)[0], f"Timeout for {packet}")
        reply = json.loads(process.stdout.readline())
        require(reply.get("jsonrpc") == "2.0" and reply.get("id") == packet["id"], (packet, reply))
        transcript.append((packet, reply))
        return reply

    def call(name, arguments, error=False):
        response = request("tools/call", {"name": name, "arguments": arguments},
                           opening=name == "open_diff" and not error)
        result = response["result"]
        require(result.get("isError") is error, (name, result))
        content, = result["content"]
        require(content["type"] == "text" and content["text"], content)
        if not error:
            content["text"] = json.loads(content["text"])
            return content["text"]

    # Exercise the minimal initialize used by ReviewClient on the fallback path.
    params = {"protocolVersion": version}
    if version in VERSIONS:
        params.update(capabilities={}, clientInfo={"name": "codex-mcp-client", "version": "1"})
    client = "Codex" if "clientInfo" in params else None
    hello = request("initialize", params)["result"]
    expected = version if version in VERSIONS else VERSIONS[0]
    require(hello["protocolVersion"] == expected, hello)
    for name in ("tools", "resources"):
        flags = hello["capabilities"][name]
        if sdk:
            require("listChanged" not in flags, flags)
            flags["listChanged"] = False
        else:
            require(flags["listChanged"] is False, flags)
    request("notifications/initialized", {}, notification=True)
    tools = request("tools/list", {})["result"]["tools"]
    require(len(tools) == 7 and {t["name"] for t in tools} == TOOLS, tools)

    target = dict(worktree=tree, base="main", path="Пример файла.swift", start_line=2, line=3)
    thread = call("create_thread", dict(target, body="Проверить строки", agent_name=" Atlas "))
    message, = thread["messages"]
    require(message.get("client_name") == client and message["agent_name"] == "Atlas", message)
    call("open_diff", target)
    reply = {key: thread[key] for key in ("review_id", "thread_id", "after_message_id")}
    answer = call("reply", dict(reply, body="Checked"))
    require(answer.get("client_name") == client and "agent_name" not in answer, answer)
    call("reply", dict(reply, body="Stale"), error=True)
    call("list_threads", dict(worktree=tree, branch="topic", offset=0))
    call("watch_threads", dict(worktree=tree, branch="topic", cursor=0, wait_seconds=0))
    call("list_reviews", dict(worktree=tree, wait_seconds=0))
    call("get_review", dict(review_id=thread["review_id"], include_resolved=True, offset=0))

    call("create_thread", dict(target, body="Bad line", line=True), error=True)
    call("open_diff", dict(worktree="relative"), error=True)
    call("list_threads", dict(worktree=tree, offset=-1), error=True)
    call("watch_threads", dict(worktree=tree, cursor=False), error=True)
    call("list_reviews", dict(worktree=tree, wait_seconds=46), error=True)
    call("get_review", dict(review_id=thread["review_id"], include_resolved=1), error=True)
    unknown = request("tools/call", {"name": "missing", "arguments": {}})["error"]
    require(unknown == {"code": -32602, "message": "Unknown tool"}, unknown)
    error = request("missing/method", {})["error"]
    if sdk:
        detail = "Unknown method: missing/method"
        require(error.pop("data") == {"detail": detail}, error)
        require(error["message"] == f"Method not found: {detail}", error)
        error["message"] = "Method not found"
    require(error == {"code": -32601, "message": "Method not found"}, error)
    # A second initialize on one connection is accepted only by the current server.
    repeated = request("initialize", {"protocolVersion": VERSIONS[0], "capabilities": {},
                                      "clientInfo": {"name": "claude-code", "version": "2"}})
    if sdk:
        require(repeated["error"]["code"] == -32600, repeated)
    else:
        require(repeated["result"]["protocolVersion"] == VERSIONS[0], repeated)
    return canonical(transcript[:-1])


def run(executable, root, name, version):
    database = root / f"{name}-{version}.sqlite3"
    env = {"DIFFSIDE_TEST_DB": str(database), "DIFFSIDE_TEST_QUEUE_ONLY": "1"}
    with subprocess.Popen([executable], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          text=True, encoding="utf-8", env=env) as process:
        try:
            result = exercise(process, database, str(root / "comments"), version, sdk=name == "prototype")
            process.stdin.close()
            require(process.wait(timeout=5) == 0, f"{executable} exited with {process.returncode}")
            require(not process.stdout.read(), "Unexpected output after the final response")
            return result
        finally:
            if process.poll() is None:
                process.kill()


def closed_input(executable, root):
    # Use the tools/list probe from Tests/installation.sh. Record losses without
    # requiring a particular failure rate from the SDK's concurrent request loop.
    env = {"DIFFSIDE_TEST_DB": str(root / "closed.sqlite3")}
    replies = 0
    for _ in range(10):
        run = subprocess.run([executable], input=b'{"jsonrpc":"2.0","id":1,"method":"tools/list"}\n',
                             stdout=subprocess.PIPE, env=env, check=True, timeout=5)
        if run.stdout:
            response = json.loads(run.stdout)
            require(response["id"] == 1 and len(response["result"]["tools"]) == 7, response)
            replies += 1
    print(f"{executable.name}: {replies}/10 replies with immediate EOF")
    return replies


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("prototype", type=Path)
    args = parser.parse_args()
    for executable in (args.baseline, args.prototype):
        binary = executable.read_bytes()
        require(b"DIFFSIDE_TEST_DB" in binary and b"DIFFSIDE_TEST_QUEUE_ONLY" in binary,
                f"Expected an isolated test helper at {executable}")
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder).resolve()
        fixtures = Path(__file__).resolve().parents[1] / "fixtures.sh"
        subprocess.run(["/bin/bash", fixtures, "comments", root], check=True, env={"PATH": "/usr/bin:/bin"})
        print("Checking two SDK differences before comparison. The SDK omits listChanged=false "
              "and adds the unknown method name to the -32601 message and data.detail.")
        failed = []
        for version in (*VERSIONS, "2099-01-01"):
            baseline = run(args.baseline.resolve(), root, "baseline", version)
            prototype = run(args.prototype.resolve(), root, "prototype", version)
            if baseline != prototype:
                failed.append(version)
                print(*difflib.unified_diff(baseline, prototype, f"baseline/{version}",
                                            f"prototype/{version}", lineterm=""), sep="\n")
            else:
                negotiated = version if version in VERSIONS else f"{version} -> {VERSIONS[0]}"
                print(f"{negotiated}: negotiation, catalog and all seven tools match")
        print("Repeated initialize succeeds on the baseline and returns -32600 on the SDK.")
        require(closed_input(args.baseline, root) == 10, "Installation control failed")
        if closed_input(args.prototype, root) < 10:
            print("Migration blocked: the SDK lost replies in the installation probe.")
        if failed:
            raise SystemExit("Differences for " + ", ".join(failed))


if __name__ == "__main__":
    main()
