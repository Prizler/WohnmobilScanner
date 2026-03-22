import ARKit
import RealityKit
import Combine

/// Verwaltet die LiDAR-Sensor-Session mit maximaler Scanqualität
class LiDARService: NSObject, ObservableObject {
    @Published var isAvailable: Bool = false
    @Published var currentFrame: ARFrame?
    @Published var meshAnchors: [ARMeshAnchor] = []

    private var session: ARSession?
    private var cancellables = Set<AnyCancellable>()

    override init() {
        super.init()
        isAvailable = ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification)
    }

    // MARK: - Konfiguration

    /// Konfiguriert die AR-Session für maximale LiDAR-Qualität
    func configure(for mode: ScanMode, wallHeight: Float = 0.20) {
        let configuration = ARWorldTrackingConfiguration()

        // Maximale Mesh-Qualität aktivieren
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
            configuration.sceneReconstruction = .meshWithClassification
        } else if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            configuration.sceneReconstruction = .mesh
        }

        // Höchste Auflösung für den LiDAR-Sensor
        configuration.frameSemantics = [.sceneDepth, .smoothedSceneDepth]

        // Umgebungslicht für bessere Texturerkennung
        configuration.environmentTexturing = .automatic
        configuration.isAutoFocusEnabled = true

        // Plane Detection für Boden/Wand-Erkennung
        switch mode {
        case .surface:
            configuration.planeDetection = [.horizontal, .vertical]
        case .floor:
            configuration.planeDetection = [.horizontal, .vertical]
        }

        let session = ARSession()
        session.delegate = self
        session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        self.session = session
    }

    // MARK: - Steuerung

    func stopCapture() {
        session?.pause()
    }

    func resumeCapture() {
        guard let session = session, let config = session.configuration else { return }
        session.run(config)
    }

    // MARK: - Datenerfassung

    /// Sammelt alle erfassten Mesh-Daten
    func collectMeshData() -> MeshData {
        var vertices: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var faces: [[UInt32]] = []
        var classifications: [ARMeshClassification] = []

        for anchor in meshAnchors {
            let meshGeometry = anchor.geometry
            let transform = anchor.transform

            // Vertices mit Transformation extrahieren
            let vertexBuffer = meshGeometry.vertices
            let vertexCount = vertexBuffer.count
            let baseVertexIndex = UInt32(vertices.count)

            for i in 0..<vertexCount {
                let vertex = vertexBuffer[i]
                let localPosition = SIMD3<Float>(vertex.0, vertex.1, vertex.2)

                // In Weltkoordinaten transformieren
                let worldPosition = transform * SIMD4<Float>(localPosition, 1.0)
                vertices.append(SIMD3<Float>(worldPosition.x, worldPosition.y, worldPosition.z))
            }

            // Normalen extrahieren
            let normalBuffer = meshGeometry.normals
            for i in 0..<normalBuffer.count {
                let normal = normalBuffer[i]
                let localNormal = SIMD3<Float>(normal.0, normal.1, normal.2)

                let worldNormal = simd_make_float3(
                    transform * SIMD4<Float>(localNormal, 0.0)
                )
                normals.append(normalize(worldNormal))
            }

            // Faces extrahieren (Dreiecke)
            let faceBuffer = meshGeometry.faces
            let indexCountPerFace = faceBuffer.indexCountPerPrimitive

            for i in 0..<faceBuffer.count {
                var faceIndices: [UInt32] = []
                for j in 0..<indexCountPerFace {
                    let index = faceBuffer[i * indexCountPerFace + j]
                    faceIndices.append(baseVertexIndex + index)
                }
                faces.append(faceIndices)
            }

            // Klassifikationen
            let classBuffer = meshGeometry.classification
            for i in 0..<meshGeometry.faces.count {
                let classification = classBuffer[i]
                classifications.append(classification)
            }
        }

        return MeshData(
            vertices: vertices,
            normals: normals,
            faces: faces,
            classifications: classifications
        )
    }

    // MARK: - Scanpunkt-Erkennung

    /// Erkennt runde Scanpunkte in der Szene anhand von Tiefendaten
    func detectScanPoints(in frame: ARFrame) -> [ScanPoint] {
        guard let depthMap = frame.smoothedSceneDepth ?? frame.sceneDepth else {
            return []
        }

        var detectedPoints: [ScanPoint] = []

        let depthData = depthMap.depthMap
        let confidenceMap = depthMap.confidenceMap

        // Scanpunkte sind runde Marker mit hohem Kontrast
        // Hier wird nach kreisförmigen Mustern in der Tiefenkarte gesucht
        let width = CVPixelBufferGetWidth(depthData)
        let height = CVPixelBufferGetHeight(depthData)

        CVPixelBufferLockBaseAddress(depthData, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthData, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(depthData) else {
            return detectedPoints
        }

        let floatBuffer = baseAddress.assumingMemoryBound(to: Float32.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(depthData) / MemoryLayout<Float32>.size

        // Scanpunkte durch lokale Tiefenvariation erkennen
        let stepSize = 8  // Suchschrittweite
        for y in stride(from: stepSize, to: height - stepSize, by: stepSize) {
            for x in stride(from: stepSize, to: width - stepSize, by: stepSize) {
                let centerDepth = floatBuffer[y * bytesPerRow + x]

                // Kreisförmige Nachbarschaft prüfen
                var depthVariance: Float = 0
                var sampleCount: Float = 0
                let radius = 4

                for dy in -radius...radius {
                    for dx in -radius...radius {
                        let dist = sqrt(Float(dx * dx + dy * dy))
                        if dist <= Float(radius) {
                            let sampleDepth = floatBuffer[(y + dy) * bytesPerRow + (x + dx)]
                            let diff = abs(sampleDepth - centerDepth)
                            depthVariance += diff
                            sampleCount += 1
                        }
                    }
                }

                depthVariance /= sampleCount

                // Niedriger Varianzwert = flacher Bereich = potentieller Scanpunkt
                if depthVariance < 0.001 && centerDepth > 0 && centerDepth < 5.0 {
                    // 2D-Position in 3D umrechnen
                    let intrinsics = frame.camera.intrinsics
                    let fx = intrinsics[0][0]
                    let fy = intrinsics[1][1]
                    let cx = intrinsics[2][0]
                    let cy = intrinsics[2][1]

                    let worldX = (Float(x) - cx) * centerDepth / fx
                    let worldY = (Float(y) - cy) * centerDepth / fy

                    let position = SIMD3<Float>(worldX, worldY, centerDepth)
                    let point = ScanPoint(
                        position: position,
                        normal: SIMD3<Float>(0, 0, -1),
                        radius: 0.01,
                        isDetected: true
                    )
                    detectedPoints.append(point)
                }
            }
        }

        return detectedPoints
    }

    // MARK: - Coverage-Tracking

    /// Berechnet nicht gescannte Bereiche
    func calculateUncoveredRegions(
        scannedArea: BoundingBox,
        meshAnchors: [ARMeshAnchor]
    ) -> [UncoveredRegion] {
        var uncoveredRegions: [UncoveredRegion] = []

        // Raster über den gescannten Bereich legen
        let gridResolution: Float = 0.05  // 5 cm Raster
        let minX = scannedArea.min.x
        let maxX = scannedArea.max.x
        let minZ = scannedArea.min.z
        let maxZ = scannedArea.max.z

        var coveredCells = Set<String>()

        // Mesh-Vertices auf Rasterzellen abbilden
        for anchor in meshAnchors {
            let geometry = anchor.geometry
            let transform = anchor.transform

            for i in 0..<geometry.vertices.count {
                let vertex = geometry.vertices[i]
                let localPos = SIMD3<Float>(vertex.0, vertex.1, vertex.2)
                let worldPos = transform * SIMD4<Float>(localPos, 1.0)

                let cellX = Int((worldPos.x - minX) / gridResolution)
                let cellZ = Int((worldPos.z - minZ) / gridResolution)
                coveredCells.insert("\(cellX),\(cellZ)")
            }
        }

        // Nicht abgedeckte Zellen als UncoveredRegions markieren
        let totalCellsX = Int((maxX - minX) / gridResolution)
        let totalCellsZ = Int((maxZ - minZ) / gridResolution)

        for cellX in 0..<totalCellsX {
            for cellZ in 0..<totalCellsZ {
                let key = "\(cellX),\(cellZ)"
                if !coveredCells.contains(key) {
                    let centerX = minX + Float(cellX) * gridResolution + gridResolution / 2
                    let centerZ = minZ + Float(cellZ) * gridResolution + gridResolution / 2
                    let center = SIMD3<Float>(centerX, scannedArea.center.y, centerZ)

                    // Severity basierend auf Größe der zusammenhängenden Lücke bestimmen
                    let uncoveredNeighbors = countUncoveredNeighbors(
                        cellX: cellX, cellZ: cellZ,
                        coveredCells: coveredCells,
                        totalX: totalCellsX, totalZ: totalCellsZ
                    )

                    let severity: CoverageSeverity
                    switch uncoveredNeighbors {
                    case 0...2: severity = .minor
                    case 3...6: severity = .moderate
                    default: severity = .major
                    }

                    uncoveredRegions.append(UncoveredRegion(
                        center: center,
                        radius: gridResolution / 2,
                        severity: severity
                    ))
                }
            }
        }

        return uncoveredRegions
    }

    private func countUncoveredNeighbors(
        cellX: Int, cellZ: Int,
        coveredCells: Set<String>,
        totalX: Int, totalZ: Int
    ) -> Int {
        var count = 0
        for dx in -1...1 {
            for dz in -1...1 {
                if dx == 0 && dz == 0 { continue }
                let nx = cellX + dx
                let nz = cellZ + dz
                if nx >= 0 && nx < totalX && nz >= 0 && nz < totalZ {
                    if !coveredCells.contains("\(nx),\(nz)") {
                        count += 1
                    }
                }
            }
        }
        return count
    }
}

// MARK: - ARSessionDelegate

extension LiDARService: ARSessionDelegate {
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        DispatchQueue.main.async {
            self.currentFrame = frame
        }
    }

    func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        let newMeshAnchors = anchors.compactMap { $0 as? ARMeshAnchor }
        DispatchQueue.main.async {
            self.meshAnchors.append(contentsOf: newMeshAnchors)
        }
    }

    func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        for anchor in anchors {
            guard let meshAnchor = anchor as? ARMeshAnchor else { continue }
            DispatchQueue.main.async {
                if let index = self.meshAnchors.firstIndex(where: { $0.identifier == meshAnchor.identifier }) {
                    self.meshAnchors[index] = meshAnchor
                }
            }
        }
    }

    func session(_ session: ARSession, didRemove anchors: [ARAnchor]) {
        let removedIDs = Set(anchors.map { $0.identifier })
        DispatchQueue.main.async {
            self.meshAnchors.removeAll { removedIDs.contains($0.identifier) }
        }
    }
}

// MARK: - Vertex Buffer Helfer

extension ARGeometrySource {
    subscript(index: Int) -> (Float, Float, Float) {
        assert(googledComponentsPerVector == 3, "Expected 3 components per vertex")
        assert(componentsPerVector == 3)
        let byteOffset = offset + stride * index
        let buffer = self.buffer.contents()
        return buffer.advanced(by: byteOffset).assumingMemoryBound(to: (Float, Float, Float).self).pointee
    }

    /// Workaround property to access componentsPerVector
    private var googledComponentsPerVector: Int {
        return componentsPerVector
    }
}

extension ARGeometryElement {
    subscript(index: Int) -> UInt32 {
        let byteOffset = index * MemoryLayout<UInt32>.size
        return buffer.contents().advanced(by: byteOffset).assumingMemoryBound(to: UInt32.self).pointee
    }
}

extension ARMeshClassification {
    // Zugriff auf Klassifikationsdaten
}

extension ARGeometrySource {
    // Classification helper
}
