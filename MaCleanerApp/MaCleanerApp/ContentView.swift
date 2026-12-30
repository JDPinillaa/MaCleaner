import MaCleanerCore
import SwiftUI

@MainActor
private enum DisplayFormatters {
    static let byteCount: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    static func formatBytes(_ bytes: UInt128) -> String {
        guard bytes != 0 else { return "0 B" }
        if bytes <= UInt128(Int64.max) {
            return byteCount.string(fromByteCount: Int64(bytes))
        }
        return CacheAnalyzer.formatByteCount(bytes)
    }

    static func formatBytes(_ bytes: Int) -> String {
        guard bytes != 0 else { return "0 B" }
        return byteCount.string(fromByteCount: Int64(bytes))
    }
}

struct ContentView: View {
    @Bindable var viewModel: CacheCleanerViewModel

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 280, ideal: 330, max: 440)
        } detail: {
            detail
        }
        .toolbar {
            toolbarContent
        }
        .alert(
            viewModel.pendingTrashConfirmation?.title ?? "",
            isPresented: Binding(
                get: { viewModel.pendingTrashConfirmation != nil },
                set: { if !$0 { viewModel.pendingTrashConfirmation = nil } }
            ),
            presenting: viewModel.pendingTrashConfirmation
        ) { confirmation in
            Button("Cancel", role: .cancel) {
                viewModel.pendingTrashConfirmation = nil
            }
            Button("Move to Trash", role: .destructive) {
                Task { await viewModel.confirmTrash(confirmation) }
            }
        } message: { confirmation in
            Text(confirmation.message)
        }
        .sheet(isPresented: $viewModel.showingUnreadableSheet) {
            unreadableSheet
        }
        .onAppear {
            if viewModel.analysis == nil && !viewModel.isScanning {
                viewModel.startScan()
            }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            if viewModel.isScanning {
                scanProgressHeader
                Divider()
            } else if let analysis = viewModel.analysis {
                summaryHeader(analysis)
                Divider()
            }

            if let analysis = viewModel.analysis {
                if analysis.folderGroups.isEmpty {
                    ContentUnavailableView(
                        "No Cache Candidates",
                        systemImage: "checkmark.circle",
                        description: Text("No eligible cache files matched the current filter.")
                    )
                } else {
                    List(analysis.folderGroups, selection: $viewModel.selectedFolderID) { group in
                        FolderRowView(
                            group: group,
                            displayName: viewModel.displayName(for: group),
                            isBusy: viewModel.isTrashing,
                            onTrash: { viewModel.requestTrash(for: group) }
                        )
                        .tag(group.id)
                        .contextMenu {
                            Button("Move Folder Candidates to Trash…", role: .destructive) {
                                viewModel.requestTrash(for: group)
                            }
                            .disabled(viewModel.isTrashing || group.candidates.isEmpty)
                        }
                    }
                    .listStyle(.sidebar)
                }
            } else if viewModel.isScanning {
                VStack(spacing: 12) {
                    ProgressView()
                    if let progress = viewModel.scanProgress, progress.totalFolders > 0 {
                        Text("Scanning \(progress.completedFolders) of \(progress.totalFolders) folders…")
                            .font(.callout)
                            .monospacedDigit()
                        Text("\(progress.discoveredFiles.formatted()) files · \(DisplayFormatters.formatBytes(progress.discoveredBytes))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } else {
                        Text("Scanning user caches…")
                            .foregroundStyle(.secondary)
                    }
                    Button("Cancel") {
                        viewModel.cancelScan()
                    }
                    .buttonStyle(.bordered)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    "Ready to Scan",
                    systemImage: "magnifyingglass",
                    description: Text("Click Scan to inspect user cache files.")
                )
            }
        }
        .navigationTitle("Cache Folders")
    }

    private var scanProgressHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if let progress = viewModel.scanProgress, progress.totalFolders > 0 {
                    Text("Scanning \(progress.completedFolders)/\(progress.totalFolders) folders")
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                } else {
                    Text("Scanning user caches…")
                        .font(.callout.weight(.medium))
                }
                Spacer()
                Button("Cancel") {
                    viewModel.cancelScan()
                }
                .buttonStyle(.link)
                .font(.caption)
            }

            if let progress = viewModel.scanProgress, progress.totalFolders > 0 {
                ProgressView(
                    value: Double(progress.completedFolders),
                    total: Double(progress.totalFolders)
                )
                Text("\(progress.discoveredFiles.formatted()) candidates · \(DisplayFormatters.formatBytes(progress.discoveredBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.35))
    }

    private func summaryHeader(_ analysis: CacheAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(DisplayFormatters.formatBytes(analysis.totalBytes))
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                Spacer()
                Text("\(analysis.candidates.count.formatted()) files")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                if analysis.cutoffDate != nil {
                    Label("\(analysis.protectedCount.formatted()) protected", systemImage: "shield.checkered")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !analysis.unreadable.isEmpty {
                    Button {
                        viewModel.showingUnreadableSheet = true
                    } label: {
                        Label("\(analysis.unreadable.count.formatted()) unreadable", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                    }
                    .buttonStyle(.link)
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.35))
    }

    private var detail: some View {
        VStack(spacing: 0) {
            if let errorMessage = viewModel.errorMessage {
                statusBanner(
                    title: "Operation failed",
                    message: errorMessage,
                    systemImage: "xmark.octagon.fill",
                    tint: .red
                ) {
                    viewModel.errorMessage = nil
                }
                Divider()
            }

            if viewModel.isTrashing {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Moving files to Trash…")
                        .font(.callout.weight(.medium))
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.blue.opacity(0.08))
                Divider()
            }

            if let report = viewModel.lastTrashReport {
                trashReportBanner(report)
                Divider()
            }

            if let folder = viewModel.selectedFolder {
                folderHeader(folder)
                Divider()
                candidateTable(folder)
                if viewModel.remainingFilteredCount > 0 {
                    Divider()
                    paginationFooter
                }
            } else {
                ContentUnavailableView(
                    "Select a Cache Folder",
                    systemImage: "folder",
                    description: Text("Choose a folder from the sidebar to inspect its candidate files.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func folderHeader(_ folder: CacheFolderGroup) -> some View {
        let selectedCount = viewModel.selectedFileIDs.count
        let selectedBytes = selectedCount > 0 ? viewModel.selectedCandidatesBytes : 0

        return VStack(spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(viewModel.displayName(for: folder))
                        .font(.title3.weight(.semibold))
                    HStack(spacing: 8) {
                        Text(DisplayFormatters.formatBytes(folder.totalBytes))
                            .fontWeight(.medium)
                            .monospacedDigit()
                        Text("•")
                        Text("\(folder.fileCount.formatted()) candidate\(folder.fileCount == 1 ? "" : "s")")
                        if !folder.extensions.isEmpty {
                            Text("•")
                            Text(folder.extensions.joined(separator: ", "))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                if selectedCount > 0 {
                    Button(role: .destructive) {
                        viewModel.requestTrashForSelection()
                    } label: {
                        Label(
                            "Trash Selected (\(selectedCount), \(DisplayFormatters.formatBytes(selectedBytes)))",
                            systemImage: "trash"
                        )
                    }
                    .disabled(viewModel.isTrashing)
                }

                Button(role: .destructive) {
                    viewModel.requestTrash(for: folder)
                } label: {
                    Label("Trash Folder Candidates", systemImage: "trash.fill")
                }
                .disabled(viewModel.isTrashing || folder.candidates.isEmpty)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Filter files or extensions in \(viewModel.displayName(for: folder))…", text: $viewModel.searchText)
                    .textFieldStyle(.plain)
                if !viewModel.searchText.isEmpty {
                    Button {
                        viewModel.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
                Spacer()
                Text("Showing \(viewModel.displayedCandidates.count.formatted()) of \(viewModel.filteredCandidates.count.formatted()) · largest first")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func candidateTable(_ folder: CacheFolderGroup) -> some View {
        let rows = viewModel.displayedCandidates
        return Table(rows, selection: $viewModel.selectedFileIDs) {
            TableColumn("File") { candidate in
                Text(candidate.relativePath)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(candidate.file.url.path(percentEncoded: false))
            }
            .width(min: 220, ideal: 340)

            TableColumn("Extension") { candidate in
                Text(candidate.extensionLabel)
                    .foregroundStyle(.secondary)
            }
            .width(min: 72, ideal: 95, max: 130)

            TableColumn("Size") { candidate in
                Text(DisplayFormatters.formatBytes(candidate.file.byteCount))
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 75, ideal: 95, max: 120)

            TableColumn("Last Access") { candidate in
                let date = viewModel.activity(for: candidate)?.lastAccessedAt
                Text(formatDate(date))
                    .foregroundStyle(date == nil ? .secondary : .primary)
                    .monospacedDigit()
            }
            .width(min: 130, ideal: 155)

            TableColumn("Last Opened") { candidate in
                let date = viewModel.activity(for: candidate)?.lastOpenedAt
                Text(formatDate(date))
                    .foregroundStyle(date == nil ? .secondary : .primary)
                    .monospacedDigit()
            }
            .width(min: 130, ideal: 155)
        }
        .contextMenu(forSelectionType: URL.self) { urls in
            if let first = urls.first {
                Button("Reveal in Finder") {
                    viewModel.revealInFinder(first)
                }
            }
            let matching = rows.filter { urls.contains($0.id) }
            if !matching.isEmpty {
                Divider()
                Button(
                    matching.count == 1 ? "Move File to Trash…" : "Move \(matching.count) Files to Trash…",
                    role: .destructive
                ) {
                    if matching.count == 1, let single = matching.first {
                        viewModel.requestTrash(for: single)
                    } else {
                        viewModel.selectedFileIDs = Set(matching.map(\.id))
                        viewModel.requestTrashForSelection()
                    }
                }
                .disabled(viewModel.isTrashing)
            }
        } primaryAction: { urls in
            if let first = urls.first {
                viewModel.revealInFinder(first)
            }
        }
    }

    private var paginationFooter: some View {
        HStack {
            Text("\(viewModel.remainingFilteredCount.formatted()) more file\(viewModel.remainingFilteredCount == 1 ? "" : "s") in this folder (use search or load more).")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Show \(min(CacheCleanerViewModel.pageSize, viewModel.remainingFilteredCount)) More") {
                viewModel.showMoreFiles()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if let analysis = viewModel.analysis {
            ToolbarItem(placement: .status) {
                Text("\(DisplayFormatters.formatBytes(analysis.totalBytes)) · \(analysis.candidates.count.formatted()) files")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 8)
            }
            .sharedBackgroundVisibility(.hidden)
        }

        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 6) {
                Toggle("Protect recent", isOn: $viewModel.protectRecentEnabled)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(viewModel.isTrashing)
                    .onChange(of: viewModel.protectRecentEnabled) {
                        viewModel.startScan()
                    }

                if viewModel.protectRecentEnabled {
                    Text("\(viewModel.protectRecentDays)d")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 28, alignment: .trailing)
                        .fixedSize()

                    Stepper(
                        "Protection days",
                        value: $viewModel.protectRecentDays,
                        in: 1...365
                    )
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(viewModel.isTrashing)
                    .onChange(of: viewModel.protectRecentDays) {
                        viewModel.startScan()
                    }
                }
            }
            .padding(.horizontal, 8)
            .help("Protect files accessed or opened within the last \(viewModel.protectRecentDays) days, or with no recorded activity dates.")
        }
        .sharedBackgroundVisibility(.hidden)

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            Button {
                if viewModel.isScanning {
                    viewModel.cancelScan()
                } else {
                    viewModel.startScan()
                }
            } label: {
                if viewModel.isScanning {
                    Label("Cancel Scan", systemImage: "xmark.circle")
                } else if viewModel.isTrashing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Label("Scan", systemImage: "arrow.clockwise")
                }
            }
            .disabled(viewModel.isTrashing)
            .keyboardShortcut("r", modifiers: .command)
        }
    }

    private func trashReportBanner(_ report: CacheTrashReport) -> some View {
        var parts: [String] = []
        parts.append("Moved \(report.trashed.count) file\(report.trashed.count == 1 ? "" : "s") (\(DisplayFormatters.formatBytes(report.reclaimedBytes))) to Trash.")
        if !report.skippedProtected.isEmpty {
            parts.append("Skipped \(report.skippedProtected.count) protected file\(report.skippedProtected.count == 1 ? "" : "s").")
        }
        if !report.failed.isEmpty {
            let sample = report.failed.first.map { "\($0.url.lastPathComponent): \($0.reason)" } ?? ""
            parts.append("\(report.failed.count) failed (\(sample)).")
        }
        let hasIssues = !report.failed.isEmpty || !report.skippedProtected.isEmpty
        return statusBanner(
            title: "Trash complete",
            message: parts.joined(separator: " "),
            systemImage: hasIssues ? "exclamationmark.circle.fill" : "checkmark.circle.fill",
            tint: report.failed.isEmpty ? (report.skippedProtected.isEmpty ? .green : .orange) : .red
        ) {
            viewModel.lastTrashReport = nil
        }
    }

    private func statusBanner(
        title: String,
        message: String,
        systemImage: String,
        tint: Color,
        onDismiss: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(tint.opacity(0.08))
    }

    private var unreadableSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Unreadable Paths")
                    .font(.headline)
                Spacer()
                Button("Done") {
                    viewModel.showingUnreadableSheet = false
                }
                .keyboardShortcut(.defaultAction)
            }

            if let unreadable = viewModel.analysis?.unreadable, !unreadable.isEmpty {
                List(unreadable, id: \.self) { url in
                    Text(url.path(percentEncoded: false))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            } else {
                Text("No unreadable paths.")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(minWidth: 540, minHeight: 340)
    }

    private func formatDate(_ date: Date?) -> String {
        guard let date else { return "Unknown" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

private struct FolderRowView: View {
    let group: CacheFolderGroup
    let displayName: String
    let isBusy: Bool
    let onTrash: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(displayName)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    Spacer()
                    Text(DisplayFormatters.formatBytes(group.totalBytes))
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 6) {
                    Text("\(group.fileCount.formatted()) file\(group.fileCount == 1 ? "" : "s")")
                    if !group.extensions.isEmpty {
                        Text("•")
                        let preview = group.extensions.prefix(4).joined(separator: ", ")
                        let overflow = group.extensions.count > 4 ? " +\(group.extensions.count - 4)" : ""
                        Text(preview + overflow)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Button(role: .destructive, action: onTrash) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(isBusy || group.candidates.isEmpty)
            .help("Move candidate files in \(displayName) to Trash")
        }
        .padding(.vertical, 2)
    }
}
