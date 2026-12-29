#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
mode=${1:-release}
scheme=Diffside
configuration=Release
options=(ONLY_ACTIVE_ARCH=YES)
case "$mode" in
    release) ;;
    universal) options=(ONLY_ACTIVE_ARCH=NO 'ARCHS=arm64 x86_64' DIFFSIDE_UPDATES=DIFFSIDE_SPARKLE) ;;
    ui-test|tour-shots|scale|benchmark)
        scheme=DiffsideHarness
        case "$mode" in
            ui-test) configuration=Debug; options+=(DIFFSIDE_DRIVER=WINDOW_CHECKS) ;;
            tour-shots) configuration=Debug; options+=(DIFFSIDE_DRIVER=TOUR_SHOTS) ;;
            scale) options+=(DIFFSIDE_DRIVER=SCALE_TEST) ;;
            benchmark) options+=(DIFFSIDE_DRIVER=BENCHMARK) ;;
        esac ;;
    *) echo "Usage: $0 [release|universal|ui-test|tour-shots|scale|benchmark]" >&2; exit 2 ;;
esac
stage=$(mktemp -d "$PWD/.build/stage.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
app="$stage/Diffside.app"
if [[ "$mode" == release ]] && { [[ "${DIFFSIDE_CLT_ONLY:-0}" == 1 ]] || ! xcodebuild -version >/dev/null 2>&1; }; then
    # Keep local installation available on Macs with just the Command Line Tools.
    ./scripts/build-with-clt.sh "$stage"
else
    destination="platform=macOS,arch=$(uname -m)"
    if [[ "$mode" == universal ]]; then destination="generic/platform=macOS"; fi
    derived="$PWD/.build/Xcode"
    xcodebuild -quiet -project Diffside.xcodeproj -scheme "$scheme" \
        -configuration "$configuration" -destination "$destination" -derivedDataPath "$derived" \
        ENABLE_CODE_COVERAGE=NO "${options[@]}" build
    ditto "$derived/Build/Products/$configuration/$scheme.app" "$app"
fi
codesign --verify --deep --strict --all-architectures "$app"
if [[ "$mode" == universal ]]; then
    for name in Diffside diffside-mcp; do
        for arch in arm64 x86_64; do
            xcrun lipo "$app/Contents/MacOS/$name" -verify_arch "$arch"
        done
    done
fi
# Do not leave an old helper or test-only resources in the output.
target="$PWD/.build/Diffside.app"
if [[ -e "$target" || -L "$target" ]]; then mv "$target" "$stage/previous.app"; fi
mv "$app" "$target"
echo "$target"
