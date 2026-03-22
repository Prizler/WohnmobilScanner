import SwiftUI
import ARKit
import RealityKit

/// Spezielle Ansicht für den Bodenscan mit Sicken-Erkennung
struct FloorScanView: View {
    @EnvironmentObject var scanManager: ScanManager
    @State private var scanName = ""
    @State private var showNameInput = true
    @State private var showAreaSelection = true
    @State private var selectedCorners: [CGPoint] = []
    @State private var showRidgeResults = false
    @State private var maxWallHeight: Float = 0.20

    var body: some View {
        ZStack {
            // AR-Ansicht
            ARScanViewContainer(mode: .floor)
                .edgesIgnoringSafeArea(.all)

            // Overlay
            VStack {
                // Bodenscan-Info
                FloorScanInfoBar(
                    wallHeight: maxWallHeight,
                    ridgeCount: scanManager.detectedRidges.count,
                    scanState: scanManager.scanState
                )
                .padding(.horizontal)
                .padding(.top, 8)

                Spacer()

                // Flächenauswahl-Overlay
                if showAreaSelection && scanManager.scanState == .idle {
                    FloorAreaSelectionOverlay(
                        corners: $selectedCorners,
                        onConfirm: { startFloorScan() },
                        onCancel: { selectedCorners.removeAll() }
                    )
                }

                // Sicken-Ergebnisse
                if scanManager.scanState == .completed && !scanManager.detectedRidges.isEmpty {
                    RidgeResultsView(ridges: scanManager.detectedRidges)
                        .padding(.horizontal)
                        .transition(.move(edge: .bottom))
                }

                // Steuerung
                FloorScanControls(
                    scanState: scanManager.scanState,
                    maxWallHeight: $maxWallHeight,
                    onStart: { showAreaSelection = true },
                    onStop: { scanManager.stopScan() },
                    onCancel: { scanManager.cancelScan() }
                )
                .padding()
            }
        }
        .navigationTitle("Bodenscan")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Bodenscan benennen", isPresented: $showNameInput) {
            TextField("Name", text: $scanName)
            Button("OK") {}
            Button("Abbrechen", role: .cancel) {}
        }
    }

    private func startFloorScan() {
        scanManager.floorConfig.maxWallHeight = maxWallHeight
        scanManager.startFloorScan(name: scanName.isEmpty ? "Boden" : scanName)
        showAreaSelection = false
    }
}

// MARK: - Bodenscan Info-Leiste

struct FloorScanInfoBar: View {
    let wallHeight: Float
    let ridgeCount: Int
    let scanState: ScanState

    var body: some View {
        HStack(spacing: 16) {
            VStack(spacing: 2) {
                Text("\(Int(wallHeight * 100)) cm")
                    .font(.caption.bold())
                Text("Wandhöhe")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Divider().frame(height: 30)

            VStack(spacing: 2) {
                Text("\(ridgeCount)")
                    .font(.caption.bold())
                    .foregroundStyle(.orange)
                Text("Sicken")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Divider().frame(height: 30)

            VStack(spacing: 2) {
                Text(statusText)
                    .font(.caption.bold())
                    .foregroundStyle(statusColor)
                Text("Status")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var statusText: String {
        switch scanState {
        case .idle: return "Bereit"
        case .preparing: return "Vorbereitung"
        case .scanning: return "Scannen..."
        case .processing: return "KI-Analyse..."
        case .completed: return "Fertig"
        case .failed: return "Fehler"
        }
    }

    private var statusColor: Color {
        switch scanState {
        case .idle: return .secondary
        case .scanning: return .green
        case .processing: return .orange
        case .completed: return .blue
        case .failed: return .red
        default: return .secondary
        }
    }
}

// MARK: - Flächenauswahl

struct FloorAreaSelectionOverlay: View {
    @Binding var corners: [CGPoint]
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text("Bodenfläche auswählen")
                .font(.headline)
                .foregroundStyle(.white)

            Text("Tippen Sie auf den Boden, um die Eckpunkte der zu scannenden Fläche zu markieren")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)

            HStack {
                Text("\(corners.count)/4 Punkte gesetzt")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))

                Spacer()

                if corners.count >= 3 {
                    Button("Scannen") {
                        onConfirm()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                }

                if !corners.isEmpty {
                    Button("Zurücksetzen") {
                        onCancel()
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                }
            }
        }
        .padding()
        .background(.black.opacity(0.7))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal)
    }
}

// MARK: - Sicken-Ergebnisse

struct RidgeResultsView: View {
    let ridges: [DetectedRidge]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "waveform.path")
                    .foregroundStyle(.orange)
                Text("Erkannte Sicken")
                    .font(.headline)
                Spacer()
                Text("\(ridges.count) gefunden")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(ridges) { ridge in
                HStack {
                    Circle()
                        .fill(confidenceColor(ridge.confidence))
                        .frame(width: 8, height: 8)

                    Text(ridge.type.rawValue)
                        .font(.subheadline)

                    Spacer()

                    Text(String(format: "%.1f mm tief", ridge.depth * 1000))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Text(String(format: "%.0f%%", ridge.confidence * 100))
                        .font(.caption.bold())
                        .foregroundStyle(confidenceColor(ridge.confidence))
                }
            }
        }
        .padding()
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func confidenceColor(_ confidence: Float) -> Color {
        if confidence > 0.8 { return .green }
        if confidence > 0.5 { return .yellow }
        return .orange
    }
}

// MARK: - Bodenscan-Steuerung

struct FloorScanControls: View {
    let scanState: ScanState
    @Binding var maxWallHeight: Float
    let onStart: () -> Void
    let onStop: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            // Wandhöhe-Slider (nur wenn nicht gescannt wird)
            if scanState == .idle {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Wandanschluss-Höhe: \(Int(maxWallHeight * 100)) cm")
                        .font(.caption)
                    Slider(value: $maxWallHeight, in: 0.05...0.30, step: 0.01)
                        .tint(.green)
                }
                .padding(.horizontal)
            }

            // Scan-Buttons
            ScanControlBar(
                scanState: scanState,
                onStart: onStart,
                onStop: onStop,
                onCancel: onCancel,
                onExport: {}
            )
        }
    }
}
