#!/bin/bash
# Sign only the verified universal ZIP downloaded from the draft, never the source archive.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "Diffside: $*" >&2; exit 1; }
version=$(./scripts/release-version.sh Info.plist)
[[ "$version" != *-beta ]] || fail "The stable feed does not carry beta versions."
dir=$(cd "${1:?Expected directory with the release ZIP and checksum}" && pwd -P)
archive="Diffside-$version.zip"
[[ ! -e "$dir/appcast.xml" && ! -L "$dir/appcast.xml" ]] || fail "Feed already exists."
stage=$(mktemp -d "$PWD/.build/appcast.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
mkdir "$stage/feed"
cp "$dir/$archive" "$stage/feed/"
cd "$stage/feed"
[[ "$(shasum -a 256 "$archive")" == "$(cat "$dir/$archive.sha256")" ]] || fail "ZIP checksum mismatch."
cd - >/dev/null
ditto -x -k "$stage/feed/$archive" "$stage/check"
app="$stage/check/Diffside.app"
codesign --verify --deep --strict --all-architectures "$app"
plist="$app/Contents/Info.plist"
[[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == local.diffside.mac ]] || fail "Wrong app."
[[ "$(./scripts/release-version.sh "$plist")" == "$version" ]] || fail "Wrong version."
for key in CFBundleVersion SUFeedURL SUPublicEDKey SURequireSignedFeed SURequireFeedBundleIdentifier SUVerifyUpdateBeforeExtraction; do
    expected=$(plutil -extract "$key" raw Info.plist)
    [[ "$(plutil -extract "$key" raw "$plist")" == "$expected" ]] || fail "Unexpected $key."
done
tools=.build/Xcode/SourcePackages/artifacts/sparkle/Sparkle/bin
base="https://github.com/denis-egaluev/diffside/releases"
"$tools/generate_appcast" --account local.diffside.mac --maximum-deltas 0 \
    --download-url-prefix "$base/download/v$version/" --link "$base/tag/v$version" "$stage/feed"
feed="$stage/feed/appcast.xml"
grep -Fq 'sparkle:edSignature="' "$feed" || fail "Missing archive signature."
grep -Fq '<!-- sparkle-signatures:' "$feed" || fail "Missing feed signature."
grep -Fq "url=\"$base/download/v$version/$archive\"" "$feed" || fail "Unexpected archive URL."
mv "$feed" "$dir/appcast.xml"
echo "Prepared $dir/appcast.xml. Verify it before publishing."
