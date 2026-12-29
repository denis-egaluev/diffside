#!/bin/bash
# Smoke test the signed bundle in an isolated application directory.
set -euo pipefail
cd "$(dirname "$0")/.."
temp=$(mktemp -d "$PWD/.build/install.XXXXXXXX")
trap 'rm -rf -- "$temp"' EXIT
destination="$temp/Test Applications"
app="$destination/Diffside.app"

expect_refusal() {
    if ./install.sh --from-build --app-dir "$1" >"$temp/log" 2>&1; then
        echo "Unexpectedly installed into $1" >&2
        exit 1
    fi
    grep -Fq "$2" "$temp/log" || { cat "$temp/log" >&2; exit 1; }
}

./install.sh --from-build --app-dir "$destination"
codesign --verify --deep --strict "$app"
test -x "$app/Contents/MacOS/Diffside"
test -x "$app/Contents/MacOS/diffside-mcp"
test ! -e "$app/Contents/PlugIns"
test ! -e "$app/Contents/MacOS/diffside-test-mcp"
if [[ ! -e "$app/Contents/Frameworks/Sparkle.framework" ]]; then
    for key in SUFeedURL SUPublicEDKey; do
        if plutil -extract "$key" raw "$app/Contents/Info.plist" >/dev/null 2>&1; then
            echo "Source-only app advertises $key" >&2
            exit 1
        fi
    done
fi
test "$(plutil -extract CFBundleURLTypes.0.CFBundleURLSchemes.0 raw "$app/Contents/Info.plist")" = diffside
# Tool discovery exercises the installed helper without opening the review database.
echo '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' | \
    LLVM_PROFILE_FILE="$temp/helper.profraw" "$app/Contents/MacOS/diffside-mcp" > "$temp/tools.json"
test ! -e "$temp/helper.profraw"
plutil -extract result.tools json -o "$temp/list.json" "$temp/tools.json"
grep -q '"watch_threads"' "$temp/list.json"
# The app, CLI and release asset must identify the same channel.
test "$(./scripts/release-version.sh "$app/Contents/Info.plist")" = "$(./scripts/release-version.sh Info.plist)"
label=$(DIFFSIDE_HOMEBREW_APP="$app" ./scripts/homebrew-launcher.sh --version)
case "$(./scripts/release-version.sh Info.plist)" in
    *-beta) test "$label" = "$(plutil -extract CFBundleShortVersionString raw Info.plist) Beta" ;;
    *) test "$label" = "$(plutil -extract CFBundleShortVersionString raw Info.plist)" ;;
esac
cmp LICENSE "$app/Contents/Resources/LICENSE"
cmp BRANDING.md "$app/Contents/Resources/BRANDING.md"
for lang in en ru; do
    cmp "Resources/$lang.lproj/Localizable.strings" "$app/Contents/Resources/$lang.lproj/Localizable.strings"
    test -s "$app/Contents/Resources/$lang.lproj/Tour/pictures.png"
done

# Replacing the complete bundle also removes obsolete resources.
touch "$app/obsolete"
./install.sh --from-build --app-dir "$destination"
test ! -e "$app/obsolete"
codesign --verify --deep --strict "$app"

mkdir -p "$temp/other/Diffside.app" "$temp/link"
touch "$temp/other/Diffside.app/keep"
ln -s "$app" "$temp/link/Diffside.app"
expect_refusal "$temp/other" "Refusing to replace"
test -f "$temp/other/Diffside.app/keep"
expect_refusal "$temp/link" "Refusing to replace"
test -L "$temp/link/Diffside.app"
expect_refusal "$PWD/.build" "outside the build product"
echo "Local installation, update, MCP, resources and destination checks passed"
