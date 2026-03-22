import Foundation
import simd
import ARKit

/// Verarbeitet und optimiert Mesh-Daten für maximale Qualität
class MeshProcessingService {

    // MARK: - Mesh-Optimierung

    /// Optimiert das Mesh für maximale Qualität ohne Detailverlust
    func optimizeMesh(_ meshData: MeshData) -> MeshData {
        var optimized = meshData

        // 1. Doppelte Vertices entfernen (Deduplizierung)
        optimized = deduplicateVertices(optimized)

        // 2. Degenerierte Dreiecke entfernen
        optimized = removeDegenerateTriangles(optimized)

        // 3. Normalen neu berechnen für glatte Oberflächen
        optimized = recalculateNormals(optimized)

        return optimized
    }

    /// Vereinfacht das Mesh (optional, für kleinere Dateigröße)
    func simplifyMesh(_ meshData: MeshData, ratio: Float) -> MeshData {
        guard ratio < 1.0 else { return meshData }

        let targetFaceCount = Int(Float(meshData.faceCount) * ratio)
        return quadricDecimation(meshData, targetFaceCount: targetFaceCount)
    }

    // MARK: - Qualitätsmetriken

    func calculateQualityMetrics(_ meshData: MeshData) -> ScanQualityMetrics {
        var metrics = ScanQualityMetrics()

        metrics.totalVertexCount = meshData.vertexCount
        metrics.totalFaceCount = meshData.faceCount

        // Punktdichte berechnen
        if let bbox = meshData.boundingBox {
            let area = bbox.size.x * bbox.size.z  // Grundfläche in m²
            let areaInCm2 = area * 10000
            metrics.pointDensity = areaInCm2 > 0 ? Float(meshData.vertexCount) / areaInCm2 : 0
        }

        // Durchschnittliche Konfidenz basierend auf Mesh-Dichte
        let avgEdgeLength = calculateAverageEdgeLength(meshData)
        // Kürzere Kanten = höhere Konfidenz (feineres Mesh)
        metrics.averageConfidence = min(1.0, 0.005 / max(avgEdgeLength, 0.001))

        // Coverage-Ratio (vereinfacht: basierend auf Mesh-Vollständigkeit)
        metrics.coverageRatio = estimateCoverage(meshData)

        return metrics
    }

    // MARK: - Private Methoden

    private func deduplicateVertices(_ meshData: MeshData) -> MeshData {
        let threshold: Float = 0.0001  // 0.1 mm Toleranz

        var uniqueVertices: [SIMD3<Float>] = []
        var uniqueNormals: [SIMD3<Float>] = []
        var vertexMapping: [Int: UInt32] = [:]

        for i in 0..<meshData.vertices.count {
            let vertex = meshData.vertices[i]

            // Prüfe ob ein ähnlicher Vertex bereits existiert
            var foundIndex: UInt32?
            for (j, existing) in uniqueVertices.enumerated() {
                if simd_distance(vertex, existing) < threshold {
                    foundIndex = UInt32(j)
                    break
                }
            }

            if let existingIndex = foundIndex {
                vertexMapping[i] = existingIndex
            } else {
                vertexMapping[i] = UInt32(uniqueVertices.count)
                uniqueVertices.append(vertex)
                if i < meshData.normals.count {
                    uniqueNormals.append(meshData.normals[i])
                }
            }
        }

        // Faces mit neuen Indizes aktualisieren
        let newFaces = meshData.faces.map { face in
            face.map { index in vertexMapping[Int(index)] ?? index }
        }

        return MeshData(
            vertices: uniqueVertices,
            normals: uniqueNormals,
            faces: newFaces,
            classifications: meshData.classifications
        )
    }

    private func removeDegenerateTriangles(_ meshData: MeshData) -> MeshData {
        let minArea: Float = 1e-10

        let validFaces = meshData.faces.filter { face in
            guard face.count >= 3 else { return false }
            let v0 = meshData.vertices[Int(face[0])]
            let v1 = meshData.vertices[Int(face[1])]
            let v2 = meshData.vertices[Int(face[2])]

            let edge1 = v1 - v0
            let edge2 = v2 - v0
            let crossProduct = simd_cross(edge1, edge2)
            let area = simd_length(crossProduct) / 2.0

            return area > minArea
        }

        var validClassifications = meshData.classifications
        if !validClassifications.isEmpty {
            validClassifications = meshData.faces.enumerated()
                .filter { index, face in
                    guard face.count >= 3 else { return false }
                    let v0 = meshData.vertices[Int(face[0])]
                    let v1 = meshData.vertices[Int(face[1])]
                    let v2 = meshData.vertices[Int(face[2])]
                    let edge1 = v1 - v0
                    let edge2 = v2 - v0
                    let area = simd_length(simd_cross(edge1, edge2)) / 2.0
                    return area > minArea
                }
                .compactMap { index, _ in
                    index < meshData.classifications.count ? meshData.classifications[index] : nil
                }
        }

        return MeshData(
            vertices: meshData.vertices,
            normals: meshData.normals,
            faces: validFaces,
            classifications: validClassifications
        )
    }

