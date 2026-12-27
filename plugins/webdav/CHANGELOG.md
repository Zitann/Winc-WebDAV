# Changelog

## 1.1.0

- Keep the plugin fully declarative (`type: "declarative"`) and move the embedded scripts to `scripts/sync.ps1` (Windows PowerShell 5.1) and `scripts/sync.pl` (macOS/Linux Perl), with script-scoped process permissions and no extra runtime downloads.
- Use the system `curl` for all WebDAV requests on every platform, with a `requires` entry for it. Strong ETags use `If-Match`; servers without a strong ETag (or with weak ETags) re-read the remote snapshot and compare its content hash before uploading instead of aborting.
- Replace long raw command dumps with short localized `notify` messages, and localize common error messages into Chinese with consistent UTF-8 output encoding.
- Add a **Resolve Sync Conflict** dialog (command palette or project menu) to choose the scope and keep local or use remote. **Keep Local** uploads on the next sync; **Use Remote** now restores directly inside Winc with an automatic `webdav-backup-*` backup and a prompt to restart Winc, instead of pasting commands in an external terminal.
- Show a clear notice instead of failing when clicking **Keep Local** or **Use Remote** with no pending conflict or when local files changed meanwhile.
- Switch the status bar icon to built-in `winc:sync` and add Chinese/English localization for the new UI.

## 1.0.0

- Add manual HTTPS WebDAV backup and restore of Winc settings and installed plugins across Windows, macOS, and Linux.
