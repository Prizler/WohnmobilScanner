import Foundation
import Combine
import ARKit

@MainActor
class ScanManager: ObservableObject {
    @Published var currentSession: ScanSession?
    @Published var scanState: ScanState = .idle
    @Published var qualityMetrics = ScanQualityMetrics()
    @Published var savedScans: [SavedScan] = []
    @Published var floorConfig = FloorScanConfig()
    @Published var detectedRidges: [DetectedRidge] = []

    private let lidarService = LiDARService()
    private let meshProcessor = MeshProcessingService()
    private let ridgeDetector = RidgeDetectionService()
    private let exportService = OBJExportService()

    // MARK: - Scan-Steuerung

    func startSurfaceScan(name: String = "") {
        var session = ScanSession(mode: .surface, name: name)
        currentSession = session
        scanState = .preparing

        lidarService.configure(for: .surface)
        scanState = .scanning
    }

    func startFloorScan(name: String = "", area: FloorArea? = nil) {
        var session = ScanSession(mode: .floor, name: name)
        currentSession = session
        floorConfig.selectedArea = area
        scanState = .preparing

        lidarService.configure(for: .floor, wallHeight: floorConfig.maxWallHeight)
        scanState = .scanning
    }

    func stopScan() {
        guard scanState == .scanning else { return }
        scanState = .processing

        lidarService.stopCapture()

        Task {
            await processScanResults()
        }
    }

    func cancelScan() {
        lidarService.stopCapture()
        currentSession = nil
        scanState = .idle
    }

    // MARK: - Verarbeitung

    private func processScanResults() async {
        guard var session = currentSession else { return }

        session.endDate = Date()

        // Mesh-Daten vom LiDAR-Service abrufen
        let meshData = lidarService.collectMeshData()

        // Mesh optimieren für maximale Qualität
        let optimizedMesh = meshProcessor.optimizeMesh(meshData)

        // Qualitätsmetriken berechnen
        qualityMetrics = meshProcessor.calculateQualityMetrics(optimizedMesh)

        // Bei Bodenscan: Sicken per KI erkennen
        if session.mode == .floor {
            detectedRidges = await ridgeDetector.detectRidges(in: optimizedMesh)
        }

        scanState = .completed
    }

    // MARK: - Export

    func exportCurrentScan(config: ExportConfig = ExportConfig()) async -> URL? {
        guard let session = currentSession else { return nil }

        let meshData = lidarService.collectMeshData()
        let optimizedMesh = meshProcessor.optimizeMesh(meshData)

        return exportService.exportToOBJ(
            mesh: optimizedMesh,
            name: session.name,
            config: config
        )
    }

    // MARK: - Gespeicherte Scans

    func loadSavedScans() {
        savedScans = exportService.listSavedScans()
    }

    func deleteScan(_ scan: SavedScan) {
        exportService.deleteScan(scan)
        savedScans.removeAll { $0.id == scan.id }
    }
}

// MARK: - Gespeicherter Scan

struct SavedScan: Identifiable {
    let id: UUID
    let name: String
    let date: Date
    let mode: ScanMode
    let fileURL: URL
    let fileSize: Int64
    let vertexCount: Int
    let faceCount: Int
}
