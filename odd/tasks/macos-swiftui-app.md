# macOS SwiftUI App and Trash Actions

Build a native macOS 26+ SwiftUI app in an Xcode project consuming `MaCleanerCore`, with shared scan analysis and safe Trash actions at folder and file levels.
Branch: `feat/macos-swiftui-app` (from `dev` @ `b7c8bfa`). Delivery strategy: `ask-on-risk` (forecast: ~900 authored lines across 3 work units). Runners: `swift test`, `xcodebuild build`.

## Specs

### S1 — Shared core cache analysis

Extract the shared scan-analysis logic from `ScanRunner` (`Sources/MaCleanerCLI/MaCleaner.swift`) into `MaCleanerCore`:
- Default top-level `Homebrew` exclusion (configurable exclusion set in core).
- Optional activity metadata reading and `protectRecent` filtering.
- Folder grouping with total logical byte size, file count, sorted lowercased file extensions (including `(no extension)` and files directly under cache root), and deterministic folder ordering.
- Sorted and deduplicated unreadable path reporting.
- Refactor `ScanRunner` to delegate to `MaCleanerCore` while preserving exact existing CLI output, exit codes, and warnings (all existing CLI tests pass and differential check vs `dev` shows zero regressions).

### S2 — Safe Trash service in `MaCleanerCore`

> "Ya quiero incluir acciones de papelera"
> "Diria yo que ambos"

Add `CacheTrasher` to `MaCleanerCore` using `FileManager.trashItem(at:resultingItemURL:)` in production with an injectable seam for deterministic tests:
- Supports trashing individual selected candidate files and trashing all eligible candidate files within a selected folder group.
- Revalidates each file right before trashing:
  - canonical path is strictly inside the canonical cache root directory;
  - target is a regular file and not a symlink (and no symlink escape);
  - target is not under an excluded top-level directory (e.g. `Homebrew`);
  - when `protectRecent` cutoff is active, re-reads activity metadata and skips files that are protected (recent or no usable activity dates); unreadable metadata is reported as failed rather than trashed.
- Never blindly trashes a directory that may contain protected or excluded files; trashes validated candidate files and reports per-item outcomes (`trashed`, `skippedProtected`, `failed`) without aborting the batch on a single failure.

### S3 — Native macOS SwiftUI Xcode app (`MaCleanerApp`)

> "y luego miramos para hacerle una interfaz grafica"
> "Hagamoslo con el 2"

Create an Xcode project at `MaCleanerApp/MaCleanerApp.xcodeproj` consuming the local SwiftPM library `MaCleanerCore`:
- Targets macOS 26.0+, Swift 6, with App Sandbox disabled (`ENABLE_APP_SANDBOX = NO`) so it can inspect and move user cache files under `~/Library/Caches` to Trash.
- Uses an `@Observable` `@MainActor` ViewModel decoupled from SwiftUI views and injectable for unit testing.
- Uses `NavigationSplitView`:
  - **Toolbar**: scan/refresh button, recency-protection toggle and day count (`>= 1`), progress indicator, and total candidate size summary.
  - **Sidebar**: cache folders ordered by total logical size descending (with direct root files group when present), showing file count, formatted size, and extensions, plus a folder-level Trash action for eligible candidate files.
  - **Detail view**: candidate file list for the selected folder with filename/relative path, size, last access date, and last opened date; multi-selection; Trash action for selected files with explicit confirmation dialog (showing file count and total bytes to move to Trash and clarifying protected files remain untouched); status display for protected count, unreadable paths, and last Trash result/errors.

### S4 — Verification and documentation

- `swift test` passes all `MaCleanerCoreTests` and `MaCleanerCLITests`.
- Differential CLI check against `dev` (`b7c8bfa`) confirms unchanged CLI behavior.
- `xcodebuild build` succeeds for `MaCleanerApp` using installed Xcode 27.3.
- Independent read-only verifier inspects the high-risk `CacheTrasher` and shared-core changes.
- Update `README.md` with build/run instructions for the macOS SwiftUI app.

## Tasks

