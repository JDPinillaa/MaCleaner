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
        if let folderDisplayName {
            "Move \(candidates.count) candidate file\(candidates.count == 1 ? "" : "s") from \(folderDisplayName) to Trash?"
        } else {
            "Move \(candidates.count) selected file\(candidates.count == 1 ? "" : "s") to Trash?"
        }
    }

    var message: String {
        let sizeText = CacheAnalyzer.formatByteCount(totalBytes)
        return "\(sizeText) will be moved to macOS Trash. Protected recent files and excluded folders such as Homebrew are never touched, and trashed items can be restored from Trash."
    }
}

@Observable
@MainActor
final class CacheCleanerViewModel {
    typealias AnalyzeOperation = @Sendable (_ protectRecentDays: Int?) throws -> CacheAnalysis
    typealias TrashOperation = @Sendable (_ files: [URL], _ cacheDirectory: URL, _ protectRecentDays: Int?) throws -> CacheTrashReport

    var analysis: CacheAnalysis?
    var selectedFolderID: CacheFolderID?
    var selectedFileIDs: Set<URL> = []
    var protectRecentEnabled: Bool = true
    var protectRecentDays: Int = 30
    var isScanning: Bool = false
    var isTrashing: Bool = false
    var pendingTrashConfirmation: TrashConfirmation?
    var lastTrashReport: CacheTrashReport?
    var errorMessage: String?
    var showingUnreadableSheet: Bool = false

    private let analyzeOperation: AnalyzeOperation
    private let trashOperation: TrashOperation

    init(
        analyzeOperation: @escaping AnalyzeOperation = { protectRecentDays in
            let directory = try CacheAnalyzer.defaultCachesDirectory()
            return try CacheAnalyzer().analyze(
                in: directory,
                includeActivity: true,
                protectRecentDays: protectRecentDays
            )
        },
        trashOperation: @escaping TrashOperation = { files, cacheDirectory, protectRecentDays in
            try CacheTrasher().trash(
                files: files,
                in: cacheDirectory,
                protectRecentDays: protectRecentDays
            )
        }
    ) {
        self.analyzeOperation = analyzeOperation
        self.trashOperation = trashOperation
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

    var selectedCandidates: [CacheCandidate] {
        guard let folder = selectedFolder else { return [] }
        return folder.candidates.filter { selectedFileIDs.contains($0.id) }
    }

    var selectedCandidatesBytes: UInt128 {
        selectedCandidates.reduce(0) { $0 + UInt128($1.file.byteCount) }
    }

    func displayName(for folder: CacheFolderGroup) -> String {
        folder.folderName ?? "Files directly in Caches"
    }

    func scan() async {
        guard !isBusy else { return }
        isScanning = true
        errorMessage = nil
        let days = effectiveProtectRecentDays
        let operation = analyzeOperation

        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try operation(days)
            }.value
            applyAnalysis(result)
        } catch {
            errorMessage = error.localizedDescription
        }

        isScanning = false
    }

    func requestTrash(for folder: CacheFolderGroup) {
        guard !folder.candidates.isEmpty, !isBusy else { return }
        pendingTrashConfirmation = TrashConfirmation(
            candidates: folder.candidates,
            totalBytes: folder.totalBytes,
            folderDisplayName: displayName(for: folder)
        )
    }

    func requestTrashForSelection() {
        let candidates = selectedCandidates
        guard !candidates.isEmpty, !isBusy else { return }
        pendingTrashConfirmation = TrashConfirmation(
            candidates: candidates,
            totalBytes: selectedCandidatesBytes,
            folderDisplayName: nil
        )
    }

    func requestTrash(for candidate: CacheCandidate) {
        guard !isBusy else { return }
        pendingTrashConfirmation = TrashConfirmation(
            candidates: [candidate],
            totalBytes: UInt128(candidate.file.byteCount),
            folderDisplayName: nil
        )
    }

    func confirmPendingTrash() async {
        guard let confirmation = pendingTrashConfirmation,
              let cacheDirectory = analysis?.directory,
              !isBusy else {
            return
        }
        pendingTrashConfirmation = nil
        isTrashing = true
        errorMessage = nil

        let urls = confirmation.candidates.map(\.file.url)
        let days = effectiveProtectRecentDays
        let operation = trashOperation

        do {
            let report = try await Task.detached(priority: .userInitiated) {
                try operation(urls, cacheDirectory, days)
            }.value
            lastTrashReport = report
            let trashedSet = Set(report.trashed.map(\.originalURL))
            selectedFileIDs.subtract(trashedSet)
            isTrashing = false
            await scan()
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
        if let current = selectedFolderID,
           result.folderGroups.contains(where: { $0.id == current }) {
            selectedFolderID = current
        } else {
            selectedFolderID = result.folderGroups.first?.id
        }
        let validIDs = Set(selectedFolder?.candidates.map(\.id) ?? [])
        selectedFileIDs = selectedFileIDs.intersection(validIDs)
    }
}
