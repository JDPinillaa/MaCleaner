# Parallel Scan and macOS GUI Responsiveness

Optimize `MaCleanerCore` scanning/analysis and `MaCleanerApp` UI responsiveness for large real-world `~/Library/Caches` directories (240k+ files, 30+ GB) without weakening any safety guarantees or changing CLI contracts.
Branch: `perf/scan-and-gui-performance` (from `feat/macos-swiftui-app` @ `4b392b1`). Delivery strategy: `ask-on-risk`. Runners: `swift test`, `xcodebuild build`.

## Specs

### S1 — Fast prefetched scanning and parallel core analysis

> "Probando la app desde XCode, la interfaz me parece que esta bien, ahora, funciona bastante lento"
> "Me parece bien, pero hazlo sobre una nueva rama, y haz pr de esta a dev"

Optimize `MaCleanerCore` while preserving 100% of existing CLI outputs, exit codes, and safety semantics:
- Eliminate redundant `url.path(percentEncoded: false)` allocations inside sorting in `CacheScanner`.
- Support prefetching `.contentAccessDateKey` and `.contentModificationDateKey` during directory enumeration in `CacheScanner` (`includeTimestamps: Bool`), avoiding a second `resourceValues` syscall per file during `CacheAnalyzer` activity evaluation (`CacheTrasher` still re-reads fresh uncached URLs at trash time).
- Add `CacheAnalyzer.analyzeAsync(in:includeActivity:protectRecentDays:referenceDate:maxConcurrency:onProgress:)` scanning top-level subdirectories concurrently with bounded `TaskGroup` concurrency, cooperative `Task.checkCancellation()`, live `CacheScanProgress` reporting, and deterministic output matching synchronous `analyze(...)` (identical candidates, folder groups, totals, extensions, protected count, and sorted deduplicated unreadable paths).
- Add `CacheAnalysis.removing(trashedURLs:)` helper in `MaCleanerCore` to incrementally update candidates, folder groups, sizes, and extensions in memory after Trash operations without a full re-scan.

### S2 — Responsive SwiftUI app (`MaCleanerApp`)

Upgrade `CacheCleanerViewModel` and `ContentView` for smooth interaction on 240k+ file caches:
- Use `CacheAnalyzer.analyzeAsync` with live progress (`completedFolders / totalFolders`, discovered size/files), cancellable in-flight scans when toggling protection or changing days, and an explicit Cancel action.
- Avoid global Spotlight IPC when `protectRecentEnabled == false` (`includeActivity: false` during full scan) and lazily load activity dates only for the visible slice of the selected folder in the background.
- Sort detail files by size descending, add instant search filtering and pagination (500 rows per page with "Show More") so massive folders render instantly, while keeping folder-level Trash targeting all eligible candidates in the folder.
- Compute selection counts/bytes in `O(|selected|)` via dictionary lookup instead of linear scans over the full folder.
- Apply incremental in-memory updates (`CacheAnalysis.removing(trashedURLs:)`) after `CacheTrasher` completes instead of re-scanning all of `~/Library/Caches`.

### S3 — Verification

- `swift test` passes all existing + new parity/concurrency/incremental-update tests.
- Differential CLI check against `4b392b1` confirms zero CLI regressions.
- `xcodebuild -project MaCleanerApp/MaCleanerApp.xcodeproj -scheme MaCleanerApp -configuration Debug build` succeeds.
- Real read-only benchmark on `~/Library/Caches` demonstrates measurable speedup.
- Independent read-only verifier reviews concurrency and shared-core changes (Risk items 3 & 4).

## Tasks

- T1 — S1 — inline — status: done — Prefetch timestamps, optimize sorting, add parallel `analyzeAsync` and `CacheAnalysis.removing(trashedURLs:)` with tests (Risk: item 3 shared core + item 4 concurrency) — commit: `521a29e` (RED observed, GREEN 38/38 tests)
- T2 — S2 — inline — status: done — Upgrade `CacheCleanerViewModel` and `ContentView` with progressive cancellable scan, lazy activity loading, pagination/search, O(selected) lookup, and incremental Trash updates — commits: `88a2e94`, `77d8825`
- T3 — S1-S3 — inline + independent verifier — status: done — Full `swift test` (41/41), CLI differential check vs `4b392b1`, zero-warning `xcodebuild build`, real benchmark on `~/Library/Caches`, and independent verifier recheck (`77d8825`: S1/S2/S3 all met, 0 blockers)

## Log

- L1 (2026-12-30) — User feedback and authorization:
  - "Probando la app desde XCode, la interfaz me parece que esta bien, ahora, funciona bastante lento"
  - "Me parece bien, pero hazlo sobre una nueva rama, y haz pr de esta a dev"
- L2 (2026-12-30) — Baseline measurements on real `~/Library/Caches` (194 top-level folders, 241,206 files, 32.03 GB): unfiltered `macleaner scan` took 7.14s; `macleaner scan --protect-recent 30` timed out past 12.00s due to sequential Spotlight IPC + double `resourceValues` syscalls.
- L3 (2026-12-30) — Pushed `feat/macos-swiftui-app` and opened PR #4 targeting `dev` (`https://github.com/JDPinillaa/MaCleaner/pull/4`). Branched `perf/scan-and-gui-performance` from `4b392b1`.
- L4 (2026-12-30) — T1 completed in `521a29e` (+662/-31): eliminated redundant path allocations during sorting, added timestamp prefetching in `CacheScanner` / `CacheActivity`, implemented parallel `CacheAnalyzer.analyzeAsync` with bounded `TaskGroup` concurrency, cancellation, and progress reporting, and added zero-syscall `CacheAnalysis.removing(trashedURLs:)`. Observed RED then GREEN 38/38 (`MaCleanerCoreTests` 27/27, `MaCleanerCLITests` 11/11).
- L5 (2026-12-30) — T2 completed in `88a2e94` (+459/-93): upgraded `CacheCleanerViewModel` and `ContentView` to use `analyzeAsync` with live progress, cancellation, largest-first sort, instant search, 500-row pagination, O(|selected|) selection lookup, lazy activity loading, and incremental Trash updates.
- L6 (2026-12-30) — Real benchmark on `~/Library/Caches` (241,206 files, 32.03 GB) showed `JetBrains` straggling on one core under folder-level Spotlight evaluation (35.02s). Refactored `analyzeAsync` in `3d12d4b` to shard Spotlight evaluation across balanced 512-file chunks and optimized `removing(trashedURLs:)` to URL-set matching: unfiltered `analyzeAsync` dropped from 7.14s -> 2.45s (~2.9x), protected 30d `analyzeAsync` dropped from 35.02s -> 17.25s (and >12s timeout baseline), `removing` took 0.25s.
- L7 (2026-12-30) — Independent read-only verifier (`e6fb4d50-290c-4b65-9d03-0700c75c5472`) flagged 4 blockers on `3d12d4b` (`Task.detached` cancellation swallowing, missing `scanGeneration` bump in `confirmPendingTrash`, post-deletion non-canonical `/var` path matching in `removing`, and unreadable root directory parity in `analyzeAsync`). Fixed all 4 blockers + added regression probes in `77d8825`. Scoped recheck confirmed all 4 blockers resolved: S1/S2/S3 all met, 41/41 `swift test`, 100% identical CLI differential check vs `4b392b1`, and zero-warning `xcodebuild build`.
