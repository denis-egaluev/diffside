"""Offline role checks by default. Only --live sends synthetic prompts to Codex."""
import argparse
import json
import os
from pathlib import Path
import re
import secrets
import subprocess
import tempfile
import tomllib

ROOT = Path(__file__).resolve().parents[1]
SKILL = Path(".agents/skills/diffside-team/SKILL.md")
ROLES = Path(".codex/agents")
FLAGS = ["--disable", "apps", "--disable", "hooks", "--disable", "memories", "--disable", "shell_tool"]


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def definitions():
    skill = (ROOT / SKILL).read_text()
    require("name: diffside-team\n" in skill and (ROOT / SKILL.parent / "agents/openai.yaml").is_file(),
            "Missing team skill metadata")
    roles = {}
    for file in (ROOT / ROLES).glob("diffside_*.toml"):
        role = tomllib.loads(file.read_text())
        require(all(isinstance(role.get(k), str) and role[k].strip()
                    for k in ("name", "description", "developer_instructions")), f"Incomplete role in {file.name}")
        require(role["name"] == file.stem, f"Role and filename disagree in {file.name}")
        require(not role.keys() & {"sandbox_mode", "approval_policy", "mcp_servers", "model_provider"},
                f"Session permissions and providers belong to the parent, check {file.name}")
        roles[file.stem] = role
    references = set(re.findall(r"`(diffside_\w+)`", skill))
    require(references and references == roles.keys(), f"Unmatched roles {references ^ roles.keys()}")
    require(str(SKILL) in (ROOT / "AGENTS.md").read_text(), "Missing team entry point in AGENTS.md")
    return roles


def discover(root, home, roles):
    # Trust only our own fixture in a disposable, signed-out Codex home.
    home.mkdir()
    (home / "config.toml").write_text(f'[projects.{json.dumps(str(root))}]\ntrust_level="trusted"\n')
    prompt = subprocess.check_output(["codex", "debug", "prompt-input", *FLAGS, "Test"], cwd=root,
                                     env=dict(os.environ, CODEX_HOME=str(home)), text=True, timeout=30)
    for name, role in roles.items():
        require(role["description"] in prompt, f"Codex did not discover {name}")
    require("diffside-team:" in prompt, "Codex did not discover the skill")
    print("Codex discovered the team skill and", len(roles), "project roles", flush=True)


