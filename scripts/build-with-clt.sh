#!/bin/bash
# Native-architecture release fallback for a source install without full Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."
stage=${1:?Expected a staging directory}
app="$stage/Diffside.app/Contents"
# Cask builds use a disposable staging directory. Keep their compiler cache there too.
export CLANG_MODULE_CACHE_PATH="$stage/modules"
mkdir -p "$app/MacOS" "$app/Resources" "$CLANG_MODULE_CACHE_PATH"
opts=(-swift-version 6 -target "$(uname -m)-apple-macos15.0" -O)
# Some CLT 27 installations ship the @State macro declaration without its plugin.
# Those distributions also include the previous SDK with the SwiftUI property wrapper.
sdk=$(xcrun --show-sdk-path)
compiler=$(xcrun --find swiftc)
if [[ -d "$(dirname "$sdk")/MacOSX26.sdk" && ! -f "$(dirname "$compiler")/../lib/swift/host/plugins/libSwiftUIMacros.dylib" ]]; then
    opts+=(-sdk "$(dirname "$sdk")/MacOSX26.sdk")
fi
# Match Xcode's synchronized folders. Bash 3.2 has no globstar or mapfile.
collect_swift() {
    local entry
    for entry in "$1"/*; do
        if [[ -L "$entry" ]]; then continue
        elif [[ -d "$entry" ]]; then collect_swift "$entry"
        elif [[ -f "$entry" && "$entry" == *.swift ]]; then files+=("$entry")
        fi
    done
}
files=()
collect_swift Packages/DiffsideCore/Sources/DiffsideCore
swiftc "${opts[@]}" -module-name DiffsideCore -emit-module -emit-module-path "$stage/DiffsideCore.swiftmodule" \
    -emit-library -static "${files[@]}" -o "$stage/libDiffsideCore.a"
opts+=(-I "$stage" -L "$stage" -lDiffsideCore)
files=()
collect_swift Packages/DiffsideCore/Sources/DiffsideReview
swiftc "${opts[@]}" -module-name DiffsideReview -emit-module -emit-module-path "$stage/DiffsideReview.swiftmodule" \
    -emit-library -static "${files[@]}" -o "$stage/libDiffsideReview.a"
files=()
collect_swift Shared
shared=("${files[@]}")
collect_swift Sources
swiftc "${opts[@]}" -lDiffsideReview "${files[@]}" -o "$app/MacOS/Diffside"
files=("${shared[@]}")
collect_swift MCP
swiftc "${opts[@]}" "${files[@]}" -o "$app/MacOS/diffside-mcp"
cp Info.plist "$app/Info.plist"
# Don't advertise a binary update feed to external tools for source-managed installs.
plutil -remove SUFeedURL "$app/Info.plist"
plutil -remove SUPublicEDKey "$app/Info.plist"
plutil -replace CFBundleExecutable -string Diffside "$app/Info.plist"
plutil -replace CFBundleIdentifier -string local.diffside.mac "$app/Info.plist"
plutil -replace CFBundleURLTypes.0.CFBundleURLSchemes.0 -string diffside "$app/Info.plist"
ditto Resources "$app/Resources"
cp LICENSE BRANDING.md "$app/Resources/"
codesign --force --sign - --timestamp=none "$app/MacOS/diffside-mcp"
codesign --force --sign - --timestamp=none "$stage/Diffside.app"
codesign --verify --deep --strict --all-architectures "$stage/Diffside.app"