- T1 — S1 — inline — status: done — Extract shared cache analysis into `MaCleanerCore` and refactor `ScanRunner` (Risk: item 3 shared CLI behavior) — commit: `a20f247` (RED observed, GREEN 26/26 tests)
- T2 — S2 — inline — status: done — Implement `CacheTrasher` with safety revalidation and isolated tests (Risk: item 1 filesystem mutation via Trash; dedicated commit) — commit: `2aa7455` (RED observed, GREEN 31/31 tests)
- T3 — S3 — inline — status: done — Create `MaCleanerApp` Xcode project, SwiftUI `NavigationSplitView` UI, and `@Observable` ViewModel (Risk: item 5 new Xcode target) — commit: `0186fce` (`plutil -lint`, `xmllint`, Swift 6 `swiftc` compile + link OK; `xcodebuild` blocked locally by missing `xcodebuild -runFirstLaunch` CoreSimulator plugin)
- T4 — S1-S4 — inline + independent verifier — status: done — Full `swift test` (34/34), CLI differential check vs `b7c8bfa`, `README.md` (`f42bee2`), independent verifier recheck (`d601cdb`: S1/S2/S3 met), and `xcodebuild -project MaCleanerApp/MaCleanerApp.xcodeproj -scheme MaCleanerApp -configuration Debug build` (`** BUILD SUCCEEDED **`)

## Log

- L1 (2026-12-30) — User request sequence:
  - "Si, y luego miramos para hacerle una interfaz grafica"
  - "Ya quiero incluir acciones de papelera"
  - "Diria yo que ambos"
  - "Hagamoslo con el 2"
  - "Si, me parece, dale"
- L2 (2026-12-30) — PR #3 (`fix/activity-metadata-reliability` -> `dev`) verified merged (`b7c8bfa`). Created branch `feat/macos-swiftui-app` from updated `dev`.
- L3 (2026-12-30) — T1 completed in `a20f247` (+454/-88): extracted `CacheAnalyzer`, `CacheAnalysis`, `CacheFolderGroup`, and `CacheCandidate` to `MaCleanerCore`, refactored `ScanRunner` to delegate without changing CLI contracts. Observed RED on `CacheAnalysisTests`, then GREEN 26/26 (`MaCleanerCoreTests` 15/15, `MaCleanerCLITests` 11/11).
- L4 (2026-12-30) — T2 completed in dedicated high-risk commit `2aa7455` (+520): implemented `CacheTrasher` with canonical cache-root containment, ancestor/leaf symlink rejection, excluded top-level directory guard, TOCTOU `protectRecent` revalidation, partial-failure accounting, and folder/file entry points. Observed RED on `CacheTrasherTests`, then GREEN 31/31 (`MaCleanerCoreTests` 20/20, `MaCleanerCLITests` 11/11).
- L5 (2026-12-30) — T3 completed in `0186fce` (+1054): created `MaCleanerApp/MaCleanerApp.xcodeproj` consuming local `MaCleanerCore` (macOS 26.0+, Swift 6, `ENABLE_APP_SANDBOX = NO`), `@Observable @MainActor CacheCleanerViewModel`, and `NavigationSplitView` `ContentView` supporting folder-level and file-level Trash with confirmation dialogs. Verified `plutil -lint`, `xmllint`, and full Swift 6 `swiftc` compile + link against `MaCleanerCore`. Observed `xcodebuild` blocked locally because Xcode first-launch components (`CoreSimulator.framework`) are not installed (`xcodebuild -runFirstLaunch`).
- L6 (2026-12-30) — Differential CLI check (`b7c8bfa` vs `HEAD`) passed byte-for-byte on `scan`, `scan --details`, `scan --protect-recent 30`, `scan --protect-recent 30 --details`, and `scan --help`. Updated `README.md` in `f42bee2`.
- L7 (2026-12-30) — Independent read-only verifier (`f7baca58-af4b-400f-9185-b215b58f634c`) reviewed `b7c8bfa..f42bee2`: S1 met, flagged B1 (`CacheTrasher` trusting stale `URLResourceValues` cache on `NSURL`-bridged `URL`s), B2 (missing toolbar candidate size summary in `ContentView`), and B3 (`xcodebuild` exit 70 due to missing host `CoreSimulator.framework`). Fixed B1 + B2 and added verifier's 3 regression probes in `d601cdb`. Scoped recheck confirmed B1 & B2 resolved (S1/S2/S3 met; 34/34 tests pass; Swift 6 compile + link passes). S4 remains pending solely on host `xcodebuild -runFirstLaunch` / `xcodebuild build`.
- L8 (2026-12-30) — User completed Xcode first launch. Executed `xcodebuild -project MaCleanerApp/MaCleanerApp.xcodeproj -scheme MaCleanerApp -configuration Debug -derivedDataPath "$SCRATCH/DerivedData" build` (16s, exit 0): `** BUILD SUCCEEDED **`. Committed `Package.resolved` for Xcode workspace and closed T4 (S1-S4 all met).
