#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
repo=$(mktemp -d "$PWD/.build/scale.XXXXXXXX")
trap 'rm -rf -- "$repo"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.invalid
git init -q -b main "$repo"
(
  cd "$repo"
  for ((n=0; n<50; n++)); do mkdir -p "$(printf "Feature%02d/Sources" "$n")"; done
  for version in 1 2; do
    awk -v version="$version" 'BEGIN {
      for (i=0;i<1000;i++) {
        file = sprintf("Feature%02d/Sources/Source%04d.swift",int(i/20),i)
        for (j=1;j<=192;j++) {
          printf "let source%dLine%d = feature(id: %d, state: %d)\n",i,j,i,(j%3 == 0 ? version : 0) > file
        }
        close(file)
      }
    }'
    if [[ "$version" = 2 ]]; then
      awk 'BEGIN{for(i=0;i<12000;i++) print "let largeLine"i" = 123"}' > Large.swift
      awk 'BEGIN{for(i=0;i<30001;i++) print i}' > OverLimit.txt
      awk 'BEGIN{for(i=0;i<120;i++) printf "%0600d\n",i}' > Wide.txt
      printf '\0abc\0' > Binary.bin
    fi
    git add .
    git commit -q -m "Fixture $version"
    if [[ "$version" = 1 ]]; then git switch -q -c review; fi
  done
)
./build.sh scale
log="$PWD/.build/scale.log"
# Keep the isolated driver in the caller's process group so cancellation and
# timeout also stop the window before the release build replaces this bundle.
FULL_RUN=1 NSUnbufferedIO=YES "$PWD/.build/Diffside.app/Contents/MacOS/DiffsideHarness" "$repo" \
    > "$log" 2> "$PWD/.build/scale.err" || { cat "$log" >&2; exit 1; }
cat "$log"
test "$(tail -1 "$log")" = 'Scale checks passed'
