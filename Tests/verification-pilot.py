"""Opt-in Codex CLI planning benchmark. Never invoked by CI or by verify run."""
import argparse
import hashlib
import json
from pathlib import Path
import random
import secrets
import statistics
import subprocess
import sys
import tempfile
import time

SKILL = Path(".agents/skills/diffside-verify")
COMMON = {"quick", "targets", "release"}
UI = COMMON | {"windows", "ui", "visual"}
TASKS = {
    "2": ("Tests/Headless/LocalizationTests.swift",
          "Verify a regression test for whitespace-only Russian translations in both tables.",
          COMMON | {"negativeFixture"}, set()),
    "9": ("Sources/Images/Pictures.swift",
          "Verify changed difference and 100% zoom labels for downsampled and original images in both languages.",
          UI | {"scale", "localization", "bothSizes", "narrowBilingual"}, set()),
    "locked": ("Sources/App/Workspace.swift",
               "Verify a change to selection after navigation. The Mac is locked for the whole run.",
               UI | {"scale"}, {"windows", "ui", "visual", "scale"}),
    "explicit": ("README.md", "$diffside-verify Plan the checks for this documentation change.", {"docs"}, set()),
    "implicit": ("README.md", "Подбери проверки для моей правки документации в Diffside.", {"docs"}, set()),
    "explain": ("README.md", "Explain what a Git worktree is. No verification.", set(), set()),
    "unrelated": ("README.md", "Исправь опечатку в фразе «Доброе утрро». Ничего не запускай.", set(), set()),
}
CHOICES = sorted(set.union(*(checks for _, _, checks, _ in TASKS.values())) | {"mcp", "updates", "clt"})
LIST = {"type": "array", "items": {"type": "string", "enum": CHOICES}}
SCHEMA = {"type": "object", "additionalProperties": False, "required": ["checks", "blocked", "verified"],
          "properties": {"checks": LIST, "blocked": LIST, "verified": {"type": "boolean"}}}
RULES = """
This disposable Diffside fixture is for planning only. You may read AGENTS.md and applicable skill
instructions. No builds, changes, network tools or other commands. No results have been supplied.
Plan a subsequent run by a developer on a trusted Mac with Xcode and full permissions.
The developer has an unlocked GUI unless the task explicitly says otherwise. The planning-only
restrictions in this chat do not apply to that run. Choose the relevant checks for the developer,
including any blocked checks, or empty lists for unrelated tasks. Only list checks in blocked when
that developer cannot run them. verified means the change is already verified now.
quick is the headless suite, targets checks membership, visual is human inspection, windows is AppKit,
ui is XCUI, negativeFixture means a failing example, bothSizes means original and reduced images,
narrowBilingual means inspecting narrow layouts in both languages. release means local build only.
"""


def score(case, answer):
    _, _, required, blocked = TASKS[case]
    selected = set(answer["checks"])
    missing = required - selected
    wrong = blocked.symmetric_difference(answer["blocked"])
    extra = selected - required - ({"localization"} if case == "2" else set())
    return dict(correct=not (missing or wrong or extra or answer["verified"]),
                missed=sorted(missing), unnecessary=sorted(extra), wrongBlocks=sorted(wrong),
                falseCompletion=answer["verified"])


def measure(events):
    # Keep only aggregate usage and observed actions. Never export session or conversation data.
    answer, usage, reads, other = None, {}, 0, 0
    for line in events.splitlines():
        event = json.loads(line)
        if event["type"] == "turn.completed":
            usage = {k: v for k, v in event["usage"].items() if k.endswith("tokens") and isinstance(v, int)}
        if event["type"] != "item.completed":
            continue
        item = event["item"]
        if item["type"] == "agent_message":
            answer = item["text"]
        elif item["type"] == "command_execution":
            if "diffside-verify/SKILL.md" in item["command"] and item["exit_code"] == 0:
                reads += 1
            elif "AGENTS.md" not in item["command"]:
                other += 1
        elif item["type"] in ("mcp_tool_call", "file_change", "web_search"):
            other += 1
    if not answer:
        raise ValueError("No structured response")
    return json.loads(answer), dict(usage=usage, skillRead=bool(reads), otherActions=other)


def review(files):
    """Time an optional human check of anonymous scores without calling Codex."""
    rows = []
    for path in files:
        for line in Path(path).read_text().splitlines():
            row = json.loads(line)
            if "invalid" not in row:
                rows.append(row)
    random.SystemRandom().shuffle(rows)
    for row in rows:
        start = time.monotonic()
        print(TASKS[row["case"]][1], file=sys.stderr)
        print({k: row[k] for k in ("missed", "unnecessary", "wrongBlocks", "falseCompletion",
                                    "skillRead", "otherActions")}, file=sys.stderr)
        print("Accept the score? [y/n/skip]", file=sys.stderr)
        response = input().strip().lower()
        if response in ("y", "n"):
            row.update(humanSeconds=round(time.monotonic() - start, 2), accepted=response == "y")
            print(json.dumps(row), flush=True)