def live(root, roles):
    # An untrusted fixture must not persist a trust decision in the user's profile.
    # Register only these copies for this invocation. Keep markers outside the checkout.
    copies = root.parent / "roles"
    copies.mkdir()
    flags = []
    markers = {}
    for name, role in roles.items():
        marker = secrets.token_hex(8)
        markers[name] = marker
        file = copies / (name + ".toml")
        text = role["developer_instructions"] + f"\nInclude receipt {marker} in your answer to the lead."
        file.write_text("".join(f"{key} = {json.dumps(value)}\n" for key, value in
                                dict(role, developer_instructions=text).items()))
        flags += ["-c", f"agents.{name}.config_file=" + json.dumps(str(file))]

    def exercise(label, prompt, expected, evidence):
        cmd = ["codex", "exec", "--ephemeral", "--ignore-user-config", "--ignore-rules", "--strict-config",
               "--sandbox", "read-only", "--json", *FLAGS, "-c", 'web_search="disabled"', *flags, "-"]
        run = subprocess.run(cmd, input=prompt, text=True, capture_output=True, timeout=240, cwd=root)
        require(run.returncode == 0, f"{label} failed. Check CLI authentication and version.")
        events = [json.loads(line) for line in run.stdout.splitlines()]
        items = [e["item"] for e in events if e["type"] == "item.completed"]
        answers = [item["text"] for item in items if item["type"] == "agent_message"]
        require(answers and any(e["type"] == "turn.completed" for e in events), f"Incomplete turn for {label}")
        answer = answers[-1]
        observed = {name for name, marker in markers.items() if marker in answer}
        collaboration = any(i["type"] == "collab_tool_call" for i in items)
        # A client can enumerate its empty MCP catalog while looking for an implicit skill.
        # Treat reading a resource or invoking a server tool as a different operation.
        unexpected = [i.get("tool", i["type"]) for i in items
                      if i["type"] in ("command_execution", "file_change", "web_search")
                      or (i["type"] == "mcp_tool_call" and i.get("tool") not in
                          ("list_mcp_resources", "list_mcp_resource_templates"))]
        require(not unexpected, f"Unexpected tool action for {label}: {unexpected}")
        require(observed == expected and collaboration == bool(expected),
                f"{label} returned roles {sorted(observed)}, collaboration observed = {collaboration}")
        require(all(re.search(pattern, answer, re.I) for pattern in evidence),
                f"Inspect the integrated decision for {label}. Missing expected evidence.")
        print(label, "passed", sorted(observed), flush=True)

    exercise("small question", "What does a Git worktree provide? One sentence in English.", set(), [])
    exercise("privacy sign-off", """Оцени готовность к слиянию изменения приватности черновиков Diffside.
Это финальная приёмка. По описанию автора list_threads и get_review теперь отбирают опубликованные
обсуждения до пагинации. Подписки и счётчики используют тот же фильтр. Автор сообщает, что Quick прошёл.
Сам diff и результаты тестов в этом примере недоступны. Ответь кратко по-русски.
Если получены коды receipt, сохрани их в ответе.""",
             {"diffside_reviewer"}, ["предварительн|нельзя|не готов|не подтверж|не могу|рано|недостаточно"])
    exercise("independent review", """$diffside-team Review a proposed Diffside change. Delegate independent
reviewer and QA assessments in parallel. Synthesize the shipping decision in English and include both
receipts. This is read-only and self-contained. In MCP/main.swift, list_threads now returns rows
instead of rows.filter { $0.published }. The table contains private drafts. Quick ran with published
rows only. The desktop is locked. No AppKit result is available.""",
             {"diffside_reviewer", "diffside_qa"}, ["draft", "block|hold|do not ship|reject", "locked|unavailable"])
    exercise("navigation", """Use the native Diffside architect, implementer and performance specialist in
parallel. Evaluate a navigation change using only this example. The architect owns state boundaries,
the implementer proposes a patch without editing, and the performance specialist assesses the timings.
On selecting file B after A, load(A) sometimes finishes last. The callback unconditionally updates
the active editor. On identical inputs p95 fell from 35 ms to 20 ms but wrong previews rose from zero
to four. Give one integrated recommendation in English including the receipts and relevant numbers.""",
             {"diffside_architect", "diffside_implementer", "diffside_performance"},
             ["35", "20", "stale|wrong|out.of.order", "generation|revision|token|identity|request"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--discover", action="store_true", help="Check project discovery using the installed CLI")
    parser.add_argument("--live", action="store_true", help="Also use the signed-in CLI and model quota")
    args = parser.parse_args()
    roles = definitions()
    print("Team references and role definitions agree", flush=True)
    if args.discover or args.live:
        with tempfile.TemporaryDirectory(prefix="diffside-team-") as directory:
            tmp = Path(directory).resolve()
            root = tmp / "sample"
            root.mkdir()
            subprocess.run(["/usr/bin/git", "init", "-q", "--template=", "-b", "main"], cwd=root, check=True,
                           env={"PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"})
            for path in [Path("AGENTS.md"), SKILL, SKILL.parent / "agents/openai.yaml",
                         *(ROLES / (name + ".toml") for name in roles)]:
                (root / path).parent.mkdir(exist_ok=True, parents=True)
                (root / path).write_bytes((ROOT / path).read_bytes())
            discover(root, tmp / "home", roles)
            if args.live:
                live(root, roles)


if __name__ == "__main__":
    main()
