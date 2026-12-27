# Changelog

## 1.1.0

- Upgrade to a code plugin driven by built-in system interpreters (`powershell` on Windows, `perl` on macOS/Linux), with no extra runtime downloads.
- One click on **Sync Now** now syncs directly when there is no conflict and automatically opens a picker when there is one, removing the separate conflict command and dialog.
- **Use Remote** now restores directly inside Winc with automatic backup and a prompt to restart Winc, instead of copying a command to paste in an external terminal.
- Declare program-level process permissions for `powershell` / `powershell.exe` and `perl` as required by Winc's `main.command` coverage, and list `scripts/sync.ps1` / `scripts/sync.pl` in `main.files` so packages include them. Omit `type` for compatibility with Winc's manifest schema and code-plugin runtime.
- Read the WebDAV password on demand via `winc/getSecret` before each sync and accept both string and `{value}` response shapes.
- Keep UTF-8 output decoding between the bridge process and child scripts (and set UTF-8 output encoding on Windows) so Chinese notifications never appear garbled; localize common error messages into Chinese.
- Keep a declarative `立即同步` command for the command palette alongside the `main:` status bar button and keybinding.

## 1.0.0

- Add manual HTTPS WebDAV backup and restore of Winc settings and installed plugins across Windows, macOS, and Linux.
