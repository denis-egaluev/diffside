<p align="center">
  <img src="docs/images/icon.png" width="92" alt="">
</p>
<h1 align="center">Diffside</h1>
<p align="center"><strong>Review your coding agent’s changes on your Mac.</strong><br>
Compare branches, leave feedback on code or images, and check the fix in the same thread.</p>
<p align="center">
  <a href="#install">Install</a> ·
  <a href="#review-with-an-agent">Connect an agent</a> ·
  <a href="https://github.com/users/denis-egaluev/projects/3/views/1">Backlog</a> ·
  <a href="CONTRIBUTING.md">Contribute</a> ·
  <a href="README.ru.md">Русский</a>
</p>

![A reviewer asks for reading time to round up, compares the fix and marks an area on a map](docs/images/demo-en.gif)

<p align="center"><sub>0.3.0 · macOS 15+ · Apple silicon and Intel · English and Russian</sub></p>

## Install

### Homebrew

You’ll need Homebrew 7 and Apple’s Command Line Tools.

```sh
brew install --cask denis-egaluev/tap/diffside
```

Homebrew verifies the source archive, builds the app and MCP server locally, then installs **Diffside.app** in Applications. Give the first build a few minutes. Open the app in Finder or run `diffside .` from a Git repository.

### Prebuilt app

