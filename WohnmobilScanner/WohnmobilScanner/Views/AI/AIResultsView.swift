import SwiftUI

/// Zeigt alle KI-Analyseergebnisse in einer übersichtlichen Ansicht
struct AIResultsView: View {
    @EnvironmentObject var scanManager: ScanManager

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // Fortschrittsanzeige während der Verarbeitung
                    if scanManager.scanState == .processing {
                        AIProcessingCard(
                            progress: scanManager.aiProcessingProgress,
                            status: scanManager.aiProcessingStatus
                        )
                    }

                    // Mesh-Reparatur-Ergebnisse
                    if let healResult = scanManager.meshHealResult {
                        MeshHealCard(result: healResult)
                    }

                    // Oberflächen-Klassifikation
                    if !scanManager.classifiedRegions.isEmpty {
                        SurfaceClassificationCard(regions: scanManager.classifiedRegions)
                    }

                    // Anomalien
                    if !scanManager.detectedAnomalies.isEmpty {
                        AnomalyCard(anomalies: scanManager.detectedAnomalies)
                    }

                    // Kanten & Framing
                    if !scanManager.detectedEdges.isEmpty {
                        EdgeDetectionCard(
                            edges: scanManager.detectedEdges,
                            framingGuide: scanManager.framingGuide
                        )
                    }

                    // Sicken (nur Bodenscan)
                    if !scanManager.detectedRidges.isEmpty {
                        RidgeSummaryCard(ridges: scanManager.detectedRidges)
                    }
                }
                .padding()
            }
            .navigationTitle("KI-Analyse")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

// MARK: - Fortschrittsanzeige

struct AIProcessingCard: View {
    let progress: Float
    let status: String

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Image(systemName: "brain")
                    .foregroundStyle(.purple)
                    .font(.title2)
                Text("KI-Verarbeitung")
                    .font(.headline)
                Spacer()
                Text("\(Int(progress * 100))%")
                    .font(.caption.bold())
                    .foregroundStyle(.purple)
            }

            ProgressView(value: Double(progress))
                .tint(.purple)

            Text(status)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Mesh-Reparatur

struct MeshHealCard: View {
    let result: MeshHealResult

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "bandage")
                    .foregroundStyle(.green)
                    .font(.title2)
                Text("Mesh-Reparatur")
                    .font(.headline)
                Spacer()
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }

            Divider()

            HStack(spacing: 20) {
                StatItem(
                    value: "\(result.filledHoleCount)",
                    label: "Löcher gefüllt",
                    icon: "circle.dashed",
                    color: .blue
                )
                StatItem(
                    value: "\(result.removedArtifactCount)",
                    label: "Artefakte entfernt",
                    icon: "xmark.circle",
                    color: .orange
                )
                StatItem(
                    value: "\(result.smoothedRegionCount)",
                    label: "Bereiche geglättet",
                    icon: "wand.and.stars",
                    color: .purple
                )
            }
        }
        .padding()
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Oberflächen-Klassifikation

struct SurfaceClassificationCard: View {
    let regions: [ClassifiedRegion]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "square.3.layers.3d.top.filled")
                    .foregroundStyle(.blue)
                    .font(.title2)
                Text("Oberflächen-Erkennung")
                    .font(.headline)
                Spacer()
                Text("\(regions.count) Bereiche")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            // Material-Verteilung
            let materialCounts = Dictionary(grouping: regions, by: { $0.material })
            ForEach(Array(materialCounts.keys.sorted(by: { $0.rawValue < $1.rawValue })), id: \.self) { material in
                let count = materialCounts[material]?.count ?? 0
                let avgConfidence = (materialCounts[material] ?? []).reduce(0.0) { $0 + $1.confidence } / max(Float(count), 1)

                HStack {
                    Circle()
                        .fill(materialColor(material))
                        .frame(width: 10, height: 10)
                    Text(material.rawValue)
                        .font(.subheadline)
                    Spacer()
                    Text("\(count)x")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.0f%%", avgConfidence * 100))
                        .font(.caption.bold())
                        .foregroundStyle(confidenceColor(avgConfidence))
                }
            }
        }
        .padding()
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func materialColor(_ material: SurfaceMaterial) -> Color {
        switch material {
        case .holz: return .brown
        case .metall: return .gray
        case .kunststoff: return .blue
        case .stoff: return .purple
        case .glas: return .cyan
        case .keramik: return .orange
        case .unknown: return .secondary
        }
    }

    private func confidenceColor(_ confidence: Float) -> Color {
        if confidence > 0.8 { return .green }
        if confidence > 0.5 { return .yellow }
        return .orange
    }
}

