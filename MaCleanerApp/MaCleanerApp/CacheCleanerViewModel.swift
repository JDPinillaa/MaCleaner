import AppKit
import Foundation
import MaCleanerCore
import Observation

struct TrashConfirmation: Identifiable, Equatable {
    let id = UUID()
    let candidates: [CacheCandidate]
    let totalBytes: UInt128
    let folderDisplayName: String?

    var title: String {
        let singular = candidates.count == 1
        if let folderDisplayName {
            return "¿Mover \(candidates.count) archivo\(singular ? "" : "s") candidato\(singular ? "" : "s") de \(folderDisplayName) a la Papelera?"
        } else {
            return "¿Mover \(candidates.count) archivo\(singular ? "" : "s") seleccionado\(singular ? "" : "s") a la Papelera?"
        }
    }

    var message: String {
        let sizeText = CacheAnalyzer.formatByteCount(totalBytes)
        return "Se moverán \(sizeText) a la Papelera de macOS. Los archivos recientes protegidos y las carpetas excluidas como Homebrew nunca se modifican, y los elementos movidos pueden restaurarse desde la Papelera."
    }
}

@Observable
@MainActor
final class CacheCleanerViewModel {
    static let pageSize = 500
    private static let lazyActivityBatchSize = 25

    typealias AsyncAnalyzeOperation = @Sendable (
        _ includeActivity: Bool,
        _ protectRecentDays: Int?,
        _ onProgress: @escaping @Sendable (CacheScanProgress) -> Void
    ) async throws -> CacheAnalysis
    typealias TrashOperation = @Sendable (
        _ files: [URL],
        _ cacheDirectory: URL,
        _ protectRecentDays: Int?
    ) throws -> CacheTrashReport
    typealias ActivityLoader = @Sendable (_ url: URL) throws -> CacheActivity?

    var analysis: CacheAnalysis?
    var selectedFolderID: CacheFolderID? {
        didSet {
            if selectedFolderID != oldValue {
                selectedFileIDs = []
                searchText = ""
                visibleFileLimit = Self.pageSize
                rebuildSelectedFolderCache()
            }
        }
    }
    var selectedFileIDs: Set<URL> = []
    var searchText: String = "" {
        didSet {
            if searchText != oldValue {
                visibleFileLimit = Self.pageSize
                rebuildFilteredCandidates()
            }
        }
    }
    var visibleFileLimit: Int = CacheCleanerViewModel.pageSize
    var protectRecentEnabled: Bool = true
    var protectRecentDays: Int = 30
    var isScanning: Bool = false
    var isTrashing: Bool = false
    var scanProgress: CacheScanProgress?
    var pendingTrashConfirmation: TrashConfirmation?
    var lastTrashReport: CacheTrashReport?
    var errorMessage: String?
    var showingUnreadableSheet: Bool = false

    private(set) var sortedSelectedFolderCandidates: [CacheCandidate] = []
    private(set) var filteredCandidates: [CacheCandidate] = []
    private(set) var loadedActivities: [URL: CacheActivity] = [:]

    private var selectedFolderCandidatesByID: [URL: CacheCandidate] = [:]
    private var scanTask: Task<Void, Never>?
    private var activityLoadTask: Task<Void, Never>?
    private var scanGeneration: UInt64 = 0

    private let analyzeOperation: AsyncAnalyzeOperation
    private let trashOperation: TrashOperation
    private let activityLoader: ActivityLoader

    init(
        analyzeOperation: @escaping AsyncAnalyzeOperation = { includeActivity, protectRecentDays, onProgress in
            let directory = try CacheAnalyzer.defaultCachesDirectory()
            return try await CacheAnalyzer().analyzeAsync(
                in: directory,
                includeActivity: includeActivity,
                protectRecentDays: protectRecentDays,
                onProgress: onProgress
            )
        },
        trashOperation: @escaping TrashOperation = { files, cacheDirectory, protectRecentDays in
            try CacheTrasher().trash(
                files: files,
                in: cacheDirectory,
                protectRecentDays: protectRecentDays
            )
        },
        activityLoader: @escaping ActivityLoader = { url in
            try CacheActivity.readCandidate(at: url, protectingSince: nil)
        }
    ) {
        self.analyzeOperation = analyzeOperation
        self.trashOperation = trashOperation
        self.activityLoader = activityLoader
    }

    var effectiveProtectRecentDays: Int? {
        protectRecentEnabled ? max(1, protectRecentDays) : nil
    }

    var isBusy: Bool {
        isScanning || isTrashing
    }

