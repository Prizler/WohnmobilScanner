import Foundation
import simd
import ARKit

// MARK: - Scan-Typen

enum ScanMode: String, CaseIterable, Identifiable {
    case surface = "Oberfläche"
    case floor = "Boden"

    var id: String { rawValue }
}

enum ScanState: Equatable {
    case idle
    case preparing
    case scanning
    case processing
    case completed
    case failed(String)
}

// MARK: - Scan-Session

struct ScanSession: Identifiable {
    let id: UUID
    let mode: ScanMode
    let startDate: Date
    var endDate: Date?
    var meshAnchors: [ARMeshAnchor] = []
    var coveragePercentage: Float = 0.0
    var scanPointPositions: [SIMD3<Float>] = []
    var name: String

    init(mode: ScanMode, name: String = "") {
        self.id = UUID()
        self.mode = mode
        self.startDate = Date()
        self.name = name.isEmpty ? "\(mode.rawValue)_\(Self.dateFormatter.string(from: Date()))" : name
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return f
    }()
}

// MARK: - Scan-Qualität

struct ScanQualityMetrics {
    var pointDensity: Float = 0.0          // Punkte pro cm²
    var averageConfidence: Float = 0.0      // 0.0 - 1.0
    var coverageRatio: Float = 0.0          // 0.0 - 1.0
    var uncoveredRegions: [UncoveredRegion] = []
    var totalVertexCount: Int = 0
    var totalFaceCount: Int = 0

    var qualityLevel: QualityLevel {
        if averageConfidence > 0.85 && coverageRatio > 0.95 { return .excellent }
        if averageConfidence > 0.7 && coverageRatio > 0.8 { return .good }
        if averageConfidence > 0.5 && coverageRatio > 0.6 { return .acceptable }
        return .poor
    }
}

enum QualityLevel: String {
    case excellent = "Ausgezeichnet"
    case good = "Gut"
    case acceptable = "Akzeptabel"
    case poor = "Unzureichend"

    var color: String {
        switch self {
        case .excellent: return "green"
        case .good: return "blue"
        case .acceptable: return "yellow"
        case .poor: return "red"
        }
    }
}

// MARK: - Nicht gescannte Bereiche

struct UncoveredRegion: Identifiable {
    let id = UUID()
    let center: SIMD3<Float>
    let radius: Float
    let severity: CoverageSeverity
}

enum CoverageSeverity {
    case minor      // Kleine Lücke, kaum sichtbar
    case moderate   // Mittlere Lücke
    case major      // Große Lücke, erneutes Scannen empfohlen
}

// MARK: - Scanpunkte

struct ScanPoint: Identifiable {
    let id = UUID()
    let position: SIMD3<Float>
    let normal: SIMD3<Float>
    let radius: Float  // Radius des runden Scanpunkts
    var isDetected: Bool = false
}

// MARK: - Boden-spezifische Modelle

struct FloorScanConfig {
    var maxWallHeight: Float = 0.20  // 20 cm Wandanschluss
    var selectedArea: FloorArea?
    var detectRidges: Bool = true    // Sicken erkennen
    var useScanSpray: Bool = false   // Scanspray-Modus
}

struct FloorArea: Identifiable {
    let id = UUID()
    var corners: [SIMD3<Float>]      // Eckpunkte der ausgewählten Bodenfläche
    var boundingBox: BoundingBox?
}

struct BoundingBox {
    let min: SIMD3<Float>
    let max: SIMD3<Float>

    var size: SIMD3<Float> {
        max - min
    }

    var center: SIMD3<Float> {
        (min + max) / 2
    }
}

// MARK: - Sicken-Erkennung (KI)

struct DetectedRidge: Identifiable {
    let id = UUID()
    let path: [SIMD3<Float>]         // Pfad der Sicke
    let width: Float                  // Breite in Metern
    let depth: Float                  // Tiefe in Metern
    let confidence: Float             // KI-Konfidenz 0.0-1.0
    let type: RidgeType
}

enum RidgeType: String, CaseIterable {
    case lengthwise = "Längssicke"
    case crosswise = "Quersicke"
    case circular = "Rundsicke"
    case irregular = "Unregelmäßig"
}

// MARK: - Export

struct ExportConfig {
    var format: ExportFormat = .obj
    var includeTextures: Bool = true
    var includeNormals: Bool = true
    var simplifyMesh: Bool = false
    var simplificationRatio: Float = 1.0  // 1.0 = volle Qualität
}

enum ExportFormat: String, CaseIterable {
    case obj = "OBJ"
    case usdz = "USDZ"

    var fileExtension: String {
        rawValue.lowercased()
    }
}
