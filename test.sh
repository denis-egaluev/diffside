#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
options=(-scheme DiffsideHarness -testPlan Diffside)
case "${1:-unit}" in
    unit) options=(-scheme Diffside -testPlan Quick) ;;
    ci) options=(-scheme Diffside -testPlan Quick -parallel-testing-enabled NO) ;;
    windows) options+=(-only-testing:DiffsideWindowTests) ;;
    windows-en|previews-ru)
        destination="platform=macOS,arch=$(uname -m)"
        xcodebuild -quiet build-for-testing -project Diffside.xcodeproj "${options[@]}" \
            -destination "$destination" -derivedDataPath "$PWD/.build/Xcode"
        exec python3 -I -B Tests/verification-window.py "$1" "$destination"
        ;;
    ui) options+=(-only-testing:DiffsideUITests) ;;
    all) ;;
    *) echo "Usage: $0 [unit|ci|windows|windows-en|previews-ru|ui|all]" >&2; exit 2 ;;
esac
if [[ -n "${DIFFSIDE_RESULT_BUNDLE:-}" ]]; then
    options+=(-resultBundlePath "$DIFFSIDE_RESULT_BUNDLE")
fi
exec xcodebuild test -project Diffside.xcodeproj "${options[@]}" \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$PWD/.build/Xcode"
