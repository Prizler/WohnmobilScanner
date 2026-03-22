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

    // KI-Ergebnisse
    @Published var classifiedRegions: [ClassifiedRegion] = []
    @Published var guidanceInstructions: [GuidanceInstruction] = []
    @Published var detectedAnomalies: [SurfaceAnomaly] = []
    @Published var detectedEdges: [DetectedEdge] = []
    @Published var framingGuide: FramingGuide?
    @Published var meshHealResult: MeshHealResult?
    @Published var aiProcessingProgress: Float = 0.0
    @Published var aiProcessingStatus: String = ""

    // Services
    private let lidarService = LiDARService()
    private let meshProcessor = MeshProcessingService()
    private let ridgeDetector = RidgeDetectionService()
    private let exportService = OBJExportService()

    // KI-Services
    private let surfaceClassifier = SurfaceClassificationService()
    private let scanGuidance = ScanGuidanceService()
    private let meshHealer = MeshHealingService()
    private let depthEnhancer = DepthEnhancementService()
    private let anomalyDetector = AnomalyDetectionService()
    private let edgeRefiner = EdgeRefinementService()

    // MARK: - Scan-Steuerung

    func startSurfaceScan(name: String = "") {
        let session = ScanSession(mode: .surface, name: name)
        currentSession = session
        scanState = .preparing
        resetAIResults()

        lidarService.configure(for: .surface)
        scanState = .scanning
    }

    func startFloorScan(name: String = "", area: FloorArea? = nil) {
        let session = ScanSession(mode: .floor, name: name)
        currentSession = session
        floorConfig.selectedArea = area
        scanState = .preparing
        resetAIResults()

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
        resetAIResults()
    }

    // MARK: - Echtzeit-KI-Führung

    /// Aktualisiert die Scan-Führung in Echtzeit (wird vom ARScanCoordinator aufgerufen)
    func updateGuidance(frame: ARFrame, meshAnchors: [ARMeshAnchor]) {
        guard scanState == .scanning else { return }
        guidanceInstructions = scanGuidance.generateGuidance(
            frame: frame,
            meshAnchors: meshAnchors
        )
    }

    /// Verarbeitet Tiefendaten für verbesserte Qualität
    func enhanceDepthData(frame: ARFrame) {
        guard scanState == .scanning else { return }
        depthEnhancer.processFrame(frame)
    }

    // MARK: - Verarbeitung mit KI-Pipeline

    private func processScanResults() async {
        guard var session = currentSession else { return }

        session.endDate = Date()
        let totalSteps: Float = 7.0
        var currentStep: Float = 0

        // Schritt 1: Mesh-Daten sammeln
        aiProcessingStatus = "Mesh-Daten werden gesammelt..."
        aiProcessingProgress = currentStep / totalSteps
        let meshData = lidarService.collectMeshData()
        currentStep += 1

        // Schritt 2: Mesh optimieren
        aiProcessingStatus = "Mesh wird optimiert..."
        aiProcessingProgress = currentStep / totalSteps
        let optimizedMesh = meshProcessor.optimizeMesh(meshData)
        currentStep += 1

        // Schritt 3: KI-Mesh-Reparatur (Löcher füllen, Artefakte entfernen)
        aiProcessingStatus = "KI-Mesh-Reparatur läuft..."
        aiProcessingProgress = currentStep / totalSteps
        let healResult = meshHealer.healMesh(optimizedMesh)
        meshHealResult = healResult
        let healedMesh = healResult.healedMesh
        currentStep += 1

        // Schritt 4: Qualitätsmetriken berechnen
        aiProcessingStatus = "Qualität wird analysiert..."
        aiProcessingProgress = currentStep / totalSteps
        qualityMetrics = meshProcessor.calculateQualityMetrics(healedMesh)
        currentStep += 1

        // Schritt 5: Oberflächen-Klassifikation
        aiProcessingStatus = "Oberflächen werden klassifiziert..."
        aiProcessingProgress = currentStep / totalSteps
        classifiedRegions = surfaceClassifier.classifySurfaces(in: healedMesh)
        currentStep += 1

        // Schritt 6: Anomalie-Erkennung & Kanten-Erkennung
        aiProcessingStatus = "Anomalien und Kanten werden erkannt..."
        aiProcessingProgress = currentStep / totalSteps
        detectedAnomalies = anomalyDetector.detectAnomalies(in: healedMesh)
        detectedEdges = edgeRefiner.detectEdges(in: healedMesh)
        framingGuide = edgeRefiner.generateFramingGuide(from: detectedEdges, mesh: healedMesh)
        currentStep += 1

        // Schritt 7: Modus-spezifische Analyse
        aiProcessingStatus = "Spezialanalyse läuft..."
        aiProcessingProgress = currentStep / totalSteps
        if session.mode == .floor {
            detectedRidges = await ridgeDetector.detectRidges(in: healedMesh)
        }
        currentStep += 1

        aiProcessingProgress = 1.0
        aiProcessingStatus = "Analyse abgeschlossen"
        scanState = .completed
    }

    // MARK: - Export

    func exportCurrentScan(config: ExportConfig = ExportConfig()) async -> URL? {
        guard let session = currentSession else { return nil }

        let meshData = lidarService.collectMeshData()
        let optimizedMesh = meshProcessor.optimizeMesh(meshData)

        // KI-Reparatur vor Export anwenden
        let healResult = meshHealer.healMesh(optimizedMesh)
        let finalMesh = healResult.healedMesh

        return exportService.exportToOBJ(
            mesh: finalMesh,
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

    // MARK: - KI-Ergebnisse zurücksetzen

    private func resetAIResults() {
        classifiedRegions = []
        guidanceInstructions = []
        detectedAnomalies = []
        detectedEdges = []
        framingGuide = nil
        meshHealResult = nil
        detectedRidges = []
        aiProcessingProgress = 0.0
        aiProcessingStatus = ""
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