    private func recalculateNormals(_ meshData: MeshData) -> MeshData {
        var normals = [SIMD3<Float>](repeating: .zero, count: meshData.vertices.count)

        // Flächennormalen berechnen und zu Vertex-Normalen akkumulieren
        for face in meshData.faces {
            guard face.count >= 3 else { continue }
            let v0 = meshData.vertices[Int(face[0])]
            let v1 = meshData.vertices[Int(face[1])]
            let v2 = meshData.vertices[Int(face[2])]

            let edge1 = v1 - v0
            let edge2 = v2 - v0
            let faceNormal = simd_cross(edge1, edge2)

            for index in face {
                normals[Int(index)] += faceNormal
            }
        }

        // Normalen normalisieren
        normals = normals.map { normal in
            let length = simd_length(normal)
            return length > 0 ? normal / length : SIMD3<Float>(0, 1, 0)
        }

        return MeshData(
            vertices: meshData.vertices,
            normals: normals,
            faces: meshData.faces,
            classifications: meshData.classifications
        )
    }

    private func quadricDecimation(_ meshData: MeshData, targetFaceCount: Int) -> MeshData {
        // Vereinfachte Edge-Collapse-Implementierung
        // In Produktion sollte hier ein vollständiger QEM-Algorithmus stehen
        guard targetFaceCount < meshData.faceCount else { return meshData }

        var result = meshData
        var currentFaceCount = result.faceCount

        while currentFaceCount > targetFaceCount {
            // Finde kürzeste Kante
            var shortestLength: Float = .infinity
            var shortestEdge: (Int, Int)?

            for face in result.faces {
                for i in 0..<face.count {
                    let a = Int(face[i])
                    let b = Int(face[(i + 1) % face.count])
                    let length = simd_distance(result.vertices[a], result.vertices[b])
                    if length < shortestLength {
                        shortestLength = length
                        shortestEdge = (a, b)
                    }
                }
            }

            guard let edge = shortestEdge else { break }

            // Edge Collapse: Vertex b wird zu Vertex a verschoben
            let midpoint = (result.vertices[edge.0] + result.vertices[edge.1]) / 2
            result.vertices[edge.0] = midpoint

            // Faces aktualisieren
            let indexB = UInt32(edge.1)
            let indexA = UInt32(edge.0)

            result.faces = result.faces.compactMap { face in
                var newFace = face.map { $0 == indexB ? indexA : $0 }
                // Degenerierte Dreiecke entfernen
                let uniqueIndices = Set(newFace)
                return uniqueIndices.count >= 3 ? newFace : nil
            }

            currentFaceCount = result.faces.count
        }

        return result
    }

    private func calculateAverageEdgeLength(_ meshData: MeshData) -> Float {
        var totalLength: Float = 0
        var edgeCount: Float = 0

        for face in meshData.faces {
            for i in 0..<face.count {
                let a = meshData.vertices[Int(face[i])]
                let b = meshData.vertices[Int(face[(i + 1) % face.count])]
                totalLength += simd_distance(a, b)
                edgeCount += 1
            }
        }

        return edgeCount > 0 ? totalLength / edgeCount : 0
    }

    private func estimateCoverage(_ meshData: MeshData) -> Float {
        guard let bbox = meshData.boundingBox else { return 0 }

        // Einfache Schätzung basierend auf der Mesh-Dichte
        let resolution: Float = 0.02  // 2 cm Raster
        let cellsX = Int(bbox.size.x / resolution) + 1
        let cellsZ = Int(bbox.size.z / resolution) + 1
        let totalCells = cellsX * cellsZ

        guard totalCells > 0 else { return 0 }

        var coveredCells = Set<String>()
        for vertex in meshData.vertices {
            let cellX = Int((vertex.x - bbox.min.x) / resolution)
            let cellZ = Int((vertex.z - bbox.min.z) / resolution)
            coveredCells.insert("\(cellX),\(cellZ)")
        }

        return Float(coveredCells.count) / Float(totalCells)
    }
}
