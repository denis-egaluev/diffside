#!/bin/bash
set -euo pipefail
# Always load the selector beside the trusted verifier, even in a different tree.
source "$(dirname "$0")/../clt-sources.sh"
{
    printf 'DiffsideCore\0%s\0' "${core_sources[@]}"
    printf 'DiffsideReview\0%s\0' "${review_sources[@]}"
    printf 'Diffside\0%s\0' "${app_sources[@]}"
    printf 'diffside-mcp\0%s\0' "${mcp_sources[@]}"
}
