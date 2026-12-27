# Winc WebDAV Sync

English · [简体中文](plugins/webdav/README.zh-CN.md)

Sync Winc settings and installed plugins between Windows, macOS, and Linux using WebDAV.

- [Installation, configuration, and usage](plugins/webdav/README.md)
- [Changelog](plugins/webdav/CHANGELOG.md)
- [MIT License](plugins/webdav/LICENSE)

## Screenshots

Declarative plugin in Winc (click **Sync Now** for one-click sync; open **Resolve Sync Conflict** from the command palette when conflicts are reported):

| | |
| --- | --- |
| **One-click sync with no conflicts** | **Conflict notice with clear next step** |
| ![One-click sync with no conflicts](docs/screenshots/01-decl-synced-toast.png) | ![Conflict notice](docs/screenshots/02-decl-conflict-notice.png) |
| **Resolve Sync Conflict dialog** | **Keep Local, then sync to upload** |
| ![Resolve Sync Conflict dialog](docs/screenshots/03-decl-conflict-dialog.png) | ![Keep Local then upload](docs/screenshots/04-decl-keep-local-result.png) |
| **Use Remote directly (with backup and restart prompt)** | **Finding Resolve Sync Conflict in the command palette** |
| ![Use Remote with backup](docs/screenshots/05-decl-use-remote-result.png) | ![Find Resolve Sync Conflict in command palette](docs/screenshots/06-decl-resolve-command-palette.png) |

For an experimental code-plugin build that opens an automatic picker on conflict, see the [`code-plugin`](https://github.com/Zitann/Winc-WebDAV/tree/code-plugin) branch (not listed on Winc Registry).
