"""Compare the two macOS release executables produced by run.sh build."""
import json
from pathlib import Path
import select
from statistics import median
import subprocess
import tempfile
import time


def sample(executable, root):
    env = {"DIFFSIDE_TEST_DB": str(root / "reviews.sqlite3"), "DIFFSIDE_TEST_QUEUE_ONLY": "1"}
    start = time.perf_counter_ns()
    with subprocess.Popen([executable], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env) as proc:
        def send(identifier, method, params):
            packet = dict(jsonrpc="2.0", method=method, params=params)
            if identifier:
                packet["id"] = identifier
            proc.stdin.write(json.dumps(packet).encode() + b"\n")
            proc.stdin.flush()
            if identifier:
                if not select.select([proc.stdout], [], [], 5)[0]:
                    raise TimeoutError(method)
                reply = json.loads(proc.stdout.readline())
                if reply["id"] != identifier:
                    raise ValueError(reply)
                return reply["result"]

        try:
            hello = send(1, "initialize", dict(protocolVersion="2025-11-25", capabilities={},
                                                clientInfo=dict(name="benchmark", version="1")))
            ms = (time.perf_counter_ns() - start) / 1e6
            send(None, "notifications/initialized", {})
            catalog = send(2, "tools/list", {})
            result = send(3, "tools/call", dict(name="list_threads", arguments=dict(worktree=str(root))))
            if hello["protocolVersion"] != "2025-11-25" or len(catalog["tools"]) != 7 or result["isError"]:
                raise ValueError("Unexpected session")
            rss = int(subprocess.check_output(["/bin/ps", "-o", "rss=", "-p", str(proc.pid)]))
            proc.stdin.close()
            if proc.wait(timeout=5):
                raise RuntimeError("Helper failed")
            return ms, rss / 1024
        finally:
            if proc.poll() is None:
                proc.kill()


def main():
    directory = Path(__file__).resolve().parents[2] / ".build/SwiftMCP/.build/release"
    helpers = [directory / name for name in ("Baseline", "Prototype")]
    samples = {helper: [] for helper in helpers}
    for helper in helpers:
        if b"DIFFSIDE_TEST_DB" not in helper.read_bytes():
            raise ValueError("Expected a test helper")
    for index in range(31):
        helpers.reverse()
        for helper in helpers:
            with tempfile.TemporaryDirectory() as folder:
                result = sample(helper, Path(folder).resolve())
                if index:
                    samples[helper].append(result)
    for helper, values in samples.items():
        startup, rss = zip(*values)
        print(f"{helper.name}  {helper.stat().st_size:,} bytes  "
              f"median initialize {median(startup):.2f} ms  median RSS {median(rss):.2f} MiB")


if __name__ == "__main__":
    main()
