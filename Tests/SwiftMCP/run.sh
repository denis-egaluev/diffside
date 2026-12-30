#!/bin/bash
# Keep the experimental dependency graph out of Xcode, the CLT build and the source cask.
set -euo pipefail
cd "$(dirname "$0")/../.."
src=Tests/SwiftMCP
stage=.build/SwiftMCP
mkdir -p "$stage"/{Baseline,Prototype,Checks}
cp "$src"/Package.{swift,resolved} "$stage/"
cp Shared/ReviewScheme.swift MCP/{main,Presentation,Subscriptions}.swift "$stage/Baseline/"
cp Shared/ReviewScheme.swift MCP/{Presentation,Subscriptions}.swift "$src/Adapter.swift" "$stage/Prototype/"
# Compile the original catalog and invoke() up to the start of the wire implementation.
# Fail if that boundary moves. Neither helper uses the installed app's database.
grep -Fxq 'func writeEnvelope(_ envelope: JSON) {' MCP/main.swift
{
  sed '/^func writeEnvelope(/,$d' MCP/main.swift
  echo 'try await runPrototype(tools: tools, advice: advice)'
} > "$stage/Prototype/main.swift"
cp Tests/{Fixtures.swift,ReviewClient.swift,fixtures.sh} \
  Tests/Headless/{Pagination,RangeComment,Review,Subscription}Tests.swift "$stage/Checks/"
options=(--package-path "$stage" -c release --disable-automatic-resolution)
if [[ ${1:-} == build ]]; then exec swift build "${options[@]}"; fi
swift build "${options[@]}" --build-tests
bin="$stage/.build/release"
status=0
for helper in Baseline Prototype; do
    echo "Testing $helper"
    ln -sf "$helper" "$bin/diffside-test-mcp"
    swift test "${options[@]}" --skip-build || status=1
done
python3 -I -B "$src/compare.py" "$bin/Baseline" "$bin/Prototype"
exit "$status"