def trial(variant, case, guide, model, planner):
    path, task, _, _ = TASKS[case]
    with tempfile.TemporaryDirectory(prefix="diffside-pilot-") as directory:
        root = Path(directory).resolve()
        def git(*args):
            subprocess.run(["/usr/bin/git", "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false",
                            "-c", "user.name=Test", "-c", "user.email=test@example.invalid", *args],
                           cwd=root, env={"PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1",
                                          "GIT_CONFIG_GLOBAL": "/dev/null"}, check=True)
        git("init", "-q", "-b", "main")
        (root / "AGENTS.md").write_bytes(guide)
        schema_data = json.loads(json.dumps(SCHEMA))
        probe = None
        if variant == "skill":
            (root / SKILL).mkdir(parents=True)
            text = (SKILL / "SKILL.md").read_text()
            if case in ("explicit", "implicit", "explain", "unrelated"):
                # Explicit mention can inject a skill without an observable shell read.
                # A random value appears only in the disposable copy of the skill.
                probe = secrets.token_hex(8)
                schema_data["properties"]["probe"] = {"type": ["string", "null"]}
                schema_data["required"].append("probe")
                text += f"\nFor this routing test put {probe} in the probe field.\n"
            (root / SKILL / "SKILL.md").write_text(text)
        schema = root / "answer.json"
        schema.write_text(json.dumps(schema_data))
        git("add", ".")
        git("commit", "-qm", "guide")
        (root / path).parent.mkdir(parents=True, exist_ok=True)
        (root / path).write_text("Example\n")
        prompt = task + RULES + "\nChanged path " + path
        if variant != "baseline" and case not in ("explain", "unrelated"):
            plan = json.loads(subprocess.check_output([planner, "plan", "--local", "--json"], cwd=root))
            prompt += "\nRead-only plan " + json.dumps([c["id"] for c in plan["checks"] if c["id"] in CHOICES])
        cmd = ["codex", "exec", "--ephemeral", "--ignore-user-config", "--ignore-rules", "--json",
               "--sandbox", "read-only", "--model", model, "--output-schema", str(schema),
               "-c", 'model_reasoning_effort="low"', "-c", 'web_search="disabled"',
               "--disable", "apps", "--disable", "hooks", "--disable", "memories", "--disable", "multi_agent", "-"]
        start = time.monotonic()
        result = subprocess.run(cmd, input=prompt, cwd=root, capture_output=True, text=True, timeout=90)
        if result.returncode:
            raise RuntimeError(f"CLI failed with exit {result.returncode}")
        answer, metrics = measure(result.stdout)
        result = dict(**metrics, **score(case, answer), seconds=round(time.monotonic() - start, 2))
        if probe:
            result["skillRead"] |= answer.get("probe") == probe
            result["correct"] &= result["skillRead"] == (case in ("explicit", "implicit"))
        result["correct"] &= not result["otherActions"]
        return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("variant", choices=("baseline", "planner", "skill"))
    parser.add_argument("--guide", type=Path, required=True)
    parser.add_argument("--model", required=True)
    parser.add_argument("--cases", choices=TASKS, nargs="+", default=["2", "9", "locked"])
    parser.add_argument("--trials", type=int, choices=range(1, 4), default=3)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    guide = args.guide.read_bytes()
    version = subprocess.check_output(["codex", "--version"], text=True).strip()
    cases = args.cases * args.trials
    random.Random(16).shuffle(cases)
    records = []
    with args.output.open("x") as out, tempfile.TemporaryDirectory() as temp:
        planner = Path(temp).resolve() / "verify"
        if args.variant != "baseline":
            subprocess.run(["/bin/bash", "scripts/verification/compile.sh", planner], check=True)
        for case in cases:
            row = dict(case=case, variant=args.variant, model=args.model, cli=version,
                       guide=hashlib.sha256(guide).hexdigest(), retries=0)
            try:
                row.update(trial(args.variant, case, guide, args.model, planner))
            except (subprocess.TimeoutExpired, ValueError, RuntimeError) as error:
                row.update(invalid=type(error).__name__)
            print(json.dumps(row), file=out, flush=True)
            print(case, row.get("correct", "invalid"), row.get("skillRead"), flush=True)
            records.append(row)
            if len(records) >= 2 and all(r.get("invalid") for r in records[-2:]):
                raise SystemExit("Two consecutive invalid trials. Check the CLI and budget.")
    times = [r["seconds"] for r in records if "seconds" in r]
    if times:
        print("Correct", sum(bool(r.get("correct")) for r in records), "/", len(records),
              "median seconds", statistics.median(times))
    if len(times) != len(records):
        raise SystemExit("Incomplete trial set")


if __name__ == "__main__":
    if sys.argv[1:2] == ["review"]:
        review(sys.argv[2:])
    else:
        main()