// MARK: - Anomalie-Erkennung

struct AnomalyCard: View {
    let anomalies: [SurfaceAnomaly]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .font(.title2)
                Text("Anomalien erkannt")
                    .font(.headline)
                Spacer()
                Text("\(anomalies.count) gefunden")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            let typeCounts = Dictionary(grouping: anomalies, by: { $0.type })
            ForEach(Array(typeCounts.keys.sorted(by: { $0.rawValue < $1.rawValue })), id: \.self) { type in
                let items = typeCounts[type] ?? []
                let maxDepth = items.map { abs($0.depth) }.max() ?? 0

                HStack {
                    Image(systemName: anomalyIcon(type))
                        .foregroundStyle(anomalyColor(type))
                        .frame(width: 20)
                    Text(type.rawValue)
                        .font(.subheadline)
                    Spacer()
                    Text("\(items.count)x")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(String(format: "max %.1f mm", maxDepth * 1000))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func anomalyIcon(_ type: AnomalyType) -> String {
        switch type {
        case .dent: return "arrow.down.circle"
        case .bump: return "arrow.up.circle"
        case .scratch: return "line.diagonal"
        case .crack: return "bolt"
        case .deformation: return "waveform"
        case .warp: return "arrow.triangle.branch"
        }
    }

    private func anomalyColor(_ type: AnomalyType) -> Color {
        switch type {
        case .dent: return .blue
        case .bump: return .orange
        case .scratch: return .red
        case .crack: return .red
        case .deformation: return .purple
        case .warp: return .yellow
        }
    }
}

// MARK: - Kanten-Erkennung & Framing

struct EdgeDetectionCard: View {
    let edges: [DetectedEdge]
    let framingGuide: FramingGuide?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "square.dashed")
                    .foregroundStyle(.cyan)
                    .font(.title2)
                Text("Kanten & Framing")
                    .font(.headline)
                Spacer()
                Text("\(edges.count) Kanten")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            // Kanten nach Typ
            let typeCounts = Dictionary(grouping: edges, by: { $0.edgeType })
            ForEach(Array(typeCounts.keys.sorted(by: { $0.rawValue < $1.rawValue })), id: \.self) { type in
                let items = typeCounts[type] ?? []
                let totalLength = items.reduce(Float(0)) { $0 + $1.length }

                HStack {
                    Text(type.rawValue)
                        .font(.subheadline)
                    Spacer()
                    Text("\(items.count)x")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.1f cm", totalLength * 100))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // Framing-Guide
            if let guide = framingGuide {
                Divider()

                HStack {
                    Image(systemName: "ruler")
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Framing-Rahmen")
                            .font(.subheadline.bold())
                        Text(String(format: "Umfang: %.1f cm | Fläche: %.1f cm²",
                                    guide.perimeterLength * 100,
                                    guide.surfaceArea * 10000))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("\(guide.corners.count) Eckpunkte erkannt")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding()
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Sicken-Zusammenfassung

struct RidgeSummaryCard: View {
    let ridges: [DetectedRidge]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "waveform.path")
                    .foregroundStyle(.orange)
                    .font(.title2)
                Text("Sicken-Analyse")
                    .font(.headline)
                Spacer()
                Text("\(ridges.count) Sicken")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            ForEach(ridges) { ridge in
                HStack {
                    Circle()
                        .fill(ridge.confidence > 0.7 ? .green : .yellow)
                        .frame(width: 8, height: 8)
                    Text(ridge.type.rawValue)
                        .font(.subheadline)
                    Spacer()
                    Text(String(format: "%.1f mm", ridge.depth * 1000))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.0f%%", ridge.confidence * 100))
                        .font(.caption.bold())
                }
            }
        }
        .padding()
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Hilfs-Views

struct StatItem: View {
    let value: String
    let label: String
    let icon: String
    let color: Color

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(value)
                .font(.title3.bold())
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}
