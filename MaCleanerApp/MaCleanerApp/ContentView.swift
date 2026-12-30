import MaCleanerCore
import SwiftUI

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
        ) { _ in
            Button("Cancel", role: .cancel) {
                viewModel.pendingTrashConfirmation = nil
            }
            Button("Move to Trash", role: .destructive) {
                Task { await viewModel.confirmPendingTrash() }
            }
        } message: { confirmation in
            Text(confirmation.message)
        }
        .sheet(isPresented: $viewModel.showingUnreadableSheet) {
            unreadableSheet
        }
        .onChange(of: viewModel.selectedFolderID) {
            viewModel.selectedFileIDs = []
        }
        .task {
            if viewModel.analysis == nil {
                await viewModel.scan()
            }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            if let analysis = viewModel.analysis {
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
                            isBusy: viewModel.isBusy,
                            onTrash: { viewModel.requestTrash(for: group) }
                        )
                        .tag(group.id)
                        .contextMenu {
                            Button("Move Folder Candidates to Trash…", role: .destructive) {
                                viewModel.requestTrash(for: group)
                            }
                            .disabled(viewModel.isBusy || group.candidates.isEmpty)
                        }
                    }
                    .listStyle(.sidebar)
                }
            } else if viewModel.isScanning {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Scanning user caches…")
                        .foregroundStyle(.secondary)
                }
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

    private func summaryHeader(_ analysis: CacheAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(CacheAnalyzer.formatByteCount(analysis.totalBytes))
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

            if let report = viewModel.lastTrashReport {
                trashReportBanner(report)
                Divider()
            }

            if let folder = viewModel.selectedFolder {
                folderHeader(folder)
                Divider()
                candidateTable(folder)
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
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(viewModel.displayName(for: folder))
                    .font(.title3.weight(.semibold))
                HStack(spacing: 8) {
                    Text(CacheAnalyzer.formatByteCount(folder.totalBytes))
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

            if !viewModel.selectedCandidates.isEmpty {
                Button(role: .destructive) {
                    viewModel.requestTrashForSelection()
                } label: {
                    Label(
                        "Trash Selected (\(viewModel.selectedCandidates.count), \(CacheAnalyzer.formatByteCount(viewModel.selectedCandidatesBytes)))",
                        systemImage: "trash"
                    )
                }
                .disabled(viewModel.isBusy)
            }

            Button(role: .destructive) {
                viewModel.requestTrash(for: folder)
            } label: {
                Label("Trash Folder Candidates", systemImage: "trash.fill")
            }
            .disabled(viewModel.isBusy || folder.candidates.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func candidateTable(_ folder: CacheFolderGroup) -> some View {
        Table(folder.candidates, selection: $viewModel.selectedFileIDs) {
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
                Text(CacheAnalyzer.formatByteCount(UInt128(candidate.file.byteCount)))
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 75, ideal: 95, max: 120)

            TableColumn("Last Access") { candidate in
                Text(formatDate(candidate.activity?.lastAccessedAt))
                    .foregroundStyle(candidate.activity?.lastAccessedAt == nil ? .secondary : .primary)
                    .monospacedDigit()
            }
            .width(min: 130, ideal: 155)

            TableColumn("Last Opened") { candidate in
                Text(formatDate(candidate.activity?.lastOpenedAt))
                    .foregroundStyle(candidate.activity?.lastOpenedAt == nil ? .secondary : .primary)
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
            let matching = folder.candidates.filter { urls.contains($0.id) }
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
                .disabled(viewModel.isBusy)
            }
        } primaryAction: { urls in
            if let first = urls.first {
                viewModel.revealInFinder(first)
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if let analysis = viewModel.analysis {
            ToolbarItem(placement: .status) {
                Text("\(CacheAnalyzer.formatByteCount(analysis.totalBytes)) (\(analysis.candidates.count.formatted()) files)")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Toggle(isOn: $viewModel.protectRecentEnabled) {
                Text("Protect recent")
            }
            .toggleStyle(.checkbox)
            .disabled(viewModel.isBusy)
            .onChange(of: viewModel.protectRecentEnabled) {
                Task { await viewModel.scan() }
            }

            if viewModel.protectRecentEnabled {
                HStack(spacing: 4) {
                    Stepper(
                        value: $viewModel.protectRecentDays,
                        in: 1...365
                    ) {
                        Text("\(viewModel.protectRecentDays)d")
                            .monospacedDigit()
                            .frame(minWidth: 34, alignment: .trailing)
                    }
                    .disabled(viewModel.isBusy)
                    .onChange(of: viewModel.protectRecentDays) {
                        Task { await viewModel.scan() }
                    }
                }
                .help("Protect files accessed or opened within the last \(viewModel.protectRecentDays) days, or with no recorded activity dates.")
            }

            Button {
                Task { await viewModel.scan() }
            } label: {
                if viewModel.isBusy {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Label("Scan", systemImage: "arrow.clockwise")
                }
            }
            .disabled(viewModel.isBusy)
            .keyboardShortcut("r", modifiers: .command)
        }
    }

    private func trashReportBanner(_ report: CacheTrashReport) -> some View {
        var parts: [String] = []
        parts.append("Moved \(report.trashed.count) file\(report.trashed.count == 1 ? "" : "s") (\(CacheAnalyzer.formatByteCount(report.reclaimedBytes))) to Trash.")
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
                    Text(CacheAnalyzer.formatByteCount(group.totalBytes))
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 6) {
                    Text("\(group.fileCount.formatted()) file\(group.fileCount == 1 ? "" : "s")")
                    if !group.extensions.isEmpty {
                        Text("•")
                        Text(group.extensions.prefix(4).joined(separator: ", "))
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