    var selectedFolder: CacheFolderGroup? {
        guard let selectedFolderID, let analysis else { return nil }
        return analysis.folderGroups.first { $0.id == selectedFolderID }
    }

    var displayedCandidates: [CacheCandidate] {
        if filteredCandidates.count <= visibleFileLimit {
            return filteredCandidates
        }
        return Array(filteredCandidates.prefix(visibleFileLimit))
    }

    var remainingFilteredCount: Int {
        max(0, filteredCandidates.count - visibleFileLimit)
    }

    var selectedCandidates: [CacheCandidate] {
        guard !selectedFileIDs.isEmpty else { return [] }
        return selectedFileIDs.compactMap { selectedFolderCandidatesByID[$0] }
    }

    var selectedCandidatesBytes: UInt128 {
        var total: UInt128 = 0
        for id in selectedFileIDs {
            if let candidate = selectedFolderCandidatesByID[id] {
                total += UInt128(candidate.file.byteCount)
            }
        }
        return total
    }

    func displayName(for folder: CacheFolderGroup) -> String {
        folder.folderName ?? "Archivos directamente en Caches"
    }

    func activity(for candidate: CacheCandidate) -> CacheActivity? {
        candidate.activity ?? loadedActivities[candidate.id]
    }

    func startScan() {
        guard !isTrashing else { return }
        scanTask?.cancel()
        activityLoadTask?.cancel()
        scanGeneration &+= 1
        let currentGeneration = scanGeneration

        isScanning = true
        scanProgress = nil
        errorMessage = nil

        let days = effectiveProtectRecentDays
        let includeActivity = days != nil
        let operation = analyzeOperation

        final class ProgressThrottle: @unchecked Sendable {
            private let lock = NSLock()
            private var lastReportedAt: ContinuousClock.Instant?

            func shouldReport(_ progress: CacheScanProgress) -> Bool {
                if progress.completedFolders == 0 || progress.completedFolders == progress.totalFolders {
                    return true
                }
                let now = ContinuousClock.now
                lock.lock()
                defer { lock.unlock() }
                if let last = lastReportedAt, now - last < .milliseconds(75) {
                    return false
                }
                lastReportedAt = now
                return true
            }
        }
        let throttle = ProgressThrottle()

        let reportProgress: @Sendable (CacheScanProgress) -> Void = { [weak self] progress in
            guard throttle.shouldReport(progress) else { return }
            Task { @MainActor [weak self] in
                guard let self, self.scanGeneration == currentGeneration else { return }
                self.scanProgress = progress
            }
        }

        scanTask = Task { [weak self] in
            let detached = Task.detached(priority: .userInitiated) {
                try await operation(includeActivity, days, reportProgress)
            }
            do {
                let result = try await withTaskCancellationHandler {
                    try await detached.value
                } onCancel: {
                    detached.cancel()
                }

                guard let self, !Task.isCancelled, self.scanGeneration == currentGeneration else { return }
                self.loadedActivities = [:]
                self.applyAnalysis(result)
                self.isScanning = false
                self.scanProgress = nil
            } catch is CancellationError {
                guard let self, self.scanGeneration == currentGeneration else { return }
                self.isScanning = false
                self.scanProgress = nil
            } catch {
                guard let self, self.scanGeneration == currentGeneration else { return }
                self.errorMessage = error.localizedDescription
                self.isScanning = false
                self.scanProgress = nil
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        scanGeneration &+= 1
        isScanning = false
        scanProgress = nil
    }

    func showMoreFiles() {
        visibleFileLimit += Self.pageSize
        scheduleLazyActivityLoad()
    }

    func requestTrash(for folder: CacheFolderGroup) {
        guard !folder.candidates.isEmpty, !isTrashing else { return }
        pendingTrashConfirmation = TrashConfirmation(
            candidates: folder.candidates,
            totalBytes: folder.totalBytes,
            folderDisplayName: displayName(for: folder)
        )
    }

    func requestTrashForSelection() {
        let candidates = selectedCandidates
        guard !candidates.isEmpty, !isTrashing else { return }
        pendingTrashConfirmation = TrashConfirmation(
            candidates: candidates,
            totalBytes: selectedCandidatesBytes,
            folderDisplayName: nil
        )
    }

    func requestTrash(for candidate: CacheCandidate) {
        guard !isTrashing else { return }
        pendingTrashConfirmation = TrashConfirmation(
            candidates: [candidate],
            totalBytes: UInt128(candidate.file.byteCount),
            folderDisplayName: nil
        )
    }

    func confirmPendingTrash() async {
        guard let confirmation = pendingTrashConfirmation else { return }
        await confirmTrash(confirmation)
    }

    func confirmTrash(_ confirmation: TrashConfirmation) async {
        guard let currentAnalysis = analysis,
              !isTrashing else {
            return
        }
        pendingTrashConfirmation = nil
        cancelScan()
        activityLoadTask?.cancel()
        activityLoadTask = nil
        isTrashing = true
        errorMessage = nil

        let urls = confirmation.candidates.map(\.file.url)
        let cacheDirectory = currentAnalysis.directory
        let days = effectiveProtectRecentDays
        let operation = trashOperation

        do {
            let report = try await Task.detached(priority: .userInitiated) {
                try operation(urls, cacheDirectory, days)
            }.value
            lastTrashReport = report
            let trashedURLs = report.trashed.map(\.originalURL)
            if !trashedURLs.isEmpty {
                let trashedSet = Set(trashedURLs)
                selectedFileIDs.subtract(trashedSet)
                for url in trashedURLs {
                    loadedActivities.removeValue(forKey: url)
                }
                let updated = await Task.detached(priority: .userInitiated) {
                    currentAnalysis.removing(trashedURLs: trashedURLs)
                }.value
                applyAnalysis(updated)
            }
            isTrashing = false
        } catch {
            errorMessage = error.localizedDescription
            isTrashing = false
        }
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func applyAnalysis(_ result: CacheAnalysis) {
        analysis = result
        let targetFolderID: CacheFolderID?
        if let current = selectedFolderID,
           result.folderGroups.contains(where: { $0.id == current }) {
            targetFolderID = current
        } else {
            targetFolderID = result.folderGroups.first?.id
        }

        if selectedFolderID != targetFolderID {
            selectedFolderID = targetFolderID
        } else {
            rebuildSelectedFolderCache()
        }
    }

    private func rebuildSelectedFolderCache() {
        activityLoadTask?.cancel()
        guard let folder = selectedFolder else {
            sortedSelectedFolderCandidates = []
            selectedFolderCandidatesByID = [:]
            filteredCandidates = []
            selectedFileIDs = []
            return
        }

        let sorted = folder.candidates.sorted {
            $0.file.byteCount == $1.file.byteCount
                ? $0.relativePath < $1.relativePath
                : $0.file.byteCount > $1.file.byteCount
        }
        sortedSelectedFolderCandidates = sorted

        var byID: [URL: CacheCandidate] = [:]
        byID.reserveCapacity(sorted.count)
        for candidate in sorted {
            byID[candidate.id] = candidate
        }
        selectedFolderCandidatesByID = byID

        if !selectedFileIDs.isEmpty {
            selectedFileIDs = selectedFileIDs.filter { byID[$0] != nil }
        }
        rebuildFilteredCandidates()
    }

    private func rebuildFilteredCandidates() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            filteredCandidates = sortedSelectedFolderCandidates
        } else {
            filteredCandidates = sortedSelectedFolderCandidates.filter { candidate in
                candidate.relativePath.localizedStandardContains(query)
                    || candidate.extensionLabel.localizedStandardContains(query)
            }
        }
        scheduleLazyActivityLoad()
    }

    private func scheduleLazyActivityLoad() {
        activityLoadTask?.cancel()
        let slice = filteredCandidates.prefix(visibleFileLimit)
        let pendingURLs = slice.compactMap { candidate -> URL? in
            if candidate.activity != nil || loadedActivities[candidate.id] != nil {
                return nil
            }
            return candidate.file.url
        }
        guard !pendingURLs.isEmpty else { return }

        let loader = activityLoader
        let batchSize = Self.lazyActivityBatchSize
        activityLoadTask = Task { [weak self] in
            var index = 0
            while index < pendingURLs.count {
                if Task.isCancelled { return }
                let end = min(index + batchSize, pendingURLs.count)
                let batch = Array(pendingURLs[index..<end])
                index = end

                let detachedBatch = Task.detached(priority: .utility) {
                    var map: [URL: CacheActivity] = [:]
                    map.reserveCapacity(batch.count)
                    for url in batch {
                        if Task.isCancelled { break }
                        if let activity = try? loader(url) {
                            map[url] = activity
                        }
                    }
                    return map
                }
                let results = await withTaskCancellationHandler {
                    await detachedBatch.value
                } onCancel: {
                    detachedBatch.cancel()
                }
                guard let self, !Task.isCancelled else { return }
                if !results.isEmpty {
                    for (url, activity) in results {
                        self.loadedActivities[url] = activity
                    }
                }
            }
        }
    }
}
