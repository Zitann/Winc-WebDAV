# Winc WebDAV Sync

English · [简体中文](plugins/webdav/README.zh-CN.md)

Sync Winc settings and installed plugins between Windows, macOS, and Linux using WebDAV.

- [Installation, configuration, and usage](plugins/webdav/README.md)
- [Changelog](plugins/webdav/CHANGELOG.md)
- [MIT License](plugins/webdav/LICENSE)

## Screenshots

| | |
| --- | --- |
| **Sync Now in the command palette** | **Synced with no conflicts** |
| ![Sync Now in the command palette](docs/screenshots/01-command-palette-restored.png) | ![Synced with no conflicts](docs/screenshots/02-sync-no-conflict-toast.png) |
| **Keep local version** | **Use remote snapshot directly (with backup, restart Winc to apply)** |
| ![Keep local version](docs/screenshots/04-conflict-keep-local.png) | ![Use remote snapshot](docs/screenshots/05-conflict-restore-remote.png) |

The `code-plugin` branch contains an experimental code-plugin build that opens a conflict picker automatically on sync:

![Automatic conflict picker](docs/screenshots/03-conflict-auto-popup.png)
