import SwiftUI
import ARKit
import RealityKit

/// Hauptansicht für den Oberflächenscan
struct SurfaceScanView: View {
    @EnvironmentObject var scanManager: ScanManager
    @State private var showExportSheet = false
    @State private var showAIResults = false
    @State private var scanName = ""
    @State private var showNameInput = true

    var body: some View {
        ZStack {
            // AR-Ansicht mit LiDAR-Overlay
            ARScanViewContainer(mode: .surface)
                .edgesIgnoringSafeArea(.all)

            // UI-Overlay
            VStack {
                // Qualitätsanzeige oben
                ScanQualityBar(metrics: scanManager.qualityMetrics)
                    .padding(.horizontal)
                    .padding(.top, 8)

                Spacer()

                // Echtzeit-KI-Führung
                if scanManager.scanState == .scanning && !scanManager.guidanceInstructions.isEmpty {
                    GuidanceOverlayView(instructions: scanManager.guidanceInstructions)
                }

                // Coverage-Info
                if scanManager.scanState == .scanning {
                    CoverageIndicator(
                        coverage: scanManager.qualityMetrics.coverageRatio,
                        uncoveredCount: scanManager.qualityMetrics.uncoveredRegions.count
                    )
                    .padding(.horizontal)
                }

                // KI-Fortschritt während Verarbeitung
                if scanManager.scanState == .processing {
                    AIProcessingCard(
                        progress: scanManager.aiProcessingProgress,
                        status: scanManager.aiProcessingStatus
                    )
                    .padding(.horizontal)
                }

                // Steuerungsleiste unten
                ScanControlBar(
                    scanState: scanManager.scanState,
                    onStart: {
                        scanManager.startSurfaceScan(name: scanName)
                    },
                    onStop: {
                        scanManager.stopScan()
                    },
                    onCancel: {
                        scanManager.cancelScan()
                    },
                    onExport: {
                        showExportSheet = true
                    }
                )
                .padding()
            }
        }
        .navigationTitle("Oberflächenscan")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Scan benennen", isPresented: $showNameInput) {
            TextField("Name des Scans", text: $scanName)
            Button("Starten") {
                scanManager.startSurfaceScan(name: scanName)
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Geben Sie einen Namen für diesen Scan ein.")
        }
        .sheet(isPresented: $showExportSheet) {
            ExportView()
        }
        .sheet(isPresented: $showAIResults) {
            AIResultsView()
        }
    }
}

// MARK: - Qualitätsanzeige

struct ScanQualityBar: View {
    let metrics: ScanQualityMetrics

    var body: some View {
        HStack(spacing: 16) {
            QualityItem(
                label: "Vertices",
                value: formatCount(metrics.totalVertexCount)
            )

            QualityItem(
                label: "Faces",
                value: formatCount(metrics.totalFaceCount)
            )

            QualityItem(
                label: "Dichte",
                value: String(format: "%.1f/cm²", metrics.pointDensity)
            )

            QualityItem(
                label: "Qualität",
                value: metrics.qualityLevel.rawValue,
                color: qualityColor
            )
        }
        .padding(12)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var qualityColor: Color {
        switch metrics.qualityLevel {
        case .excellent: return .green
        case .good: return .blue
        case .acceptable: return .yellow
        case .poor: return .red
        }
    }

    private func formatCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000)
        } else if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000)
        }
        return "\(count)"
    }
}

struct QualityItem: View {
    let label: String
    let value: String
    var color: Color = .primary

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.caption.bold())
                .foregroundStyle(color)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Coverage-Anzeige

struct CoverageIndicator: View {
    let coverage: Float
    let uncoveredCount: Int

    var body: some View {
        HStack {
            // Fortschrittsbalken
            VStack(alignment: .leading, spacing: 4) {
                Text("Abdeckung: \(Int(coverage * 100))%")
                    .font(.caption.bold())

                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(.gray.opacity(0.3))
                            .frame(height: 8)

                        RoundedRectangle(cornerRadius: 4)
                            .fill(coverageColor)
                            .frame(width: geometry.size.width * CGFloat(coverage), height: 8)
                    }
                }
                .frame(height: 8)
            }

            Spacer()

            if uncoveredCount > 0 {
                Label("\(uncoveredCount) Lücken", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(12)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var coverageColor: Color {
        if coverage > 0.9 { return .green }
        if coverage > 0.7 { return .yellow }
        return .orange
    }
}

// MARK: - Steuerungsleiste

struct ScanControlBar: View {
    let scanState: ScanState
    let onStart: () -> Void
    let onStop: () -> Void
    let onCancel: () -> Void
    let onExport: () -> Void

    var body: some View {
        HStack(spacing: 20) {
            switch scanState {
            case .idle, .failed:
                Button(action: onStart) {
                    Label("Scan starten", systemImage: "play.fill")
                        .font(.headline)
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(.blue)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }

            case .preparing:
                ProgressView("Vorbereitung...")
                    .padding()

            case .scanning:
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.title2)
                        .padding()
                        .background(.red.opacity(0.8))
                        .foregroundStyle(.white)
                        .clipShape(Circle())
                }

                Button(action: onStop) {
                    Image(systemName: "stop.fill")
                        .font(.title)
                        .padding(20)
                        .background(.white)
                        .foregroundStyle(.red)
                        .clipShape(Circle())
                        .shadow(radius: 4)
                }

            case .processing:
                ProgressView("Verarbeitung...")
                    .padding()

            case .completed:
                Button(action: onExport) {
                    Label("Exportieren", systemImage: "square.and.arrow.up")
                        .font(.headline)
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(.green)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }

                Button(action: onStart) {
                    Label("Neuer Scan", systemImage: "arrow.counterclockwise")
                        .font(.subheadline)
                        .padding()
                        .background(.blue)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .padding(.horizontal)
    }
}
