# WebDAV Sync

English · [简体中文](README.zh-CN.md)

Sync Winc settings and installed plugins between Windows, macOS, and Linux using a private WebDAV folder. Click **Sync Now** in the status bar to sync automatically; if a conflict or remote-only change is found, run **Resolve Sync Conflict** to choose between local and remote in a dialog.

## Requirements

- Winc 0.3.978 or later, using only built-in system tools: Windows PowerShell 5.1 and the built-in `curl.exe` on Windows; existing `perl` (with standard JSON, ZIP, and SHA modules), `curl`, and `pgrep` on macOS and Linux. PowerShell 7, Python, Node, and other extra runtimes are not required.
- An existing HTTPS WebDAV folder with read and write access, using HTTP Basic authentication or anonymous access. **A strong ETag is not required:** strong ETags use `If-Match`; without one (or with a weak ETag), the plugin re-reads the remote snapshot and compares its content hash before uploading.

## Install and configure

1. In **Settings → Plugins**, install and enable the plugin, and approve its script-scoped `powershell` or `perl` process permission.
2. Enter the URL of an existing **parent folder** and your credentials (the password is stored in the system keychain). Do not append `Winc/` to the URL: the plugin creates that subfolder on first upload.
3. Select **Sync settings**, **Sync plugins**, or both. Snapshots are stored separately as `Winc/winc-settings-v1.zip` and `Winc/winc-plugins-v1.zip`.

## Sync and resolve conflicts

- Click the status bar button (`winc:sync` icon), press `Ctrl+Alt+Shift+W`, or run **Sync Now** from the command palette. Sync runs on demand in local windows, never on a schedule.
- **No conflict:** changes are uploaded or downloaded automatically and reported in a short localized notification (full log under **Settings → Plugins → Installed → Output Log**).
- **Conflict or remote-only update:** neither side is overwritten, and both snapshots are kept locally. Run **Resolve Sync Conflict** from the command palette or the project menu:
  - Choose **Settings** or **Plugins** in the dialog's scope selector.
  - **Keep Local** keeps your local version; click **Sync Now** again to upload it.
  - **Use Remote** (with confirmation) restores the remote snapshot directly inside Winc after saving a `webdav-backup-*` backup. **Restart Winc afterwards** so the new configuration and plugins are loaded.

> Between **Use Remote** and restarting Winc, do not change settings, or Winc may write its in-memory state back to `config.json`. The plugin does not merge individual settings or plugins and asks you to sync again if local files change while a conflict is pending.

## What syncs

- **Settings:** only whitelisted portable editor and UI settings; credentials, secrets, machine-specific paths, and private settings are excluded.
- **Plugins:** installed plugin folders (excluding `zitann.webdav` itself). Restoring plugins replaces the target plugin folder completely.

## Data and safety

- All requests go only to the `Winc/` subfolder under your configured HTTPS WebDAV URL. Non-HTTPS URLs and embedded URL credentials are rejected.
- Snapshots enforce size and file-count limits, verify entry paths against traversal, and reject symlinks and junctions.
- Every restore backs up replaced targets to `webdav-backup-<timestamp>-<id>` first and rolls back on failure.

## Variants

For the code-plugin variant with automatic conflict popups after a single click (not listed on Winc Registry), see the `code-plugin` branch of this repository. This `main` branch and the Registry listing are fully declarative.

## License

MIT
