# Release notes

## 0.3.0

- In the universal app from GitHub Releases, choose **Diffside → Check for Updates…** to find and install the next stable release. Turn on optional background checks in **Settings → General → App Updates**. Installation requires your confirmation.
- Sparkle verifies the signed release feed and checks the signature of the downloaded ZIP before extraction. Diffside sends no project or review data with update checks.

### Upgrading from 0.1.0 Beta or 0.2.0

Quit Diffside and replace the old app once using `Diffside-0.3.0.zip`. Earlier versions do not have the updater. Homebrew users should keep using `brew update` and `brew upgrade --cask denis-egaluev/tap/diffside`. Restart connected clients after updating. Reviews and drafts stay on this Mac.

Requires macOS 15 or later and Apple Command Line Tools. The universal app is ad hoc signed and has not been notarized by Apple. See [installation instructions](README.md#install).

## 0.2.0

Diffside now keeps your place more reliably when you switch comparisons, revisit a local edit or search a large file.

- If a private draft cannot be saved, Diffside keeps the current comparison and text in place. Retry the action after the storage issue clears.
- **Reviewed** follows local file contents. Saving an unchanged file keeps its mark. Editing it clears the mark, and restoring the reviewed contents brings it back.
- Image comparisons distinguish preview pixels from original pixels in zoom labels and difference counts.
- Large searches run in the background. Switching files or typing a new query cancels the previous search.
- The welcome screen and comment controls have improved accessibility labels.
- MCP client discovery handles large configurations. The server pages published threads more efficiently and responds to other requests while a comparison opens.

### Upgrading from 0.1.0 Beta

Requires macOS 15 or later and Apple Command Line Tools. Existing reviews, drafts and MCP tool names remain compatible. Quit Diffside before upgrading and restart connected clients afterwards. Use [Homebrew or replace the app from the ZIP](README.md#update-or-uninstall). The universal app is ad hoc signed and has not been notarized by Apple.

## 0.1.0 Beta

The first public beta of Diffside for macOS.

- Review a branch, a single commit or local changes in a unified or split view. Mark files as reviewed and return to the same place in each tab.
- Discuss specific lines, ranges and images with a coding agent over MCP. Save private drafts, publish threads and compare fixes with the original code.
- Compare images side by side, highlight changed pixels or use a swipe divider. Pin a comment to a point or rectangle.
- Use the English or Russian interface. Follow your Xcode theme and font or choose your own.

### Before installing

You need macOS 15 or later and current Apple Command Line Tools. The [Homebrew cask](README.md#install) builds locally. Quit Diffside before upgrading and restart MCP clients afterwards. The app uses a local ad hoc signature, so macOS may ask for permissions again after an update.

### Beta limitations

Diffside reads local Git refs. Fetch remote updates with your Git client. A connected client can access published threads from any of your projects. See [Privacy](PRIVACY.md). Live updates require a running client that watches for new comments.
