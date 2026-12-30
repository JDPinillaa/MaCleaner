# MaCleaner

MaCleaner is a macOS cache inspection and cleanup toolkit with a read-only command-line tool (`macleaner`) and a native SwiftUI desktop app (`MaCleanerApp`), both powered by `MaCleanerCore`. The CLI does not delete, move, or modify files; Trash actions are available interactively in the desktop app with explicit confirmation.

## Scan your caches

Requires macOS 26 or later and Swift 6.2 or later to build from source.

```sh
swift run macleaner scan
```

The summary reports the candidate count, total logical size, up to five largest top-level cache folders, and the number of unreadable paths. Each folder row lists the extensions of its candidate files, aggregated recursively, lowercased, and sorted; files without an extension appear as `(no extension)`. Files directly in the cache directory count as a separate group with the same extension reporting. Activity filtering also filters these extension lists. Sizes do not estimate how much disk space a cleanup would free.

MaCleaner skips `~/Library/Caches/Homebrew` in every scan and does not include it in the counts or sizes. Other cache folders, including JetBrains, remain in scope.

To see every candidate's path, size in bytes, and activity dates, plus the individual unreadable paths:

```sh
swift run macleaner scan --details
```

`Last access` is the filesystem access date. `Last opened` is the date reported by Spotlight as last used, when it can be distinguished from the modification date. They are reported separately in UTC; unavailable or ambiguous dates are shown as `unknown`. An unreadable metadata value is not the same as an unavailable date: it is reported as an unreadable path instead.

To exclude files with access or opening activity in the last 30 days, or with neither date available:

```sh
swift run macleaner scan --protect-recent 30
```

Use any positive whole number of days. The filter also works with `--details`. Without it, files are not filtered by activity. An old timestamp is not evidence that a file is safe to delete.

A candidate is a regular file found in the user cache directory, not a recommendation to delete it. The scan skips symbolic links. If a file scan or a requested activity metadata read fails, either mode reports the remaining candidates, warns on standard error, and exits with status 1. The affected file is not counted as a candidate or as protected by the activity filter. The summary reads activity metadata only when `--protect-recent` is present.

Run `swift run macleaner scan --help` for command help.

## macOS SwiftUI App

Open `MaCleanerApp/MaCleanerApp.xcodeproj` in Xcode (macOS 26+ SDK, Swift 6) and run the `MaCleanerApp` scheme.

The desktop app links the local `MaCleanerCore` Swift package and runs without App Sandbox so it can inspect and move user cache files under `~/Library/Caches` to macOS Trash. It lets you browse cache folders sorted by size with their file extensions, inspect individual files and activity dates, toggle recency protection (enabled by default for 30 days), and move either selected files or a folder's eligible candidate files to Trash after explicit confirmation. Before moving each file, `CacheTrasher` revalidates that it is a non-symlink regular file inside `~/Library/Caches`, outside `Homebrew`, and not protected by the active recency filter.

## Development

Run `swift test` to test scanning, shared analysis, `CacheTrasher` safety checks, and CLI output against temporary directories. `MaCleanerCore` handles filesystem scanning, analysis, activity checks, and safe Trash operations without depending on the CLI or UI. `MaCleanerCLI` resolves the current user's cache directory and prints CLI reports. `MaCleanerApp` provides the native SwiftUI interface on top of `MaCleanerCore`.
