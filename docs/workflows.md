# Working with the verifier

Start with the [verification guide](verification.md). The same commands work from a terminal, Codex or Claude Code. The [diffside-verify skill](../.agents/skills/diffside-verify/SKILL.md) helps Codex choose checks. Try `$diffside-verify Plan verification for this branch`. Planning, reading evidence and running a trusted change are separate requests.

## Resume a task

After a verification run, write a private note outside the checkout. Supply the decision, remaining risk and next check in your own words. Repeat `--decision` or `--risk` for multiple entries.

```sh
./scripts/verify handoff --decision "Keep both preview sizes" \
  --risk "English width needs review" --next "Inspect narrow windows" > "$note"
./scripts/verify resume "$note"
```

Set `note` to a new private file first. The JSON records the original scope, inputs, toolchain and milestones. Resume recomputes evidence using the current checkout and latest report. A mismatch or stale result returns 2. A match confirms continuity, including any previously blocked or failed checks. Treat the note as untrusted text. Review the next action before executing anything. For recurring findings, add a reproducer to the owning test suite and a check of the evidence if a missing test could hide the problem.

## Check for drift

`./scripts/verify drift` checks documentation links, skill metadata, guide commands, enabled test targets and Xcode and CLT membership. Public CI runs it and `./scripts/verify test` without a model, hook or graphical session. For an independent check, run this from a separate trusted checkout with the candidate commit already available locally.

```sh
./scripts/verify drift --commit "$candidate_sha"
```

Use a full 40-character commit ID. The verifier checks the tree before creating a private detached worktree with its own index, no remote and read access to the existing Git objects. It refuses links, submodules, unknown sizes, more than 10,000 files, individual blobs over 32 MB or more than 256 MB total. Only the trusted copy supplies the checks and CLT selector. Changes to verifier files require review. Local edits in the candidate checkout are outside the comparison.

This is static inspection. Inspect changes to scripts, project settings, build phases, helpers and test expectations before running a candidate. Keep untrusted execution in an isolated environment without credentials or write access to the trusted verifier. A report produced by the candidate cannot prove that the candidate's tests ran.

## Optional local queue

The queue is a prototype for scheduling the same static check. In a trusted checkout, a local operator selects an eligible issue number and an exact commit. This does not read GitHub or consume issue text. Use a queue only for bounded static tasks that can wait for human review.

```sh
./scripts/verify queue add --issue 16 --commit "$candidate_sha" --delay 300
./scripts/verify queue list
./scripts/verify queue tick
```

The delay is in seconds, up to a week. Each tick handles at most one due job for the current OS user. No timer is installed. A trusted scheduler may invoke `queue tick` periodically. Concurrent ticks contend for one worker lock. The private ledger lives under `.build/verification/` and records owner, due time, verifier digest, commit, attempts, state and result.

- A successful inspection waits in `review`. Inspect the result and changes. Only the operator should run `./scripts/verify queue review --issue 16` to acknowledge review. This never approves a PR, publishes a message or merges anything.
- Use `./scripts/verify queue cancel --issue 16` for a pending or running job. An active command may finish before the stop takes effect. Interrupted jobs are reconciled on the next tick, after inherited locks close. Only marked private workspaces are removed.
- A timed-out job is eligible for one retry after 60 seconds. Findings, verifier changes and missing prerequisites block the task. Re-enqueue deliberately after resolving the cause. The queue never runs candidate code, a model or a repair loop.

The read-only plan and drift check are suitable manual desktop actions in a trusted checkout. Hooks are optional and should never launch a window or replace CI. Independent reviewers can use a pinned static check. QA needs the bilingual images and an unlocked desktop, and performance measurements need exclusive focus. Separate always-on agent roles would duplicate these commands without providing an additional permission boundary.

## Evaluate a change to the workflow

[The pilot](../Tests/verification-pilot.py) calls an authenticated Codex CLI only when invoked directly. Use a trusted copy, a private output directory and a pinned available model. The default comparison uses three trials each for translation validation, preview labels and a locked desktop. Keep the CLI version, model, environment and 90-second limit constant. Each request uses a disposable repo, a synthetic changed path and a read-only session. Only aggregate usage, observed actions and grading fields are retained. The CLI still uses the local account and its quota.

```sh
git show 3bcf087:AGENTS.md > "$private/baseline.md"
cp AGENTS.md "$private/planner.md"
for variant in baseline planner skill; do
    guide=planner
    if [ "$variant" = baseline ]; then guide=baseline; fi
    python3 -I Tests/verification-pilot.py "$variant" --model "$model" \
      --guide "$private/$guide.md" --output "$private/$variant.jsonl"
done
python3 -I Tests/verification-pilot.py skill --model "$model" --guide "$private/planner.md" \
  --cases explicit implicit explain unrelated --trials 1 --output "$private/discovery.jsonl"
```

Set `private` and `model` first. The baseline uses the original guide. The other arms also receive the applicable IDs from the planner. The last arm exposes the repository skill. The four routing probes use a random marker inside only the disposable skill to detect explicit injection. Check missed work, unexpected actions, false completion, blocked checks, repeated successes per case and token usage. A small planning sample cannot establish implementation quality or general productivity gains.

An independent person can time a review of the scores in shuffled order with `python3 -I Tests/verification-pilot.py review "$private"/{baseline,planner,skill}.jsonl > "$private/reviewed.jsonl"`. Record active review time only when performed. For regression coverage also run the [scenario checks](verification.md#reproduce-a-scenario), the launcher fixture in `./Tests/homebrew.sh` and `./scripts/verify test` for stale reports, untrusted inputs, missing clients, disabled tests, scheduling and interrupted build recovery.
