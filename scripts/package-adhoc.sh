#!/bin/bash
# Run from the tagged checkout, even when this script comes from a newer workflow.
set -euo pipefail
fail() { echo "Diffside: $*" >&2; exit 1; }
version=$(./scripts/release-version.sh Info.plist)
[[ ${1:-} == "v$version" ]] || fail "Expected tag v$version."
app=.build/Diffside.app
[[ -d "$app" && ! -L "$app" ]] || fail "Run ./build.sh universal first."
out=".build/adhoc-$version"
[[ ! -e "$out" && ! -L "$out" ]] || fail "Refusing to overwrite $out."

stage=$(mktemp -d .build/adhoc.XXXXXXXX)
trap 'rm -rf -- "$stage"' EXIT
mkdir "$stage/files"
archive="Diffside-$version.zip"
ditto -c -k --norsrc --keepParent "$app" "$stage/files/$archive"

# Verify the actual download, including Intel slices on an Apple silicon runner.
ditto -x -k "$stage/files/$archive" "$stage/check"
bundle="$stage/check/Diffside.app"
plist="$bundle/Contents/Info.plist"
[[ $(plutil -extract CFBundleIdentifier raw "$plist") == local.diffside.mac ]] || fail "Expected the release app."
[[ $(./scripts/release-version.sh "$plist") == "$version" ]] || fail "App version does not match $1."
[[ $(plutil -extract CFBundleVersion raw "$plist") == "$(plutil -extract CFBundleVersion raw Info.plist)" ]] || fail "Wrong build number."
cmp LICENSE "$bundle/Contents/Resources/LICENSE"
cmp BRANDING.md "$bundle/Contents/Resources/BRANDING.md"
codesign --verify --deep --strict --all-architectures "$bundle"
# Manual workflow runs may package tags that predate Sparkle.
if plutil -extract SUFeedURL raw Info.plist >/dev/null 2>&1; then
    cmp Sparkle-LICENSE.txt "$bundle/Contents/Resources/Sparkle-LICENSE.txt"
    sparkle="$bundle/Contents/Frameworks/Sparkle.framework/Versions/Current"
    for binary in Sparkle Autoupdate Updater.app/Contents/MacOS/Updater; do
        [[ -x "$sparkle/$binary" ]] || fail "Missing Sparkle executable: $binary."
        for arch in arm64 x86_64; do xcrun lipo "$sparkle/$binary" -verify_arch "$arch"; done
    done
    otool -L "$bundle/Contents/MacOS/Diffside" | grep -F '@rpath/Sparkle.framework/' >/dev/null
fi
for name in Diffside diffside-mcp; do
    binary="$bundle/Contents/MacOS/$name"
    [[ -x "$binary" ]] || fail "Missing executable: $name."
    for arch in arm64 x86_64; do
        xcrun lipo "$binary" -verify_arch "$arch" || fail "$name is missing $arch."
        signature=$(codesign --display --verbose=4 --arch "$arch" "$binary" 2>&1)
        grep -Fxq 'Signature=adhoc' <<< "$signature" || fail "Expected ad hoc signing for $name ($arch)."
    done
done
(
    cd "$stage/files"
    shasum -a 256 "$archive" > "$archive.sha256"
    shasum -a 256 -c "$archive.sha256"
)
mv "$stage/files" "$out"
echo "Verified universal app and checksum in $out"
