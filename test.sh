#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
options=(-scheme DiffsideHarness -testPlan Diffside)
case "${1:-unit}" in
    unit) options=(-scheme Diffside -testPlan Quick) ;;
    ci) options=(-scheme Diffside -testPlan Quick -parallel-testing-enabled NO) ;;
    windows) options+=(-only-testing:DiffsideWindowTests) ;;
    ui) options+=(-only-testing:DiffsideUITests) ;;
    all) ;;
    *) echo "Usage: $0 [unit|ci|windows|ui|all]" >&2; exit 2 ;;
esac
exec xcodebuild test -project Diffside.xcodeproj "${options[@]}" \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$PWD/.build/Xcode"
