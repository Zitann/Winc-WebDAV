# WebDAV Sync

English · [简体中文](README.zh-CN.md)

Sync Winc settings and installed plugins between Windows, macOS, and Linux computers using a private WebDAV folder. Click **Sync Now** to check for changes; the plugin decides whether to upload or download.

## Requirements

- Winc 0.3.978 or later. Windows uses Windows PowerShell 5.1. macOS and Linux use existing `perl` (with its standard JSON and ZIP modules), `curl`, and `pgrep`. Some Linux installations do not ship all these tools. The plugin does not install them and does not require PowerShell 7.
- An existing HTTPS WebDAV folder with read and write access. The plugin supports HTTP Basic authentication and anonymous access. To replace an existing snapshot, the server must return a strong ETag and support conditional writes.

## Install and configure

1. In **Settings → Plugins**, install from the `plugins/webdav` folder of this repository, enable the plugin, and approve the process permissions. No separate script is needed.
2. In the plugin settings, enter the URL of the existing **parent folder** and your credentials, if required. Do not append `Winc/` to the URL: the plugin creates that subfolder on the first upload.
3. Select **Sync settings**, **Sync plugins**, or both. The plugin stores them separately as `Winc/winc-settings-v1.zip` and `Winc/winc-plugins-v1.zip`.

## Sync and resolve conflicts

Open a document and click **Sync Now** in the status bar, or search for **Sync Now** in the command palette. The status bar button requires an open document in Winc 0.3.978. Sync runs on demand in local windows, not on a schedule.

For each selected category, the plugin uploads local-only changes and downloads remote-only changes. If neither side changed, it does not write anything. To apply a downloaded snapshot, close Winc completely, run the command shown in the sync result in an external PowerShell window on Windows or in a terminal on macOS and Linux, then reopen Winc.

If both sides changed, or the first sync finds a different remote snapshot, the plugin saves both copies locally without overwriting either side. Follow the result to use the remote copy, or keep the local copy and click **Sync Now** again. The plugin does not merge individual settings or plugins.

## What syncs

The plugin uses Winc’s default data directory: `%APPDATA%\winc` on Windows, `~/Library/Application Support/winc` on macOS, and `$XDG_CONFIG_HOME/winc` on Linux (default `~/.config/winc`). Portable installations are not supported.

- **Settings:** portable preferences such as common editor and interface options, themes, and keymap selection, from `config.json`.
- **Plugins:** installed plugin files and their enabled states, from `plugins/` and the configuration file. Restoring replaces plugins with matching IDs and keeps plugins that exist only on the target computer.
- **Not included:** this plugin itself, WebDAV credentials, other plugins' private settings, development plugin paths, custom LSP commands, or caches. Install any required runtimes separately on each computer. Snapshots do not carry Unix executable permissions; reinstall plugins with platform-specific executables on the target computer.

Use a private WebDAV folder you control. HTTPS protects data in transit, but snapshots are not separately encrypted. Plugin files are copied as-is, so do not store credentials in plugin directories or restore snapshots from untrusted sources. Before restoring, the plugin backs up the local configuration and any replaced plugins in a `webdav-backup-*` folder inside the Winc data directory.

## License

[MIT](LICENSE)
