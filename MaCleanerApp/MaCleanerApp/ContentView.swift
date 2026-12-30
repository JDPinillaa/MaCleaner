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

    static func displayExtension(_ extensionLabel: String) -> String {
        extensionLabel == "(no extension)" ? "(sin extensión)" : extensionLabel
    }

    static func failureReasonText(_ reason: CacheTrashFailureReason) -> String {
        switch reason {
        case .outsideCacheDirectory:
            "El archivo está fuera del directorio de caché."
        case .symbolicLink:
            "Los enlaces simbólicos nunca se mueven a la Papelera."
        case .notRegularFile:
            "Solo se pueden mover archivos regulares a la Papelera."
        case .excludedDirectory(let folder):
            "Los archivos dentro de la carpeta excluida \(String(reflecting: folder)) no se pueden mover a la Papelera."
        case .unreadableMetadata(let message):
            "No se pudieron verificar los metadatos del archivo: \(message)"
        case .trashOperationFailed(let message):
            "No se pudo mover el archivo a la Papelera: \(message)"
        }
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
            Button("Cancelar", role: .cancel) {
                viewModel.pendingTrashConfirmation = nil
            }
            Button("Mover a la Papelera", role: .destructive) {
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
                        "Sin archivos candidatos",
                        systemImage: "checkmark.circle",
                        description: Text("Ningún archivo de caché elegible coincide con el filtro actual.")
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
                            Button("Mover candidatos de la carpeta a la Papelera…", role: .destructive) {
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
                        Text("Escaneando \(progress.completedFolders) de \(progress.totalFolders) carpetas…")
                            .font(.callout)
                            .monospacedDigit()
                        Text("\(progress.discoveredFiles.formatted()) archivos · \(DisplayFormatters.formatBytes(progress.discoveredBytes))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } else {
                        Text("Escaneando cachés del usuario…")
                            .foregroundStyle(.secondary)
                    }
                    Button("Cancelar") {
                        viewModel.cancelScan()
                    }
                    .buttonStyle(.bordered)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    "Listo para escanear",
                    systemImage: "magnifyingglass",
                    description: Text("Haz clic en Escanear para inspeccionar los archivos de caché del usuario.")
                )
            }
        }
        .navigationTitle("Carpetas de caché")
    }

    private var scanProgressHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if let progress = viewModel.scanProgress, progress.totalFolders > 0 {
                    Text("Escaneando \(progress.completedFolders)/\(progress.totalFolders) carpetas")
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                } else {
                    Text("Escaneando cachés del usuario…")
                        .font(.callout.weight(.medium))
                }
                Spacer()
                Button("Cancelar") {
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
                Text("\(progress.discoveredFiles.formatted()) candidatos · \(DisplayFormatters.formatBytes(progress.discoveredBytes))")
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
                Text("\(analysis.candidates.count.formatted()) archivo\(analysis.candidates.count == 1 ? "" : "s")")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                if analysis.cutoffDate != nil {
                    Label(
                        "\(analysis.protectedCount.formatted()) protegido\(analysis.protectedCount == 1 ? "" : "s")",
                        systemImage: "shield.checkered"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                if !analysis.unreadable.isEmpty {
                    Button {
                        viewModel.showingUnreadableSheet = true
                    } label: {
                        Label(
                            "\(analysis.unreadable.count.formatted()) ilegible\(analysis.unreadable.count == 1 ? "" : "s")",
                            systemImage: "exclamationmark.triangle"
                        )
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
                    title: "Error en la operación",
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
                    Text("Moviendo archivos a la Papelera…")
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
                    "Selecciona una carpeta de caché",
                    systemImage: "folder",
                    description: Text("Elige una carpeta de la barra lateral para inspeccionar sus archivos candidatos.")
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
                        Text("\(folder.fileCount.formatted()) candidato\(folder.fileCount == 1 ? "" : "s")")
                        if !folder.extensions.isEmpty {
                            Text("•")
                            Text(folder.extensions.map(DisplayFormatters.displayExtension).joined(separator: ", "))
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
                            "Mover seleccionados (\(selectedCount), \(DisplayFormatters.formatBytes(selectedBytes)))",
                            systemImage: "trash"
                        )
                    }
                    .disabled(viewModel.isTrashing)
                }

                Button(role: .destructive) {
                    viewModel.requestTrash(for: folder)
                } label: {
                    Label("Mover candidatos de la carpeta", systemImage: "trash.fill")
                }
                .disabled(viewModel.isTrashing || folder.candidates.isEmpty)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(
                    "Filtrar archivos o extensiones en \(viewModel.displayName(for: folder))…",
                    text: $viewModel.searchText
                )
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
                Text("Mostrando \(viewModel.displayedCandidates.count.formatted()) de \(viewModel.filteredCandidates.count.formatted()) · mayor tamaño primero")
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
            TableColumn("Archivo") { candidate in
                Text(candidate.relativePath)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(candidate.file.url.path(percentEncoded: false))
            }
            .width(min: 220, ideal: 340)

            TableColumn("Extensión") { candidate in
                Text(DisplayFormatters.displayExtension(candidate.extensionLabel))
                    .foregroundStyle(.secondary)
            }
            .width(min: 72, ideal: 105, max: 140)

            TableColumn("Tamaño") { candidate in
                Text(DisplayFormatters.formatBytes(candidate.file.byteCount))
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 75, ideal: 95, max: 120)

            TableColumn("Último acceso") { candidate in
                let date = viewModel.activity(for: candidate)?.lastAccessedAt
                Text(formatDate(date))
                    .foregroundStyle(date == nil ? .secondary : .primary)
                    .monospacedDigit()
            }
            .width(min: 130, ideal: 155)

            TableColumn("Última apertura") { candidate in
                let date = viewModel.activity(for: candidate)?.lastOpenedAt
                Text(formatDate(date))
                    .foregroundStyle(date == nil ? .secondary : .primary)
                    .monospacedDigit()
            }
            .width(min: 130, ideal: 155)
        }
        .contextMenu(forSelectionType: URL.self) { urls in
            if let first = urls.first {
                Button("Mostrar en el Finder") {
                    viewModel.revealInFinder(first)
                }
            }
            let matching = rows.filter { urls.contains($0.id) }
            if !matching.isEmpty {
                Divider()
                Button(
                    matching.count == 1 ? "Mover archivo a la Papelera…" : "Mover \(matching.count) archivos a la Papelera…",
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
            Text("\(viewModel.remainingFilteredCount.formatted()) archivo\(viewModel.remainingFilteredCount == 1 ? "" : "s") más en esta carpeta (usa el buscador o carga más).")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Mostrar \(min(CacheCleanerViewModel.pageSize, viewModel.remainingFilteredCount)) más") {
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
                Text("\(DisplayFormatters.formatBytes(analysis.totalBytes)) · \(analysis.candidates.count.formatted()) archivo\(analysis.candidates.count == 1 ? "" : "s")")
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
                Toggle("Proteger recientes", isOn: $viewModel.protectRecentEnabled)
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
                        "Días de protección",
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
            .help("Protege archivos accedidos o abiertos en los últimos \(viewModel.protectRecentDays) días, o sin fechas de actividad registradas.")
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
                    Label("Cancelar escaneo", systemImage: "xmark.circle")
                } else if viewModel.isTrashing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Label("Escanear", systemImage: "arrow.clockwise")
                }
            }
            .disabled(viewModel.isTrashing)
            .keyboardShortcut("r", modifiers: .command)
        }
    }

    private func trashReportBanner(_ report: CacheTrashReport) -> some View {
        var parts: [String] = []
        if report.trashed.count == 1 {
            parts.append("Se movió 1 archivo (\(DisplayFormatters.formatBytes(report.reclaimedBytes))) a la Papelera.")
        } else {
            parts.append("Se movieron \(report.trashed.count) archivos (\(DisplayFormatters.formatBytes(report.reclaimedBytes))) a la Papelera.")
        }
        if !report.skippedProtected.isEmpty {
            if report.skippedProtected.count == 1 {
                parts.append("Se omitió 1 archivo protegido.")
            } else {
                parts.append("Se omitieron \(report.skippedProtected.count) archivos protegidos.")
            }
        }
        if !report.failed.isEmpty {
            let sample = report.failed.first.map {
                "\($0.url.lastPathComponent): \(DisplayFormatters.failureReasonText($0.reason))"
            } ?? ""
            parts.append("\(report.failed.count) con error (\(sample)).")
        }
        let hasIssues = !report.failed.isEmpty || !report.skippedProtected.isEmpty
        return statusBanner(
            title: "Papelera actualizada",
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
                Text("Rutas ilegibles")
                    .font(.headline)
                Spacer()
                Button("Listo") {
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
                Text("No hay rutas ilegibles.")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(minWidth: 540, minHeight: 340)
    }

    private func formatDate(_ date: Date?) -> String {
        guard let date else { return "Desconocida" }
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
                    Text("\(group.fileCount.formatted()) archivo\(group.fileCount == 1 ? "" : "s")")
                    if !group.extensions.isEmpty {
                        Text("•")
                        let preview = group.extensions.prefix(4).map(DisplayFormatters.displayExtension).joined(separator: ", ")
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
            .help("Mover los archivos candidatos de \(displayName) a la Papelera")
        }
        .padding(.vertical, 2)
    }
}
