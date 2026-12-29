# Contributing to Diffside

Bug reports, small fixes, translations, and ideas for better reviews are welcome. You can write in English or Russian. Please follow the [code of conduct](CODE_OF_CONDUCT.md).

## Start with the problem

Search [existing issues](https://github.com/denis-egaluev/diffside/issues) first. If you can reproduce a bug in a small public example, include the steps. Replace real repository names, paths, comments, and code with sample data. Report security issues [privately](SECURITY.md).

For a small fix, feel free to open a pull request directly. For a new feature, a storage migration, or a change to the MCP protocol, describe the use case in an issue first so we can agree on the behavior.

## Build and test

Fork the repository, clone your fork, and create a branch from `main`. For development, open `Diffside.xcodeproj` in Xcode 27.3 or later. Select **Diffside** and **My Mac**, then press **⌘R** to run or **⌘U** to run the parallel [Quick plan](Quick.xctestplan) without opening windows. Choose the **DiffsideHarness** scheme with its [Diffside plan](Diffside.xctestplan) for window and automation tests. No project generator or developer account is required. The deployment target is macOS 15.

The regular app shares settings and reviews with an installed copy. The test targets use an isolated app, disposable repositories, a separate URL scheme, and a test MCP helper. Integration tests exercise the real Codex and Claude Code CLIs with temporary profiles when those tools are installed.

Start with `./scripts/verify plan --base origin/main` for a branch or `./scripts/verify plan --local` for pending edits only. This lists suggested checks without running them. See [verification](docs/verification.md) for additional risks, check selection and troubleshooting.

| Command | What it runs |
| --- | --- |
| `./scripts/verify run` | Replan and run the applicable checks in a trusted checkout. Use the same base and risks as for the preview. Add `--headless` to avoid taking focus. |
| `./scripts/verify report` | Recheck the latest result against current inputs. Add `--json` for machine-readable evidence. |
| `./scripts/verify drift` | Check guidance, enabled test plans, source membership and skill references without launching the app. See [independent checks and handoffs](docs/workflows.md). |
| `./scripts/verify targets` | Check source membership in Xcode and the Command Line Tools build. |
| `./scripts/verify docs` | Check local documentation links, anchors and paths in the project guide. |
| `./scripts/verify test` | Exercise the verifier on disposable repositories and synthetic projects. |
| `./test.sh` | Parallel Swift Testing unit and integration tests, including MCP pagination, cancellation and pending window requests. No app window opens. |
| `./test.sh ci` | Same Quick plan with parallel testing disabled. Use this to reproduce CI. |
| `./test.sh windows` | Independent AppKit scenarios for focus, pixels, MCP replies, images and tabs, plus database failure and retry tests. |
| `./test.sh ui` | Swift Testing and XCUIAutomation driving the app from a separate process. |
| `./test.sh all` | All three test targets in the Diffside plan. |
| `./build.sh` | A locally signed release at `.build/Diffside.app` for the current Mac. |
| `./build.sh universal` | Universal release with [Sparkle](https://sparkle-project.org/). Xcode resolves the pinned package. The Command Line Tools and Homebrew builds have no Sparkle dependency. |
| `./Tests/updates.sh` | After the universal build, exercise the embedded updater with a local feed and disposable signing key. |
| `./Tests/installation.sh` | Installation and upgrade checks using the release build and a temporary directory. |

Run an individual window scenario from the Test navigator or pass its name to Xcode. For example, this runs only the test of line selection and discussion replies.

```sh
xcodebuild test -project Diffside.xcodeproj -scheme DiffsideHarness -testPlan Diffside \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$PWD/.build/Xcode" \
  '-only-testing:DiffsideWindowTests/WindowTests/discussions()'
```

Run `./Tests/homebrew.sh` to check the launcher and source cask in a disposable home. The [release guide](docs/releases.md) covers the source ZIP, checksums and Homebrew cask.

Window and automation tests need an unlocked graphical session. Let the test window keep focus. macOS may ask you to authorize **Enable UI Automation**. The window test builds its own examples, including a long Swift file and two images. See Xcode’s Report navigator for test results. Terminal runs store results under `.build/Xcode/Logs/Test` and attach a window image if a scenario throws. To save all intermediate images under `.build/Xcode/Build/Products/Debug`, run `TEST_RUNNER_DIFFSIDE_CAPTURE=1 ./test.sh windows`.

## Project layout

- `Packages/DiffsideCore/` is the local Swift package shared by the app and MCP server. Its `DiffsideCore` module handles Git access, patch parsing, image comparison, caching, and review storage. The app also imports `DiffsideReview` for the file tree, progress and onboarding timeline. Run `swift test --package-path Packages/DiffsideCore` for the standalone package tests. The Quick plan runs those cases too.
- `Sources/` contains SwiftUI and AppKit views, review state, and client integrations.
- `MCP/` builds the `diffside-mcp` command-line target. Xcode embeds it in `Diffside.app/Contents/MacOS/`.
- `Shared/` keeps the app and helper on the same URL scheme. The test pair uses its own scheme and identifiers.
- `Tests/Headless/`, `Tests/Windows/` and `Tests/Automation/` are synchronized with their test bundles. `Tests/Harness/` contains the test app drivers. Shared fixtures stay in `Tests/`. `Resources/` contains the app icon, English and Russian strings, and tour frames.

Xcode tracks `Sources/`, `MCP/` and `Shared/` as synchronized folders. Add app and server files to the corresponding folder to include them in both production and test builds. Keep test-only drivers under `Tests/`. Swift Package Manager discovers core sources automatically. The Xcode configuration is `Diffside.xcodeproj/project.xcproj`.

### What runs on a pull request?

For public repositories, the [macOS workflow](.github/workflows/ci.yml) checks the source cask, runs the headless test suite, compiles all test targets, checks extracted translations, verifies the Command Line Tools build, builds the universal release app, checks installation and packages the source archive. It runs on the standard `xcode-27` runner with Xcode 27.3. Two hosted runs stalled during parallel test execution. CI uses `./test.sh ci` to run the same suite serially. Local `./test.sh` and ⌘U retain parallel execution. To reproduce CI locally, select Xcode 27.3 and run the same scripts in order. Run the window and UI tests locally for interface changes.

New here? Check the [good first issues](https://github.com/denis-egaluev/diffside/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22) for small tasks with a suggested starting point and a way to verify your change.

### Try a change in the app

```sh
./Tests/image-demo.sh "$PWD/.build/Diffside-Image-Demo" en
open -n -a "$PWD/.build/Diffside.app" "$PWD/.build/Diffside-Image-Demo"
```

The demo script creates a new repository and refuses to overwrite an existing one. Reuse it across builds. Compare `saved-route` with `main`. Try both text layouts, an image pin, and a draft. For navigation or rendering changes, `./Tests/scale.sh` runs a separate windowed test with 1,004 files, a large search, fast typing and a file switch. It reports selection-to-draw timings, input handler times and peak RSS. Run `./build.sh` afterwards to restore the normal app.

### Change text or the tour

Update both `Resources/en.lproj` and `Resources/ru.lproj`. Keep format arguments compatible. Check the result in both languages and look for clipped labels in narrow windows.

To regenerate tour frames on a Retina display, run `./Tests/tour-shots.sh en` and `./Tests/tour-shots.sh ru`. These scripts use sample projects. Check the cursor positions in `Sources/Onboarding/TourDemo.swift` and run `./build.sh` again to restore the normal build.

To compare Russian keys extracted from the app, helper and Core with both translations, compile the full plan first.

```sh
xcodebuild -quiet build-for-testing -project Diffside.xcodeproj -scheme DiffsideHarness \
  -testPlan Diffside -destination "platform=macOS,arch=$(uname -m)" \
  -derivedDataPath "$PWD/.build/Xcode" SWIFT_EMIT_LOC_STRINGS=YES
python3 Tests/check-localizations.py
```

### Regenerate the icon

`Resources/AppIcon.icns` is the icon used in both distribution paths. After changing `Icon.swift`, run the following from the repository root and include the updated icon in your change.

```sh
mkdir -p .build/AppIcon.iconset
swift Icon.swift .build/AppIcon.iconset
iconutil -c icns .build/AppIcon.iconset -o Resources/AppIcon.icns
```

## Work with a Codex team

Open a trusted checkout in a fresh local Codex session. [Project roles](.codex/agents) use the client's [native delegation](https://learn.chatgpt.com/docs/agent-configuration/subagents). The main conversation owns the result and can bring in specialists for independent parts of a change. Ordinary work needs no team setup. To ask for a team directly, try the [team skill](.agents/skills/diffside-team/SKILL.md).

> $diffside-team Investigate wrong previews after rapid tab switches. Can we reproduce it, and does the faster path still show the right file?

> Review the MCP change independently. Can a private draft appear in a subscription? Keep the review local.

The lead decides who can make progress independently and resolves conflicting findings against the actual change. Coordinate builds within each checkout and window use across checkouts. When the optional verifier is present, its plan and current report can be shared by the team. The [normal checks](#build-and-test) work without it.

Roles inherit the session's permissions. A reviewer works without edits by instruction. Choose a read-only parent session to enforce that filesystem boundary. If the client cannot delegate, work directly and disclose any missing independent assessment. No service, scheduled job or change to your global configuration is needed.

### Test the roles

Run `python3 -I -B Tests/verification-agents.py` with Python 3.11 or later for the same offline check as CI. With Codex CLI installed, add `--discover` to check role discovery with a temporary home. The optional `--live` mode also uses the signed-in CLI and model quota for four synthetic requests. It registers temporary copies for those calls, with unique markers in the role instructions to detect fallback to generic agents. It checks a small question, a privacy change with missing evidence, a draft disclosure and a navigation trade-off. This smoke test can vary with the model and CLI version. CI never calls a model.

## Send a pull request

Target `main`. Explain the problem, what changed, and how you tested it. Add a regression test for a bug when practical. For UI work, include a screenshot or short recording using sample data. Keep unrelated changes separate.

By submitting a contribution, you agree to license your work under [MIT](LICENSE). You keep your copyright. Only submit work you have permission to license on these terms, including any required permission from your employer.

The [branding policy](BRANDING.md) lets you keep the existing logo and app icon in development forks and pull requests.
