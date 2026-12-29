# Data and privacy

You can compare local changes without an account or an agent. Diffside reads Git data on your Mac. It doesn’t fetch branches, upload reviews to GitHub, or include an analytics service.

## What stays on this Mac

- **Review history.** `~/Library/Application Support/Diffside/Reviews.sqlite3` stores discussions, drafts, repository paths, branch and commit references, file names, code excerpts, and image annotations. It can also contain image previews for comparing revisions. Treat this database and its companion files as sensitive.
- **Preferences.** The macOS preferences domain `local.diffside.mac` stores settings, tab state, recent projects, reviewed-file marks, and any reviewer thumbnails you save.
- **Git identity.** Diffside reads `user.name` and `user.email` for the active worktree. The Git profile is used for local display. Diffside doesn’t add your Git email or photo to MCP replies.
- **Integration activity.** The `Activity` folder next to the database stores the server version and the time of the last successful tool call for each client.

A review mark stores fingerprints of the file in its comparison and the last reviewed version, the selected change sources and a date. It contains no source text or image data. For verified local files, Diffside computes the Git blob ID in memory to recognize the same contents after staging or restoring a file. Comment anchors still use a SHA-256 digest for local contents.

Older marks lack comparison details. Diffside assigns them to a comparison when the reviewed version matches exactly. If the file has already changed before you upgrade, you may need to review it again to establish a baseline. Existing discussions are preserved.

## When information leaves the app

**Publishing** makes a thread available through the bundled [MCP server](docs/mcp.md). A connected client can request published reviews across worktrees, including paths, code excerpts, image coordinates, and messages. It can open comparisons, create threads, and reply. The MCP tools don’t expose unpublished drafts. A client with separate access to your files may have broader permissions.

The MCP server runs locally over standard input and output. A client may send information to its model provider or retain it in chat history. Check the client’s settings and your organization’s policies before connecting it. Deleting a comment in Diffside cannot recall a copy another application has already read.

**Connecting or disconnecting** registers or removes the server in the client’s user configuration, either directly or through its CLI. Restart the client to pick up a change.

**Checking for app updates** in the universal GitHub download contacts GitHub and its release asset servers. Sparkle sends the app and framework versions in the user agent. The servers see your IP address. Checks include no repository paths, review text or Git identity. System profiling is off. Checks run on request unless you enable background checks in **Settings → General**. Installing an update requires your confirmation.

**Loading a Gravatar** is optional. When you confirm the request, Diffside sends a SHA-256 hash of your normalized Git email to Gravatar. This identifier can be matched to an email address. You can choose a local image instead.

## Retention and removal

During cleanup, Diffside removes published, resolved threads after 90 days without updates. Open discussions and unpublished drafts remain until you remove them. Inactive file marks and recent project entries expire after 90 days. The history keeps up to 1,500 marks and 12 recent folders.

Use the message menu to delete a comment or a thread. Discard drafts from the review panel. Removing the app leaves local data in place.

To remove **all** local reviews, first disconnect the integrations and quit Diffside and any clients running the server. Back up anything you want to keep. Remove the `Diffside` folder under `~/Library/Application Support/` and reset preferences with `defaults delete local.diffside.mac`. This also removes unpublished work, saved tabs, and photo preferences.
