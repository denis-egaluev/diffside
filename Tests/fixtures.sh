#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp=$2
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME="Fixture" GIT_AUTHOR_EMAIL="fixture@example.invalid" GIT_COMMITTER_NAME="Fixture" GIT_COMMITTER_EMAIL="fixture@example.invalid"

case "$1" in
  comments)
    git init -q -b main "$temp/comments"
    (
      cd "$temp/comments"
      seq 1 32 > "Пример файла.swift"
      git add .
      git commit -qm base
      git switch -qc topic
      sed -i '' -e '2s/.*/new two/' -e '3s/.*/new three/' -e '29s/.*/new end/' "Пример файла.swift"
      git commit -qam update
      printf 'one\ntwo\nthree\n' > New.txt
    )
    ;;
  worktrees)
    ./Tests/fixtures.sh git "$temp"
    git -C "$temp/repo" worktree move "$temp/base" "$temp/linked worktree"
    ;;
  git)
    git init -q -b main "$temp/repo"
    git init -q -b main "$temp/empty"
    touch "$temp/empty/new" "$temp/empty/new staged"
    git -C "$temp/empty" add "new staged"
    (
      cd "$temp/repo"
      echo 'let value = 0' > value.swift
      echo 'delete' > delete.txt
      echo 'hello world' > space.txt
      echo 'rename me' > 'old name.txt'
      echo 'initial' > 'literal*'
      echo 'ignored' > .gitignore
      printf '\211PNG\000abc' > icon.png
      git add .
      git commit --quiet -m initial
      git switch -q -c feature
      git mv 'old name.txt' 'new name.txt'
      echo 'let value = 1' > value.swift
      git commit --quiet -am one
      echo 'branch' > change.md
      printf '\211PNG\000new' > icon.png
      git add .
      git commit --quiet -m two
      git worktree add -q "$temp/base" main
      echo 'elsewhere' > "$temp/base/base-only"
      git -C "$temp/base" add .
      git -C "$temp/base" commit --quiet -m upstream
      echo staged > staged.txt
      printf 'diff --git a/value.swift b/value.swift\n+not a boundary\n' > 'другой файл.txt'
      printf 'quoted path\n' > $'tab\tfile'
      touch 'empty staged'
      echo 'let value = 2' > value.swift
      git add .
      echo 'let value = 3' > value.swift
      echo 'hello    world' > space.txt
      echo wildcard > 'literal*'
      printf '\211PNG\000modified' > icon.png
      mkdir папка
      printf 'hello\nworld' > 'папка/новый.txt'
      ln -s value.swift test.link
      touch '[abc].txt' zero ignored $'note\t2'
      printf '\0binary' > binary
      git rm -q delete.txt
    )
    git -C "$temp/repo" write-tree > "$temp/index"
    ;;
  verify-git)
    test "$(git -C "$temp/repo" write-tree)" = "$(cat "$temp/index")"
    test "$(git -C "$temp/repo" branch --show-current)" = feature
    ;;
  images)
    # The window test verifies the Russian trail name after switching from a map to code.
    ./Tests/image-demo.sh "$temp/Trails" ru
    ;;
  previews)
    git init -q -b main "$temp/work"
    cd "$temp/work"
    cp ../before-640.png Original.png
    cp ../before-4096.png Preview.png
    git add .
    git commit -qm base
    git switch -qc change
    cp ../after-640.png Original.png
    cp ../after-4096.png Preview.png
    git commit -qam pixel
    ;;
  index)
    git init -q -b main "$temp/ReaderKit"
    cd "$temp/ReaderKit"
    git config --local user.name "Alex Morgan"
    git config --local user.email "alex@example.invalid"
    mkdir Sources Tests
    cat > Sources/ReadingTime.swift <<'SWIFT'
struct ReadingTime {
  let words: Int

  var minutes: Int {
    words / 200
  }

  var label: String {
    "\(minutes) min"
  }
}
SWIFT
    echo 'let wordsPerMinute = 200' > Sources/Defaults.swift
    git add .
    git commit -qm base
    git switch -qc reading-time
    sed -i '' -e 's|words / 200|max(1, (words + 199) / 200)|' Sources/ReadingTime.swift
    git add Sources/ReadingTime.swift
    git show HEAD:Sources/ReadingTime.swift > Sources/ReadingTime.swift
    ;;
  partial)
    cd "$temp/ReaderKit"
    git rm -q Sources/Defaults.swift
    echo '#expect(ReadingTime(words: 1).minutes == 1)' > Tests/ReadingTimeTests.swift
    git add Tests/ReadingTimeTests.swift
    git show :Sources/ReadingTime.swift | sed -e 's/199/249/' -e 's/200/250/' > Sources/ReadingTime.swift
    echo '#expect(ReadingTime(words: 250).minutes == 1)' >> Tests/ReadingTimeTests.swift
    echo 'let shortRead = ReadingTime(words: 125)' > Sources/Preview.swift
    ;;
  windows)
    work="$temp/work"
    git init -q -b main "$work"
    cd "$work"
    # Keep the developer's Git identity out of discussion screenshots.
    git config --local user.name "Alex Morgan"
    git config --local user.email "alex@example.invalid"
    mkdir -p Sources/Review Sources/Views Tests
    for name in Sources/Review/{Article,Author}.swift Sources/Views/Sidebar.swift Tests/Reader.swift; do
      printf 'struct Article {\n  let minutes = 42\n  let count = 6\n  let name = "sample"\n}\n' > "$name"
    done
    git add .
    git commit -qm base
    git switch -qc reading-time
    for file in Sources/*/*.swift Tests/*.swift; do
      sed -i '' -e 's/42/12/' -e 's/6/10/' "$file"
    done
    git commit -qam review
    awk 'BEGIN{for(i=0;i<180;i++) print "let word" i " = " i}' > Tests/Scroll.swift
    git add .
    git commit -qm "Exercise scrolling"
    ;;
  *) exit 2 ;;
esac
