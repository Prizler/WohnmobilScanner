import SwiftUI

/// Export-Ansicht zum Speichern und Teilen von Scans
struct ExportView: View {
    @EnvironmentObject var scanManager: ScanManager
    @Environment(\.dismiss) var dismiss
    @State private var exportConfig = ExportConfig()
    @State private var isExporting = false
    @State private var exportedURL: URL?
    @State private var showShareSheet = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Format") {
                    Picker("Dateiformat", selection: $exportConfig.format) {
                        ForEach(ExportFormat.allCases, id: \.self) { format in
                            Text(format.rawValue).tag(format)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("Qualität") {
                    Toggle("Normalen einschließen", isOn: $exportConfig.includeNormals)
                    Toggle("Materialien einschließen", isOn: $exportConfig.includeTextures)

                    Toggle("Mesh vereinfachen", isOn: $exportConfig.simplifyMesh)

                    if exportConfig.simplifyMesh {
                        VStack(alignment: .leading) {
                            Text("Vereinfachungsgrad: \(Int(exportConfig.simplificationRatio * 100))%")
                                .font(.caption)
                            Slider(value: $exportConfig.simplificationRatio, in: 0.1...1.0, step: 0.05)
                        }
                    }
                }

                Section("Scan-Info") {
                    if let session = scanManager.currentSession {
                        LabeledContent("Name", value: session.name)
                        LabeledContent("Modus", value: session.mode.rawValue)
                        LabeledContent("Vertices", value: "\(scanManager.qualityMetrics.totalVertexCount)")
                        LabeledContent("Faces", value: "\(scanManager.qualityMetrics.totalFaceCount)")
                        LabeledContent("Qualität", value: scanManager.qualityMetrics.qualityLevel.rawValue)
                    }
                }

                Section {
                    Button(action: exportScan) {
                        HStack {
                            if isExporting {
                                ProgressView()
                                    .padding(.trailing, 8)
                            }
                            Text(isExporting ? "Exportiere..." : "Als OBJ speichern")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(isExporting)

                    if let url = exportedURL {
                        Button(action: { showShareSheet = true }) {
                            Label("Teilen", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                    }
                }

                if let error = errorMessage {
                    Section {
                        Text(error)
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("Exportieren")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Schließen") { dismiss() }
                }
            }
            .sheet(isPresented: $showShareSheet) {
                if let url = exportedURL {
                    ShareSheet(items: [url])
                }
            }
        }
    }

    private func exportScan() {
        isExporting = true
        errorMessage = nil

        Task {
            if let url = await scanManager.exportCurrentScan(config: exportConfig) {
                exportedURL = url
            } else {
                errorMessage = "Export fehlgeschlagen. Bitte versuchen Sie es erneut."
            }
            isExporting = false
        }
    }
}

// MARK: - Share Sheet

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Gespeicherte Scans Liste

struct ExportListView: View {
    @EnvironmentObject var scanManager: ScanManager
    @State private var showDeleteConfirmation = false
    @State private var scanToDelete: SavedScan?

    var body: some View {
        List {
            if scanManager.savedScans.isEmpty {
                ContentUnavailableView(
                    "Keine Scans",
                    systemImage: "cube.transparent",
                    description: Text("Gespeicherte Scans erscheinen hier.")
                )
            } else {
                ForEach(scanManager.savedScans) { scan in
                    SavedScanRow(scan: scan)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                scanToDelete = scan
                                showDeleteConfirmation = true
                            } label: {
                                Label("Löschen", systemImage: "trash")
                            }
                        }
                }
            }
        }
        .navigationTitle("Gespeicherte Scans")
        .onAppear {
            scanManager.loadSavedScans()
        }
        .alert("Scan löschen?", isPresented: $showDeleteConfirmation) {
            Button("Löschen", role: .destructive) {
                if let scan = scanToDelete {
                    scanManager.deleteScan(scan)
                }
            }
            Button("Abbrechen", role: .cancel) {}
        }
    }
}

struct SavedScanRow: View {
    let scan: SavedScan

    var body: some View {
        HStack {
            Image(systemName: scan.mode == .floor ? "rectangle.split.3x3" : "square.3.layers.3d")
                .foregroundStyle(scan.mode == .floor ? .green : .blue)
                .font(.title2)
                .frame(width: 40)

            VStack(alignment: .leading, spacing: 4) {
                Text(scan.name)
                    .font(.headline)

                HStack(spacing: 8) {
                    Text(scan.date, style: .date)
                    Text("•")
                    Text(formatFileSize(scan.fileSize))
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                Text("\(scan.vertexCount) Vertices, \(scan.faceCount) Faces")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(.vertical, 4)
    }

    private func formatFileSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
