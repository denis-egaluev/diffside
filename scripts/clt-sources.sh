#!/bin/bash
# Sourced from the repository root by build-with-clt.sh and verify.
# Bash 3.2 has no globstar or mapfile. Never follow links out of the source tree.
collect_swift() {
    local entry
    [[ -d "$1" && ! -L "$1" ]] || { echo "Missing or linked source directory: $1" >&2; return 1; }
    for entry in "$1"/*; do
        if [[ -L "$entry" ]]; then continue
        elif [[ -d "$entry" ]]; then collect_swift "$entry"
        elif [[ -f "$entry" && "$entry" == *.swift ]]; then files+=("$entry")
        fi
    done
}

for folder in Packages Packages/DiffsideCore Packages/DiffsideCore/Sources; do
    [[ ! -L "$folder" ]] || { echo "Linked source directory: $folder" >&2; exit 1; }
done
files=()
collect_swift Packages/DiffsideCore/Sources/DiffsideCore
core_sources=("${files[@]}")
files=()
collect_swift Packages/DiffsideCore/Sources/DiffsideReview
review_sources=("${files[@]}")
files=()
collect_swift Shared
shared=("${files[@]}")
collect_swift Sources
app_sources=("${files[@]}")
files=("${shared[@]}")
collect_swift MCP
mcp_sources=("${files[@]}")
