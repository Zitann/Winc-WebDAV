# WebDAV Sync

English · [简体中文](README.zh-CN.md)

Sync Winc settings and installed plugins between Windows, macOS, and Linux computers using a private WebDAV folder. Click **Sync Now** in the status bar: when there is no conflict it syncs directly; when a conflict is detected, a **picker automatically opens** so you can choose between local and remote without running another command.

## Requirements

- Winc 0.3.602 or later. Both the plugin process and the sync script use only built-in system tools: Windows PowerShell 5.1 and the built-in `curl.exe`; on macOS and Linux, existing `perl` (with its standard JSON and ZIP modules), `curl`, and `pgrep`. PowerShell 7, Python, Node, and other extra runtimes are not required.
- An existing HTTPS WebDAV folder with read and write access, using HTTP Basic authentication or anonymous access. **A strong ETag is not required:** with a strong ETag the plugin uses `If-Match` for conditional writes; without one (or with a weak ETag), it re-reads the remote snapshot and compares its content hash before uploading, so existing remote data is still protected.

## Install and configure

1. In **Settings → Plugins**, install from the `plugins/webdav` folder of this repository, enable the plugin, and approve the process permissions. The plugin process is `scripts/main.ps1` (Windows) or `scripts/main.pl` (macOS / Linux), and the sync scripts are `scripts/sync.ps1` / `scripts/sync.pl`, all installed with the plugin.
2. In the plugin settings, enter the URL of the existing **parent folder** and your credentials, if required. Do not append `Winc/` to the URL: the plugin creates that subfolder on the first upload.
3. Select **Sync settings**, **Sync plugins**, or both. The plugin stores them separately as `Winc/winc-settings-v1.zip` and `Winc/winc-plugins-v1.zip`.

## Sync and resolve conflicts

Open a document and click **Sync Now** in the status bar (`winc:sync` icon), or use `Ctrl+Alt+Shift+W`, for sync with automatic conflict pickers. The **Sync Now** command in the command palette is also available (runs in the background and reports via notifications). Sync runs on demand in local windows, not on a schedule.

> When upgrading from an older version, Winc asks you to re-approve the code plugin's main-process permissions (`codeActivation` and process permissions). Until approved, the status bar button is hidden; approve in **Settings → Plugins** to restore it.

- **No conflict:** a short localized notification reports the result; full output is available in **Settings → Plugins → Installed → Output Log**.
- **Conflict or remote-only update:** a picker opens automatically, listing **Keep Local (upload on next sync)** and **Use Remote (restart Winc to apply)** per affected scope.
  - **Keep Local** takes effect immediately; click **Sync Now** again to upload your local version.
  - **Use Remote** replaces local settings and plugins directly inside Winc, backing up replaced files to `webdav-backup-*` first. **Restart Winc afterwards** so the new configuration and plugins are loaded. Do not change settings between the restore and the restart, or Winc may write its in-memory state back to `config.json`.

Both local and remote copies are kept on disk without overwriting either side. The plugin does not merge individual settings or plugins. If local data changes while a conflict is pending, it asks you to sync again. If a slow network exceeds Winc's 5-second user-action window, it asks you to click the button once more to open the picker.

## What syncs

The plugin uses Winc’s default data directory: `%APPDATA%\winc` on Windows, `~/Library/Application Support/winc` on macOS, and `$XDG_CONFIG_HOME/winc` on Linux (default `~/.config/winc`). Portable installations are not supported.

- **Settings:** portable preferences such as common editor and interface options, themes, and keymap selection, from `config.json`.
- **Plugins:** installed plugin files and their enabled states, from `plugins/` and the configuration file. Restoring replaces plugins with matching IDs and keeps plugins that exist only on the target computer.
- **Not included:** this plugin itself, WebDAV credentials, other plugins' private settings, development plugin paths, custom LSP commands, or caches. Install any required runtimes separately on each computer. Snapshots do not carry Unix executable permissions; reinstall plugins with platform-specific executables on the target computer.

Use a private WebDAV folder you control. HTTPS protects data in transit, but snapshots are not separately encrypted. Plugin files are copied as-is, so do not store credentials in plugin directories or restore snapshots from untrusted sources. Before restoring, the plugin backs up the local configuration and any replaced plugins in a `webdav-backup-*` folder inside the Winc data directory.

## License

[MIT](LICENSE)
