# Releasing Diffside

## Universal app on GitHub Releases

Pushing a new version tag such as `v1.2.3` creates a **draft**. A beta tag such as `v1.2.3-beta` publishes a pre-release outside the stable update feed. Complete the [local checks](#prepare-locally) first. The [release workflow](../.github/workflows/release.yml) builds the tagged commit, checks the version against `Info.plist` and runs the installation tests. It checks both the app and the MCP server inside the unpacked ZIP for ad hoc signatures on Apple silicon and Intel. No Apple signing credentials are required. The app is not notarized.

The publish job checks the tag again and uploads `Diffside-<version>.zip` and `Diffside-<version>.zip.sha256`. New beta releases are marked as pre-releases. If a release already exists, the workflow preserves its notes, status and assets. It stops if either file already exists. The Homebrew source archive and tap are managed separately.

To add the app to an existing release, run **Actions → Release macOS app → Run workflow** on `main` and enter the existing tag. The packaging script comes from `main`, so this also works for the first beta. The app and its resources come from the tag. To check a candidate locally, run these commands from the release checkout.

```sh
./build.sh universal
./Tests/updates.sh
./Tests/installation.sh
./scripts/package-adhoc.sh "v$(./scripts/release-version.sh Info.plist)"
```

Inspect the files under `.build/adhoc-<version>/`. After publication, download the ZIP and its checksum into an empty directory and run `shasum -a 256 -c Diffside-<version>.zip.sha256` with the actual version. Unzip the app and verify both languages and MCP on a test Mac.

### Sign and publish a stable release

Starting with 0.3.0, only `./build.sh universal` enables [Sparkle](https://sparkle-project.org/documentation/). The app requests `https://github.com/denis-egaluev/diffside/releases/latest/download/appcast.xml`. Keep the previous release marked latest until the new draft contains the signed feed and both archives. Never upload a beta to this feed. Increase the numeric `CFBundleVersion` for every release. Sparkle uses it to order builds.

Run these commands from the exact tagged checkout after the release workflow succeeds. Use the Mac with the Diffside Ed25519 key in the login Keychain, under Sparkle account `local.diffside.mac`. Back up the key securely. Losing it requires a manual installation to establish a new trust key. Keep it out of Git and CI. The signing tool uses the Sparkle package resolved by the universal build.

```sh
version=$(./scripts/release-version.sh Info.plist)
tag=v$version
dir=.build/draft-$version
mkdir "$dir"
gh release download "$tag" -D "$dir" -p "Diffside-$version.zip" -p "Diffside-$version.zip.sha256"
./scripts/sign-appcast.sh "$dir"
```

Check the output against the tag and the draft ZIP. The feed must have one item with the correct build number, display version, minimum system, bundle identifier, exact GitHub download URL, archive length and signatures. Use a disposable test copy to check the feed with the embedded Sparkle. An equal build should report no update and a smaller build should find this version. Never sign a locally rebuilt substitute for the uploaded archive.

```sh
gh release upload "$tag" "$dir/appcast.xml" .build/source-"$version"/Diffside-*.zip{,.sha256}
```

Review the release notes and verify every draft asset. Publish with `gh release edit "$tag" --draft=false --latest`. Download the feed through the app’s latest URL and compare it with the signed file before updating the tap. Leave previously published files intact.

## Homebrew source releases

Homebrew builds Diffside and its MCP server from a versioned source ZIP on the user’s Mac. Our third-party cask uses Homebrew 7 preflight steps to run `scripts/build-with-clt.sh` in a temporary directory with local ad hoc signing. Homebrew installs the resulting bundle in its configured app directory and manages both command-line links. Preparing a source release requires no signing certificate, Apple submission, GitHub token or CI job.

### Prepare locally

1. Set a new numeric version in `CFBundleShortVersionString` and increment `CFBundleVersion` in `Info.plist`. For a beta, set `DiffsideReleaseChannel` to `Beta`. Remove that key for a stable release. Update both READMEs and [release notes](../CHANGELOG.md). Use a clean checkout of the release commit.
2. Run the tests and package the committed source tree.

```sh
./test.sh all
./Tests/homebrew.sh
./scripts/package-source.sh
```

For version `1.2.3` the last command creates `.build/source-1.2.3/` containing `Diffside-1.2.3-source.zip`, its SHA-256 file and `diffside.rb`. The command creates no tag, release or tap commit and refuses to replace an existing output directory. Review the file list and verify the checksum before distributing anything. Keep these three files together. The ZIP uses the commit timestamp in UTC. Always ship the exact archive paired with the generated cask, since other Git versions or a new commit may change its checksum.

For **0.1.0 Beta**, the bundle version is `0.1.0` and the channel is `Beta`. The tag is `v0.1.0-beta`. Check that the release asset is `Diffside-0.1.0-beta-source.zip`, set the release as a pre-release and verify that `diffside --version` prints `0.1.0 Beta`. The first stable release uses `v0.2.0` with no suffix. Its bundle version is `0.2.0`, build 42, without a channel key.

### Publish a version

Only follow these steps when ready to publish.

1. Push the version tag for the same source commit and wait for **Release macOS app** to finish. For a stable release, [sign the feed and publish the draft](#sign-and-publish-a-stable-release). For a beta, attach the generated source ZIP and checksum to the [GitHub pre-release](https://github.com/denis-egaluev/diffside/releases). Homebrew expects the named asset. GitHub’s automatically generated archives have different names and checksums. Never replace a released archive in place.
2. Verify the download against the generated checksum. Put the matching `diffside.rb` in `Casks/` in [denis-egaluev/homebrew-tap](https://github.com/denis-egaluev/homebrew-tap). The ZIP URL and SHA-256 must change together. Use `./scripts/render-source-cask.sh VERSION SHA256` to regenerate the cask from an existing archive.
3. Run `brew style --cask denis-egaluev/tap/diffside` and `brew audit --cask denis-egaluev/tap/diffside` in a checkout of the updated tap. Publish the tap change only once the archive is reachable.
4. Test a fresh install and an upgrade from the previous release on separate test setups.

```sh
brew install --cask denis-egaluev/tap/diffside
brew list --cask diffside
diffside --version
diffside .
```

Check that Diffside appears in Applications with no extra commands. Verify that `Contents/Resources` includes both `LICENSE` and `BRANDING.md`. Check both languages, Git access and an MCP connection. Quit Diffside and run `brew update` and `brew upgrade --cask denis-egaluev/tap/diffside`. Confirm the new version, existing reviews and agent connection after restarting the client. Uninstall with `brew uninstall --cask denis-egaluev/tap/diffside`. Repeat with a custom `--appdir` and check that an unrelated application at the target path is preserved.

## Migration

Disconnect clients in the old copy before you quit it. If you used the development formula, run `diffside --unlink` only if you created its Finder shortcut, then `brew uninstall --formula diffside`. For a manual install, move the old copy to the Trash. For a local preview cask, uninstall that cask and untap the local preview. The internal 4.x builds predate 0.1.0 Beta and a normal upgrade will not select a lower version. Install the [public cask](../README.md#install) and reconnect clients once. Review data lives outside the app.

## Future Developer ID distribution

Before switching to notarized builds, replace the ad hoc workflow for a new version. Both paths use the same ZIP name. Keep the binary cask separate from the current source cask.

### Prepare a candidate

1. Use a clean checkout of the commit being released. Update `CFBundleShortVersionString` and increment `CFBundleVersion` in `Info.plist` before tagging. Use a unique numeric version such as `1.2.3` and a matching tag such as `v1.2.3`.
2. Run the following in a fresh build directory. Use a Mac with full Xcode, a **Developer ID Application** identity and a configured notarytool Keychain profile. Keep signing keys, credentials and profiles out of Git and pull request builds.

```sh
./test.sh all
./build.sh universal
./Tests/installation.sh
```

3. Check both languages, Git comparisons, image review, draft recovery, replies through MCP, and upgrades with existing local data. Test on Apple silicon and Intel, including the oldest supported macOS version. Check that the release notes cover changes to storage, minimum OS, and MCP compatibility.

### Sign and notarize

Set `SIGNING_IDENTITY` to the signing identity and `NOTARY_PROFILE` to the profile name in your shell. Sign the bundled server first, then the outer app. Follow [Apple’s notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

```sh
app="$PWD/.build/Diffside.app"
codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$app/Contents/MacOS/diffside-mcp"
codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$app"
codesign --verify --deep --strict --all-architectures "$app"
ditto -c -k --keepParent "$app" .build/notarization.zip
xcrun notarytool submit .build/notarization.zip --keychain-profile "$NOTARY_PROFILE" --wait
```

Wait for **Accepted**. Investigate any other result before continuing. Staple the ticket to the app and create the final distribution archive.

```sh
xcrun stapler staple "$app"
./scripts/package-release.sh
```

The script checks the bundle ID, license, branding policy, architectures, signatures, stapled ticket, and Gatekeeper assessment. It writes `Diffside-<version>.zip`, its `.sha256` file, and `diffside.rb` under `.build/release-<version>/`. It refuses to overwrite an existing output directory. The earlier notarization archive lacks the stapled ticket.

The generated Cask is reserved for a future change in distribution. Keep it out of the source tap.