Download `Diffside-<version>.zip` from [Releases](https://github.com/denis-egaluev/diffside/releases), unzip it and drag **Diffside.app** to Applications. The same ZIP works on Apple silicon and Intel. You’ll need Apple’s Command Line Tools for Git.

The download is ad hoc signed and hasn’t been notarized by Apple. macOS may block the first launch. Check the ZIP against its `.sha256` file and read [Apple’s guidance](https://support.apple.com/en-us/102445) before opening it.

<details>
<summary>Requirements, manual installation and troubleshooting</summary>

Run `xcode-select --install` if you need the Command Line Tools. Building from source with Homebrew or a Git checkout requires Swift 6. Only Homebrew installs the `diffside` and `diffside-mcp` commands on your PATH. You can override the Homebrew destination with `--appdir`.

To install from a checkout into `~/Applications`, run

```sh
git clone https://github.com/denis-egaluev/diffside.git
cd diffside
./install.sh
```

From a repository, run `open -a "$HOME/Applications/Diffside.app" .`. To switch installations, disconnect your clients in **Settings → Integrations**, quit the old app and move it to the Trash. Connect clients once from the new copy. See [migration notes](docs/releases.md#migration) for the early preview formula.

If `diffside` opens another program, check `type -a diffside`. Run `"$(brew --prefix)/bin/diffside" .` to select the Homebrew launcher explicitly.

</details>

## Review a change

On first launch, [green pluses and red minuses form the equals sign](docs/images/welcome.gif) in the Diffside icon. With Reduce Motion enabled in macOS, you’ll see the welcome screen right away.

Open a repository with **⌘O**. Choose a base and a branch, or review local work before committing. Diffside reads local Git data. You can review changes offline, without an account or a connected agent.

| What you want to do | How |
| --- | --- |
| Review one task at a time | Open each repository or worktree in its own tab with **⌘T**. |
| See what changed | Open **All Changes** beside the branches to show only branch commits or only local changes. Press **⌘1** for a unified view or **⌘2** for side by side. |
| Show or hide discussions | Click **Review** at the far right of the [toolbar](docs/images/review-toolbar.png) or press **⌥⌘R**. The number shows how many threads are open. |
| Keep your place | Mark a file reviewed and move on with **⇧V**. Choose **Unreviewed** to see what’s left. |
| Compare images | Put images side by side, highlight changed pixels or drag the divider. Click a point or draw a rectangle to comment. |

In both [light](docs/images/reviewed-files-light.png) and [dark](docs/images/reviewed-files-dark.png) mode, the sidebar dims each reviewed file’s icon and shows its name, line counts and checkmark in gray.

In the same comparison, saving a local file without changing its contents keeps the **Reviewed** checkmark. After a refresh, an edit clears the checkmark and restoring the reviewed contents brings it back. If Diffside can’t verify a file, for example because it exceeds the size limit, it stays unreviewed.

Click the filter button next to file search or open **Compare → File Filters**. **Unreviewed** includes two groups. **[Changed Since Review](docs/images/changed-since-review-en.png)** shows files edited since you last marked them reviewed, with or without comments. **No Review History** shows files without a saved mark in this comparison.

Opening a file keeps it in the list for another pass. Mark it again or restore its last reviewed version to remove it. The editor still shows changes against the selected base. The filter button is highlighted while a filter is active. Choose **All Files** to clear it and keep your search and comparison sources.

Diffside remembers the last reviewed version per file, comparison and worktree across restarts. It keeps up to 1,500 marks. Inactive marks expire after 90 days. [Review marks contain no source text.](PRIVACY.md#what-stays-on-this-mac)

![A split comparison in PaperTrail with a question on lines 5–6 and an agent reply](docs/images/review.png)

<details>
<summary>What’s included in a comparison?</summary>

**Branch Commits** compares the target branch with the merge base. **Local Changes** starts at `HEAD`. **All Changes** includes both branch commits and local edits. Diffside doesn’t fetch remote branches.

By default, both views that include local work show staged and unstaged changes, including untracked files that Git doesn’t ignore. To limit local work to staged changes, turn off **[Diffside → Settings → General → Show unstaged changes](docs/images/unstaged-setting-en.png)**. Branch commits remain visible in **All Changes**.

If you edit a file after staging it, the sidebar lists it once. Use the arrows beside **[Part 2 of 2](docs/images/partial-staging-en.png)** below the diff or press **J** and **K** to review each part, even if the second edit undoes the first. Branch edits to the same staged path come first in **All Changes**. Review marks and comments belong to the part you’re viewing. The file counts as reviewed once you’ve marked all its parts.

For large images, **Difference** counts changed pixels in scaled-down previews. Hover over the count to see how many pixels Diffside compared. **Preview (100%)** enlarges the preview to the original dimensions. Small changes can still go undetected.

<img src="docs/images/preview-en.png" width="580" alt="Difference shows the changed preview pixels and the Preview (100%) zoom label on a sample map.">

To try the sample map, run `./Tests/image-demo.sh "$PWD/.build/Diffside-Image-Demo" en` in a Diffside checkout. Open the generated folder with **⌘O** and compare `saved-route` with `main`.

</details>

## Review with an agent

1. Open **Diffside → Settings → Integrations**. Connect your MCP client and restart it. Diffside supports Codex, Claude Code, Cursor and [other clients](docs/mcp.md).
2. Click a line number or drag across a range. In [side-by-side view](docs/images/inline-lines-en.png), `L2` marks line 2 on the left and `R2` marks line 2 on the right. Ranges use the same prefix, as in `R2–4`. Keep a draft private or press **⌘↩** to publish.
3. Ask the agent in your project chat to review the published threads.

   > Check my Diffside comments on this branch. Reply in each thread and leave the fixes for me to review.

4. When the file changes, choose **Compare Versions** to see what changed since your comment. Resolve the thread when you’re satisfied.

**What can a client read?** Published threads across all your projects, including file paths and code snippets. Drafts stay private. Your client may send data to its model provider. [Privacy](PRIVACY.md) · [Watch for new comments](docs/mcp.md#follow-a-conversation)

## Update or uninstall

Restart connected clients after an update so they pick up the new MCP server. Your reviews and drafts stay on this Mac.

- **Prebuilt app, 0.3.0 or later** — choose **Diffside → Check for Updates…**. To check GitHub for stable versions in the background, turn on automatic checks in **Settings → General → App Updates**. By default Diffside checks only on request. You choose when to install.
- **Prebuilt app, 0.1.0 Beta or 0.2.0** — quit Diffside, download the [latest app ZIP](https://github.com/denis-egaluev/diffside/releases/latest) and replace **Diffside.app** in Applications once to get the updater.
- **Homebrew** — quit Diffside and run `brew update` followed by `brew upgrade --cask denis-egaluev/tap/diffside`.
- **Checkout** — quit Diffside and run `git pull --ff-only` followed by `./install.sh`.

Before removing the app, disconnect clients in **Settings → Integrations**. Quit Diffside and run `brew uninstall --cask denis-egaluev/tap/diffside` or move a manual installation to the Trash. Your [local reviews](PRIVACY.md#retention-and-removal) stay on your Mac.

## Contribute

[Report a bug or suggest a feature](https://github.com/denis-egaluev/diffside/issues/new/choose) · [Find a first issue](https://github.com/denis-egaluev/diffside/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22) · [Report a security issue privately](SECURITY.md)

Open [Diffside.xcodeproj](Diffside.xcodeproj) in Xcode 27.3 or later. Choose **Diffside** and **My Mac**. Press **⌘R** to run or **⌘U** for the parallel Quick plan without windows. Use `./test.sh all` to include AppKit window tests. These take focus and leave the system pointer in place. See [Contributing](CONTRIBUTING.md) for the command-line tests and sample projects.

## License

The code and documentation use the [MIT license](LICENSE). Keep the copyright and license notices when redistributing them. You can sell your own builds under a distinct name with your own logo and icon. The [branding policy](BRANDING.md) covers the Diffside name and artwork. Third-party names and logos belong to their owners.
