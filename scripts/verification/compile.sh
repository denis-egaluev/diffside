#!/bin/bash
set -euo pipefail
exec swiftc -swift-version 6 Packages/DiffsideCore/Sources/DiffsideCore/Git.swift \
    scripts/verification/*.swift -o "$1"
