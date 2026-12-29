#!/bin/bash
# Test the embedded Sparkle with a disposable signing key and a local feed.
set -euo pipefail
cd "$(dirname "$0")/.."
temp=$(mktemp -d "$PWD/.build/updates.XXXXXXXX")
cleanup() {
    if [[ -n "${server:-}" ]]; then
        kill "$server" 2>/dev/null || true
        wait "$server" 2>/dev/null || true
    fi
    rm -rf -- "$temp"
}
trap cleanup EXIT
tools=.build/Xcode/SourcePackages/artifacts/sparkle/Sparkle/bin
frameworks="$PWD/.build/Diffside.app/Contents/Frameworks"
swiftc -swift-version 6 -F "$tools/../Sparkle.xcframework/macos-arm64_x86_64" -Xlinker -rpath -Xlinker "$frameworks" \
    -D DIFFSIDE_SPARKLE Sources/App/AppUpdates.swift Tests/AppcastProbe.swift -o "$temp/probe"
host="$temp/Probe.app"
mkdir -p "$host/Contents" "$temp/feed"
plist="$host/Contents/Info.plist"
cp .build/Diffside.app/Contents/Info.plist "$plist"
build=$(plutil -extract CFBundleVersion raw "$plist")
plutil -replace CFBundleIdentifier -string local.diffside.updatetests "$plist"
python3 - "$temp" <<'PYTHON' &
import http.server
import os
import sys
from pathlib import Path
root = Path(sys.argv[1])
os.chdir(root / "feed")
with http.server.HTTPServer(("127.0.0.1", 0), http.server.SimpleHTTPRequestHandler) as server:
    (root / "port").write_text(str(server.server_port))
    server.serve_forever()
PYTHON
server=$!
for _ in {1..100}; do [[ -s "$temp/port" ]] && break; sleep 0.05; done
base="http://127.0.0.1:$(cat "$temp/port")/"
plutil -replace SUFeedURL -string "${base}appcast.xml" "$plist"
public=$(swift -e '
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedData().write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print(key.publicKey.rawRepresentation.base64EncodedString())
' "$temp/key")
plutil -replace SUPublicEDKey -string "$public" "$plist"
feed="$temp/feed/appcast.xml"
mkdir "$host/Contents/MacOS"
cp "$temp/probe" "$host/Contents/MacOS/Diffside"
codesign --force --sign - "$host"
"$host/Contents/MacOS/Diffside"
archive="$temp/feed/Probe.zip"
ditto -c -k --keepParent "$host" "$archive"
"$tools/generate_appcast" --ed-key-file "$temp/key" --download-url-prefix "$base" "$temp/feed"
signature=$(xmllint --xpath 'string(//enclosure/@*[local-name()="edSignature"])' "$feed")
"$tools/sign_update" --verify --ed-key-file "$temp/key" "$archive" "$signature"
printf 'changed' >> "$archive"
if "$tools/sign_update" --verify --ed-key-file "$temp/key" "$archive" "$signature" >/dev/null 2>&1; then
    echo "Accepted a changed ZIP" >&2
    exit 1
fi

check() {
    plutil -replace CFBundleVersion -string "$1" "$plist"
    actual=$("$temp/probe" "$host")
    echo "Build $1, feed $build: $actual"
    [[ "$actual" == "$2" ]]
}
check "$((build-1))" "available $build"
check "$build" current
check "$((build+1))" current
plutil -replace CFBundleIdentifier -string local.diffside.other "$plist"
check "$((build-1))" rejected
plutil -replace CFBundleIdentifier -string local.diffside.updatetests "$plist"
sed -i '' 's/<title>/<title>Changed/' "$feed"
check "$((build-1))" rejected
