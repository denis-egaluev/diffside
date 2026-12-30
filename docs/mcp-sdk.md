# Swift MCP SDK compatibility

**Keep the current server.** The [Swift MCP SDK 1.0.0](https://github.com/modelcontextprotocol/swift-sdk/tree/1.0.0) can lose replies when stdin closes, including the discovery response used by [installation checks](../Tests/installation.sh). A pipelined ping can also overtake an earlier request before it reaches the navigation queue. These two findings block migration even though all seven tools worked in isolation and both clients could read threads and wait for changes. See [issue #11](https://github.com/denis-egaluev/diffside/issues/11).

## Reproduce the comparison

Run from the root of a trusted checkout. Use Xcode 27.3 or later and Python 3.11. The first run downloads the [pinned packages](../Tests/SwiftMCP/Package.resolved). Allow each command to finish before starting the next.

```sh
./Tests/SwiftMCP/run.sh
python3 -I -B Tests/SwiftMCP/measure.py
```

[The runner](../Tests/SwiftMCP/run.sh) stages a separate Swift package under `.build/SwiftMCP`. It compiles the existing helper as `Baseline` and the [adapter](../Tests/SwiftMCP/Adapter.swift) as `Prototype`. Both use `UI_TEST`, a disposable database and the same DiffsideCore. The prototype takes the catalog, validation and invocation code from [main.swift](../MCP/main.swift) up to the start of the wire implementation. It reuses [Subscriptions.swift](../MCP/Subscriptions.swift) and [Presentation.swift](../MCP/Presentation.swift). Queue tests stand in for the app. Use these helpers only with temporary client profiles.

Run this experiment separately from Quick. The runner points the fixture's test helper at each executable in turn, runs the same Swift tests, then [compares stdio transcripts](../Tests/SwiftMCP/compare.py). A Swift test failure or unexpected transcript difference fails the command. The EOF probe reports how many replies arrived after closing stdin. This measurement can reveal a migration blocker even when all assertions pass. Use `./Tests/SwiftMCP/run.sh build` for just the release pair.

## Results on December 30, 2026

The prototype uses `StdioTransport` and [Server.Configuration.handshake](https://github.com/modelcontextprotocol/swift-sdk/blob/1.0.0/docs/protocol_versions.md). Both helpers negotiated 2025-11-25, 2025-06-18, 2025-03-26 and 2024-11-05, and selected 2025-11-25 for an unknown revision.

| Area | Observed behavior |
| --- | --- |
| Catalog and calls | All seven tools matched in name, description, annotations, required and optional arguments, and input schemas. Valid calls, invalid fields, stale replies and unknown tools matched after parsing the inner text JSON and mapping generated UUIDs and timestamps. |
| Identity | Codex, Claude Code, custom title, alias, anonymous client and retry tests passed. The adapter maps the SDK's default `unknown` version `0.0.0` to an unnamed author. A client explicitly sending that exact implementation is indistinguishable from an omitted one. |
| Privacy and writes | Private threads, editor drafts, other worktrees and other branches stayed out of the scoped feed. An update contained only the URI. Two processes replying to the same message produced one accepted reply. |
| Live review | Both waits handled ping, cancellation, timeout and publication. Subscribe, duplicate subscribe, read, unsubscribe, follow-up, resolve and reopen passed. Restarting between pages returned the expected 23 thread IDs in order, 20 then 3. |
| Errors and defaults | The SDK omits false `listChanged` flags and adds diagnostic detail to `-32601`. The comparison checks those differences explicitly. A custom result preserves `isError: false` on success. A malformed arguments array produced `-32602` instead of a tool error. Both recovered from malformed JSON with a subsequent ping. |
| Session lifetime | A second initialize resets the existing helper. The SDK rejects it with `-32600` and retains the original identity. At EOF the existing loop flushes pending waits. The SDK cancelled them. In a separate check it returned **0 of 10** one-shot `tools/list` responses versus **10 of 10** on the baseline. |
| Ordering | In [pendingWindow](../Tests/Headless/SubscriptionTests.swift), ping returned before the navigation row existed in 10 of 10 focused SDK runs and 0 of 10 baseline runs. The same test sometimes passed as part of the full suite. Once the row existed, both helpers answered ping while awaiting acknowledgement. Dispatching ping on the database actor protects an enqueue already running. The [SDK dispatches independent tasks](https://github.com/modelcontextprotocol/swift-sdk/blob/1.0.0/Sources/MCP/Server/Server.swift#L2828-L2852), so ping can still start first. |

To repeat the ordering check, run this from the repository root after the full experiment. The link lives in the disposable package build directory. A failed assertion about a missing SQLite row reproduces the ordering issue.

```sh
for helper in Baseline Prototype; do
  ln -sf "$helper" .build/SwiftMCP/.build/release/diffside-test-mcp
  swift test -c release --skip-build --package-path .build/SwiftMCP \
    --disable-automatic-resolution --filter pendingWindow
done
```

### Client checks

Both installed CLIs discovered seven tools and called `list_threads`, `watch_threads` and `list_reviews` on the synthetic `comments` repository and its `topic` branch. Both waits used one second. Results were empty with the expected initial cursor, and each client recorded its own activity. All 12 calls succeeded across the two executables.

- Codex 0.171.0 negotiated 2025-06-18 through `codex app-server --stdio`. An ephemeral thread used `mcpServerStatus/list` and `mcpServer/tool/call`.
- Claude Code 2.1.358 tried `server/discover` at 2026-07-28 first. It received `-32601` from the baseline and `-32022` from the prototype, then negotiated 2025-11-25 on both. The CLI ran with `--bare --strict-mcp-config`. A loopback Messages API stub requested one read-only tool per run.

These probes used temporary homes and isolated configurations. They exercised the actual clients without live model calls or an app window.

### Cost and dependencies

[Measurements](../Tests/SwiftMCP/measure.py) on arm64 macOS 27.0.1 with Xcode 27.3 and Swift 6.4.4 used the two native SwiftPM release executables. Each had one warm-up followed by 30 fresh processes in alternating order. Startup includes spawning the helper and decoding initialize. RSS is a sample after discovery and an empty `list_threads` on a fresh database. Cache state, host load and signing can affect these figures.

| Helper | Executable bytes | Median startup | Median RSS |
| --- | ---: | ---: | ---: |
| Baseline | 1,192,168 | 4.83 ms | 8.02 MiB |
| Prototype | 18,177,352 | 8.41 ms | 13.56 MiB |

The [SDK manifest](https://github.com/modelcontextprotocol/swift-sdk/blob/1.0.0/Package.swift) requires Swift tools 6.2.3 and macOS 15. The MCP product depends on Swift System, Swift Log, Swift Crypto and Yams. The resolved graph also includes Swift ASN.1, Atomics, Collections and NIO. The app and its two MCP targets keep their existing dependencies. The source cask currently uses direct `swiftc` invocations, so adopting this graph would require a new dependency and offline build strategy.

Both experimental binaries also built with the standalone Command Line Tools (Swift 6.4). The linker warned about missing developer framework and library search paths. The same five transcript comparisons passed, and the same EOF failure reproduced.

```sh
DEVELOPER_DIR=/Library/Developer/CommandLineTools swift build -c release \
  --package-path .build/SwiftMCP --scratch-path .build/SDK-CLT --disable-automatic-resolution
python3 -I -B Tests/SwiftMCP/compare.py .build/SDK-CLT/release/{Baseline,Prototype}
```

### Distribution checks

The shipping helper stayed in place for all of these checks. The production and test MCP targets build through Xcode. The Command Line Tools build installed and upgraded in a disposable app directory. The source cask and launcher passed the [Homebrew tests](../Tests/homebrew.sh). The [ZIP check](../scripts/package-adhoc.sh) unpacked the universal app, verified arm64 and x86_64 slices, ad hoc signatures and checksum. The SDK prototype was never bundled or installed. No physical Intel Mac or live Homebrew installation was used.

### When to revisit

Reconsider migration only after a candidate reliably drains input at EOF, passes the pipelined cancellation and ordering tests, and has an explicit policy for repeated initialization and attribution. Repeat the client checks, measure the packaged binaries and verify both distribution paths with that candidate before switching.
