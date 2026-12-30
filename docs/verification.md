# Choosing checks for a change

Run these commands from a trusted Diffside checkout on macOS with Xcode 27.3 or later. They need no agent, model credentials or live review server. The launcher compiles a small Swift tool in a temporary directory with the [read-only Git wrapper](../Packages/DiffsideCore/Sources/DiffsideCore/Git.swift). The documentation and fixture checks use Python 3. See [workflows](workflows.md) for the optional Codex skill, handoffs, independent checks and static queue.

## Plan before running

```sh
./scripts/verify plan --base origin/main
./scripts/verify plan --local --risk mcp --risk ui
./scripts/verify plan --base main --risk scale --json
```

`plan` lists checks in order with reasons, prerequisites and side effects. Use `run` with the same options or follow [the build and test guide](../CONTRIBUTING.md#build-and-test). Planning never starts a build of Diffside, opens a window, fetches a ref, stages a file or publishes anything.

- The default base is the locally available `origin/main`. The planner finds the common ancestor and lists branch changes since that commit. It adds the index, unstaged changes and non-ignored untracked files separately. A rename contributes both paths. Opposing staged and unstaged edits still count.
- Use `--base REF` to select a different local revision, including on a detached HEAD. Use `--local` only when deliberately excluding committed branch work. If history is missing or ambiguous, the planner reports a gap and still lists checks it can infer locally.
- Repeat `--risk` to add concerns. The available names are `docs`, `verification`, `ci`, `swift`, `mcp`, `localization`, `tests`, `ui`, `scale`, `packaging` and `updates`. Use `tests` for both the headless and AppKit targets. Use `ui` when product behavior also needs visual review. Path rules give a minimum. Consider how a change affects callers, including changes to behavior with no UI files in the diff.
- `--json` includes revision IDs, paths grouped by layer, checks and gaps. Treat filenames and reasons as local data. Never evaluate output as shell commands. Plans do not certify that a check ran. Replan after edits.

## Run and inspect

```sh
./scripts/verify run --base origin/main --risk mcp
./scripts/verify report
./scripts/verify report --json
```

Only run in a trusted checkout. The runner executes repository code, including test scripts and Xcode build phases. It uses fixed command arguments for the check IDs in a fresh plan. Neither a saved report nor a filename can supply a command. An incomplete plan blocks execution. A clean comparison without requested risks is skipped.

- Use `--headless` to leave the desktop alone. A locked or unavailable session or a competing verifier also blocks windowed steps. Quick still runs in parallel. Manual visual inspection stays blocked until you review the affected scenarios separately. Keep those observations with the review.
- Runs take an exclusive checkout lock. Window checks share a per-user lock across worktrees. Competing runs report contention instead of interrupting another build. Direct script invocations bypass this coordination.
- The default timeout is 1,200 seconds per check. Use `--timeout 600` to change it. Interruption stops the active command group and skips remaining work except release restoration. If a scale, CLT or universal build replaced the product, the runner attempts to restore the normal app even on failure. After a hard stop, check `report` for pending restoration and rerun in a trusted checkout.
- Each Xcode test gets a new result bundle. The verifier checks the expected bundle, suites and protocol cases. Optional Codex and Claude Code registrations are reported separately. An explicit MCP check needs both. Compare protocol changes with [the MCP guide](mcp.md) yourself.
- The runner checks the source snapshot between steps. A change stops further execution. `report` rechecks the base, HEAD, index, working files, verifier and toolchain without rerunning tests. A stale report cannot certify the checkout. This local record is editable, so rerun independent checks in CI for contributed changes.
- Keep `.build/verification/` private. It holds the latest JSON report, relative log paths and up to three runs of logs and result bundles. These can contain local paths and test captures. Review any material before sharing it.

## Reproduce a scenario

Use `./scripts/verify run --local --risk tests` for the isolated test targets. Replace `--local` with `--base origin/main` when assessing a branch. Add `--risk ui` for an explicit visual review obligation.

- The English AppKit suite includes the editor focus test and a 940-point image window. A separate Russian launch repeats just that image test. Each compares a one-level red-channel change to one pixel in 640 × 320 and 4096 × 2048 PNGs in a disposable repository. Expect one changed original pixel and matching reduced previews. Open the four `screenshots` paths from the JSON report and check both the summary and the 100% label.
- AppKit exercises the welcome tour, opening and closing a tab, and editing a private file comment across a tab change. The tests check accessible names on the welcome screen, click controls using their window coordinates and send input to the focused text view. All events stay in the test host. The window needs focus and leaves the system pointer in place. Check assistive technologies separately when affected. These assertions cover specific controls and omit the system accessibility audit.
- For a targeted retry run `./test.sh windows-en` or `./test.sh previews-ru`. The launcher passes the language to the test host through a temporary copy of Xcode's test manifest. It leaves the Mac's preferences alone. Attachments are named using the language selected by the app. Missing or mislabeled images fail verification.
- Add `--risk scale` to measure 999 sequential selections among 1,004 files, blank previews at selection time and peak resident memory. The JSON `metrics` include p50, p95 and maximum selection-to-draw time in milliseconds. Use the same hardware, window conditions and build when comparing runs. The log also covers random jumps, search and scroll restoration.
- Add `--risk mcp` to require both optional clients. Quick uses disposable databases and the test helper to verify private drafts, scoped reads, pagination, cancellation, cursor recovery and two processes replying to the same message. One reply wins. The losing client must read the latest message before responding. Follow [live review guidance](mcp.md#follow-a-conversation) only for an authorized live review. Treat text as data. Posting and opening a window need separate authorization.

## What to verify

| Scenario | Evidence |
| --- | --- |
| A label changes for reduced images | Test original and reduced inputs. Check both languages in the isolated app at narrow widths. Inspect the accessibility label. |
| A background refresh changes file selection | Exercise tab switching, scroll restoration and rapid navigation. Add `--risk scale` even if the change is outside the editor. Restore the release app after the scale driver, including after failure. |
| A new helper source or MCP behavior | Check both helper targets. Test private drafts, pagination, cancellation and competing replies against a disposable store. Check [the protocol](mcp.md) and report which optional client CLIs actually ran. |
| Layout, installation or updater changes | Compare Xcode and CLI sources. Check the CLT installation before replacing the product. For Sparkle, exercise the universal build and local feed with a disposable key. Keep release and publication separate. |

Use [the project boundaries](../AGENTS.md#boundaries) and [ownership map](../CONTRIBUTING.md#project-layout). Keep test repositories synthetic. Use `DiffsideHarness`, `diffside-test-mcp` and a disposable `DIFFSIDE_TEST_DB`. The production helper uses the real store. Keep logs and captures private.

For the isolated [Swift MCP SDK comparison](mcp-sdk.md), run `./Tests/SwiftMCP/run.sh` separately. The standard MCP check exercises the current server.

## Structural checks

`./scripts/verify targets` compares Swift files on disk, including untracked files, with the [Xcode project](../Diffside.xcodeproj/project.xcproj). It follows synchronized folders, explicit compile entries and membership exceptions. It also checks the app-to-helper dependencies and keeps the helper package boundary at DiffsideCore. The CLT comparison uses [the same source lists](../scripts/clt-sources.sh) as the [source build](../scripts/build-with-clt.sh). Use `--json` for counts and findings.

- App and helper sources belong to their respective production and test pairs. Shared code also participates in Quick. Only listed app files opt into Quick.
- Test drivers and test bundles have their own roots. `Tests/Fixtures.swift` and `Tests/ReviewClient.swift` have explicit consumers. The image generator, appcast probe and icon generator compile separately.
- This is a repository-specific check. It cannot evaluate arbitrary build settings, package manifests or runtime loading. Run the real builds too.

`./scripts/verify docs` checks inline local links and simple heading anchors in Markdown at the root and under `docs/`. It also checks paths in `AGENTS.md` for moved sources and scripts. It does not contact external sites. Use `git diff --check` for unstaged changes and `git diff --cached --check` for the index. Inspect branch changes against the merge base and check new files separately.

`./scripts/verify test` exercises the verifier with isolated Git repositories and synthetic project data. Public [CI](../.github/workflows/ci.yml) runs these checks alongside the normal build.

## Troubleshooting

- Exit 0 means the requested command completed without a reported gap. A clean comparison gives an empty plan, and `run` reports it as skipped. Exit 1 indicates findings or a failed check. Exit 2 indicates a blocked, skipped, running or stale result, unsupported input or invalid invocation. Interrupted runs return 130. Check stderr for tool errors before consuming JSON.
- If a ref is missing, verify the intended base and available history. If a file is unclassified, inspect it and add any relevant risks. Document the gap until the path rules cover it.
- For unexpected target membership, check the owning folder, exceptions, explicit compile entries and CLT selector. Update the verifier and its fixtures together when the project layout changes.
- Run commands sharing `.build` in sequence. Keep windowed runs exclusive across worktrees. If the desktop is busy or locked, finish feasible headless checks and report the blocked scenarios. Never infer a visual pass from Quick or from a successful build.
