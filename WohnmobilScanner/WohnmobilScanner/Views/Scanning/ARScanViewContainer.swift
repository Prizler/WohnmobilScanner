import SwiftUI
import ARKit
import RealityKit

/// UIViewRepresentable-Wrapper für die AR-Scan-Ansicht
struct ARScanViewContainer: UIViewRepresentable {
    let mode: ScanMode

    func makeUIView(context: Context) -> ARView {
        let arView = ARView(frame: .zero)
        arView.environment.sceneUnderstanding.options = [
            .occlusion,
            .receivesLighting,
            .physics
        ]

        // Debug-Optionen für Mesh-Visualisierung
        arView.debugOptions = [.showSceneUnderstanding]

        // AR-Session konfigurieren
        let config = ARWorldTrackingConfiguration()

        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
            config.sceneReconstruction = .meshWithClassification
        }

        config.frameSemantics = [.sceneDepth, .smoothedSceneDepth]
        config.planeDetection = [.horizontal, .vertical]
        config.environmentTexturing = .automatic
        config.isAutoFocusEnabled = true

        arView.session.run(config)
        arView.session.delegate = context.coordinator

        context.coordinator.arView = arView

        return arView
    }

    func updateUIView(_ uiView: ARView, context: Context) {}

    func makeCoordinator() -> ARScanCoordinator {
        ARScanCoordinator(mode: mode)
    }
}

// MARK: - Coordinator

class ARScanCoordinator: NSObject, ARSessionDelegate {
    let mode: ScanMode
    weak var arView: ARView?

    // Materialien für Coverage-Visualisierung
    private var coveredMaterial: SimpleMaterial
    private var uncoveredMaterial: SimpleMaterial

    init(mode: ScanMode) {
        self.mode = mode

        // Grünes Material für gescannte Bereiche
        coveredMaterial = SimpleMaterial(color: .green.withAlphaComponent(0.2), isMetallic: false)

        // Rotes Material für nicht gescannte Bereiche
        uncoveredMaterial = SimpleMaterial(color: .red.withAlphaComponent(0.5), isMetallic: false)

        super.init()
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        // Echtzeit-Verarbeitung der LiDAR-Daten
        updateCoverageVisualization(frame: frame)
    }

    func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        for anchor in anchors {
            if let meshAnchor = anchor as? ARMeshAnchor {
                addMeshVisualization(for: meshAnchor)
            }
        }
    }

    func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        for anchor in anchors {
            if let meshAnchor = anchor as? ARMeshAnchor {
                updateMeshVisualization(for: meshAnchor)
            }
        }
    }

    // MARK: - Mesh-Visualisierung

    private func addMeshVisualization(for anchor: ARMeshAnchor) {
        guard let arView = arView else { return }

        let entity = createMeshEntity(from: anchor)
        let anchorEntity = AnchorEntity(anchor: anchor)
        anchorEntity.addChild(entity)
        anchorEntity.name = "mesh_\(anchor.identifier.uuidString)"

        arView.scene.addAnchor(anchorEntity)
    }

    private func updateMeshVisualization(for anchor: ARMeshAnchor) {
        guard let arView = arView else { return }

        let name = "mesh_\(anchor.identifier.uuidString)"
        if let existing = arView.scene.anchors.first(where: { $0.name == name }) {
            arView.scene.removeAnchor(existing)
        }

        addMeshVisualization(for: anchor)
    }

    private func createMeshEntity(from anchor: ARMeshAnchor) -> ModelEntity {
        let geometry = anchor.geometry

        // MeshDescriptor erstellen
        var descriptor = MeshDescriptor(name: "lidar_mesh")

        // Vertices
        var positions: [SIMD3<Float>] = []
        for i in 0..<geometry.vertices.count {
            let vertex = geometry.vertices[i]
            positions.append(SIMD3<Float>(vertex.0, vertex.1, vertex.2))
        }
        descriptor.positions = MeshBuffers.Positions(positions)

        // Normalen
        var normals: [SIMD3<Float>] = []
        for i in 0..<geometry.normals.count {
            let normal = geometry.normals[i]
            normals.append(SIMD3<Float>(normal.0, normal.1, normal.2))
        }
        descriptor.normals = MeshBuffers.Normals(normals)

        // Indizes
        var indices: [UInt32] = []
        let indexCount = geometry.faces.count * geometry.faces.indexCountPerPrimitive
        for i in 0..<indexCount {
            indices.append(geometry.faces[i])
        }
        descriptor.primitives = .triangles(indices)

        // Mesh generieren
        do {
            let mesh = try MeshResource.generate(from: [descriptor])
            let material = SimpleMaterial(color: .cyan.withAlphaComponent(0.15), isMetallic: false)
            return ModelEntity(mesh: mesh, materials: [material])
        } catch {
            return ModelEntity()
        }
    }

    // MARK: - Coverage-Visualisierung (nicht gescannte Bereiche)

    private func updateCoverageVisualization(frame: ARFrame) {
        guard let arView = arView else { return }

        // Coverage-Marker für nicht gescannte Bereiche aktualisieren
        // Bereiche ohne Mesh-Daten werden rot markiert
        guard let depthMap = frame.smoothedSceneDepth ?? frame.sceneDepth else { return }

        let confidenceMap = depthMap.confidenceMap
        guard let confidenceMap = confidenceMap else { return }

        // Niedrige Konfidenz-Bereiche finden und als "nicht gescannt" markieren
        let width = CVPixelBufferGetWidth(confidenceMap)
        let height = CVPixelBufferGetHeight(confidenceMap)

        CVPixelBufferLockBaseAddress(confidenceMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(confidenceMap, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(confidenceMap) else { return }
        let buffer = baseAddress.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(confidenceMap)

        // Sampling für Performance (nicht jeden Pixel prüfen)
        let sampleStep = 16
        var lowConfidenceCount = 0
        var totalSamples = 0

        for y in stride(from: 0, to: height, by: sampleStep) {
            for x in stride(from: 0, to: width, by: sampleStep) {
                let confidence = buffer[y * bytesPerRow + x]
                totalSamples += 1

                if confidence == 0 {  // ARConfidenceLevel.low
                    lowConfidenceCount += 1
                }
            }
        }

        // Coverage-Info könnte hier an den ScanManager gesendet werden
    }
}
