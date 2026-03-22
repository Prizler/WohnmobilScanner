import Foundation
import simd
import ARKit

// MARK: - Oberflächenmaterial

/// Materialtypen die durch die KI-Klassifikation erkannt werden können
enum SurfaceMaterial: String, CaseIterable {
    case holz = "Holz"
    case metall = "Metall"
    case kunststoff = "Kunststoff"
    case stoff = "Stoff"
    case glas = "Glas"
    case keramik = "Keramik"
    case unknown = "Unbekannt"
}

// MARK: - Klassifizierte Region

/// Zusammenhängender Oberflächenbereich mit einheitlicher Materialklassifikation
struct ClassifiedRegion: Identifiable {
    let id: UUID
    let material: SurfaceMaterial
    let confidence: Float
    let vertices: [SIMD3<Float>]
    let boundingBox: BoundingBox
    let area: Float
}

// MARK: - KI-Service zur Oberflächenklassifikation

/// Analysiert gescannte Oberflächen und klassifiziert das Material anhand
/// von Tiefenmustern und Mesh-Geometrie (Rauigkeit, Krümmung, Ebenheit).
class SurfaceClassificationService {

    // MARK: - Materialprofil

    /// Referenz-Feature-Vektor für ein bekanntes Material
    private struct MaterialProfile {
        let material: SurfaceMaterial
        let roughnessRange: ClosedRange<Float>
        let curvatureRange: ClosedRange<Float>
        let flatnessRange: ClosedRange<Float>
        let edgeVarianceRange: ClosedRange<Float>
    }

    /// Aus dem Mesh extrahierter Feature-Vektor für einen Oberflächenbereich
    private struct SurfaceFeatures {
        let roughness: Float       // Varianz der Normalen
        let curvature: Float       // Mittlere lokale Krümmung
        let flatness: Float        // Anteil koplanarer Dreiecke
        let edgeVariance: Float    // Varianz der Kantenlängen
    }

    // MARK: - Bekannte Materialprofile

    private let materialProfiles: [MaterialProfile] = [
        MaterialProfile(
            material: .holz,
            roughnessRange: 0.02...0.15,
            curvatureRange: 0.0...0.05,
            flatnessRange: 0.7...1.0,
            edgeVarianceRange: 0.01...0.08
        ),
        MaterialProfile(
            material: .metall,
            roughnessRange: 0.0...0.03,
            curvatureRange: 0.0...0.3,
            flatnessRange: 0.85...1.0,
            edgeVarianceRange: 0.0...0.03
        ),
        MaterialProfile(
            material: .kunststoff,
            roughnessRange: 0.01...0.08,
            curvatureRange: 0.0...0.2,
            flatnessRange: 0.6...1.0,
            edgeVarianceRange: 0.01...0.06
        ),
        MaterialProfile(
            material: .stoff,
            roughnessRange: 0.1...0.5,
            curvatureRange: 0.05...0.4,
            flatnessRange: 0.1...0.6,
            edgeVarianceRange: 0.05...0.3
        ),
        MaterialProfile(
            material: .glas,
            roughnessRange: 0.0...0.01,
            curvatureRange: 0.0...0.02,
            flatnessRange: 0.95...1.0,
            edgeVarianceRange: 0.0...0.02
        ),
        MaterialProfile(
            material: .keramik,
            roughnessRange: 0.0...0.04,
            curvatureRange: 0.0...0.1,
            flatnessRange: 0.8...1.0,
            edgeVarianceRange: 0.0...0.04
        )
    ]

    // MARK: - Konfiguration

    /// Minimale Anzahl von Dreiecken pro klassifizierter Region
    private let minimumFacesPerRegion = 10

    /// Radius für die lokale Feature-Berechnung (in Metern)
    private let localAnalysisRadius: Float = 0.05

    // MARK: - Öffentliche Schnittstelle

    /// Klassifiziert alle Oberflächen im Mesh nach Materialtyp.
    ///
    /// Analysiert lokale Rauigkeit, Krümmung und Ebenheit jeder Dreiecksfläche,
    /// vergleicht die Feature-Vektoren mit bekannten Materialprofilen und
    /// gruppiert benachbarte Dreiecke gleicher Klassifikation zu Regionen.
    ///
    /// - Parameter meshData: Die zu analysierende Mesh-Geometrie.
    /// - Returns: Sortiertes Array von `ClassifiedRegion` nach Flächengröße absteigend.
    func classifySurfaces(in meshData: MeshData) async -> [ClassifiedRegion] {
        guard !meshData.isEmpty, meshData.faces.count >= minimumFacesPerRegion else {
            return []
        }

        // Adjazenz-Tabelle aufbauen (Face -> benachbarte Faces)
        let adjacency = buildFaceAdjacency(meshData: meshData)

        // Feature-Vektoren pro Dreieck berechnen
        let faceFeatures = computePerFaceFeatures(meshData: meshData)

        // Jedes Dreieck klassifizieren
        let faceClassifications = faceFeatures.map { features -> (SurfaceMaterial, Float) in
            classifyFeatures(features)
        }

        // Benachbarte Dreiecke gleicher Klassifikation zu Regionen zusammenführen
        let regions = groupFacesIntoRegions(
            meshData: meshData,
            faceClassifications: faceClassifications,
            adjacency: adjacency
        )

        return regions.sorted { $0.area > $1.area }
    }

    // MARK: - Adjazenz-Berechnung

    /// Erstellt eine Tabelle welche Dreiecke eine gemeinsame Kante teilen
    private func buildFaceAdjacency(meshData: MeshData) -> [[Int]] {
        var edgeToFaces: [UInt64: [Int]] = [:]
        let faceCount = meshData.faces.count

        for (faceIndex, face) in meshData.faces.enumerated() {
            guard face.count >= 3 else { continue }
            for i in 0..<face.count {
                let v0 = face[i]
                let v1 = face[(i + 1) % face.count]
                let edgeKey = edgeHashKey(v0, v1)
                edgeToFaces[edgeKey, default: []].append(faceIndex)
            }
        }

        var adjacency = [[Int]](repeating: [], count: faceCount)
        for (_, faces) in edgeToFaces {
            if faces.count == 2 {
                adjacency[faces[0]].append(faces[1])
                adjacency[faces[1]].append(faces[0])
            }
        }

        return adjacency
    }

    /// Erzeugt einen eindeutigen Hash-Schlüssel für eine Kante (unabhängig von der Reihenfolge)
    private func edgeHashKey(_ a: UInt32, _ b: UInt32) -> UInt64 {
        let lo = min(a, b)
        let hi = max(a, b)
        return UInt64(lo) << 32 | UInt64(hi)
    }

    // MARK: - Feature-Berechnung pro Dreieck

    /// Berechnet den Feature-Vektor für jedes Dreieck im Mesh
    private func computePerFaceFeatures(meshData: MeshData) -> [SurfaceFeatures] {
        let vertices = meshData.vertices
        let normals = meshData.normals
        let faces = meshData.faces

        return faces.map { face -> SurfaceFeatures in
            guard face.count >= 3 else {
                return SurfaceFeatures(roughness: 0, curvature: 0, flatness: 1, edgeVariance: 0)
            }

            let faceCenter = computeFaceCenter(face: face, vertices: vertices)

            // Benachbarte Vertices im Umkreis sammeln
            let nearbyIndices = findNearbyVertices(
                center: faceCenter,
                vertices: vertices,
                radius: localAnalysisRadius
            )

            // Rauigkeit: Varianz der Normalen im lokalen Bereich
            let roughness = computeNormalVariance(indices: nearbyIndices, normals: normals)

            // Krümmung: Durchschnittliche Winkeländerung zwischen Nachbar-Normalen
            let curvature = computeLocalCurvature(indices: nearbyIndices, normals: normals, vertices: vertices)

            // Ebenheit: Anteil der Normalen die ähnlich zur mittleren Normalen ausgerichtet sind
            let flatness = computeFlatness(indices: nearbyIndices, normals: normals)

            // Kantenlängen-Varianz im lokalen Bereich
            let edgeVariance = computeEdgeLengthVariance(face: face, vertices: vertices)

            return SurfaceFeatures(
                roughness: roughness,
                curvature: curvature,
                flatness: flatness,
                edgeVariance: edgeVariance
            )
        }
    }

    /// Berechnet den Schwerpunkt eines Dreiecks
    private func computeFaceCenter(face: [UInt32], vertices: [SIMD3<Float>]) -> SIMD3<Float> {
        var center = SIMD3<Float>.zero
        var count: Float = 0
        for idx in face {
            let i = Int(idx)
            guard i < vertices.count else { continue }
            center += vertices[i]
            count += 1
        }
        return count > 0 ? center / count : .zero
    }

    /// Findet alle Vertex-Indizes innerhalb eines Radius um einen Punkt
    private func findNearbyVertices(center: SIMD3<Float>, vertices: [SIMD3<Float>], radius: Float) -> [Int] {
        let rSquared = radius * radius
        var result: [Int] = []
        for (i, v) in vertices.enumerated() {
            let diff = v - center
            if simd_dot(diff, diff) <= rSquared {
                result.append(i)
            }
        }
        return result
    }

    /// Berechnet die Varianz der Vertex-Normalen (Maß für Rauigkeit)
    private func computeNormalVariance(indices: [Int], normals: [SIMD3<Float>]) -> Float {
        guard indices.count > 1 else { return 0 }

        let validNormals = indices.compactMap { i -> SIMD3<Float>? in
            i < normals.count ? normals[i] : nil
        }
        guard validNormals.count > 1 else { return 0 }

        let mean = validNormals.reduce(SIMD3<Float>.zero, +) / Float(validNormals.count)
        let variance = validNormals.reduce(Float(0)) { sum, n in
            let diff = n - mean
            return sum + simd_dot(diff, diff)
        } / Float(validNormals.count)

        return variance
    }

    /// Berechnet die lokale Krümmung durch Winkelunterschiede benachbarter Normalen
    private func computeLocalCurvature(indices: [Int], normals: [SIMD3<Float>], vertices: [SIMD3<Float>]) -> Float {
        guard indices.count > 2 else { return 0 }

        var totalAngleChange: Float = 0
        var pairCount: Float = 0

        // Stichproben-basiert: Vergleiche zufällig gewählte Nachbarpaare
        let sampleCount = min(indices.count, 20)
        let step = max(1, indices.count / sampleCount)

        for i in stride(from: 0, to: indices.count - step, by: step) {
            let idx0 = indices[i]
            let idx1 = indices[min(i + step, indices.count - 1)]
            guard idx0 < normals.count, idx1 < normals.count else { continue }

            let n0 = normals[idx0]
            let n1 = normals[idx1]
            let dotProduct = simd_clamp(simd_dot(n0, n1), -1.0, 1.0)
            let angle = acos(dotProduct)

            let v0 = vertices[idx0]
            let v1 = vertices[idx1]
            let dist = simd_length(v1 - v0)
            if dist > 0 {
                totalAngleChange += angle / dist
                pairCount += 1
            }
        }

        return pairCount > 0 ? totalAngleChange / pairCount : 0
    }

    /// Berechnet die Ebenheit: Anteil gleichgerichteter Normalen
    private func computeFlatness(indices: [Int], normals: [SIMD3<Float>]) -> Float {
        guard indices.count > 1 else { return 1.0 }

        let validNormals = indices.compactMap { i -> SIMD3<Float>? in
            i < normals.count ? normals[i] : nil
        }
        guard validNormals.count > 1 else { return 1.0 }

        let meanNormal = simd_normalize(validNormals.reduce(SIMD3<Float>.zero, +))
        let alignedCount = validNormals.filter { n in
            simd_dot(n, meanNormal) > 0.95
        }.count

        return Float(alignedCount) / Float(validNormals.count)
    }

    /// Berechnet die Varianz der Kantenlängen eines Dreiecks
    private func computeEdgeLengthVariance(face: [UInt32], vertices: [SIMD3<Float>]) -> Float {
        guard face.count >= 3 else { return 0 }

        var edgeLengths: [Float] = []
        for i in 0..<face.count {
            let v0 = Int(face[i])
            let v1 = Int(face[(i + 1) % face.count])
            guard v0 < vertices.count, v1 < vertices.count else { continue }
            edgeLengths.append(simd_length(vertices[v1] - vertices[v0]))
        }
        guard edgeLengths.count > 1 else { return 0 }

        let mean = edgeLengths.reduce(0, +) / Float(edgeLengths.count)
        let variance = edgeLengths.reduce(Float(0)) { sum, l in
            let diff = l - mean
            return sum + diff * diff
        } / Float(edgeLengths.count)

        return variance
    }

    // MARK: - Feature-Klassifikation

    /// Vergleicht einen Feature-Vektor mit den Materialprofilen und gibt das
    /// wahrscheinlichste Material mit Konfidenzwert zurück
    private func classifyFeatures(_ features: SurfaceFeatures) -> (SurfaceMaterial, Float) {
        var bestMaterial: SurfaceMaterial = .unknown
        var bestScore: Float = 0

        for profile in materialProfiles {
            let roughnessScore = rangeScore(features.roughness, range: profile.roughnessRange)
            let curvatureScore = rangeScore(features.curvature, range: profile.curvatureRange)
            let flatnessScore = rangeScore(features.flatness, range: profile.flatnessRange)
            let edgeScore = rangeScore(features.edgeVariance, range: profile.edgeVarianceRange)

            // Gewichteter Gesamtscore
            let totalScore = roughnessScore * 0.35 + curvatureScore * 0.2 + flatnessScore * 0.3 + edgeScore * 0.15

            if totalScore > bestScore {
                bestScore = totalScore
                bestMaterial = profile.material
            }
        }

        // Minimale Konfidenz für eine gültige Klassifikation
        if bestScore < 0.3 {
            return (.unknown, bestScore)
        }

        return (bestMaterial, bestScore)
    }

    /// Berechnet einen Score (0-1) wie gut ein Wert in einen Referenzbereich passt
    private func rangeScore(_ value: Float, range: ClosedRange<Float>) -> Float {
        if range.contains(value) {
            // Innerhalb: Score basierend auf Position im Bereich (Mitte = beste)
            let rangeWidth = range.upperBound - range.lowerBound
            guard rangeWidth > 0 else { return 1.0 }
            let center = (range.lowerBound + range.upperBound) / 2
            let distFromCenter = abs(value - center)
            let halfWidth = rangeWidth / 2
            return 1.0 - (distFromCenter / halfWidth) * 0.3
        } else {
            // Außerhalb: Score fällt mit Abstand ab
            let distFromRange: Float
            if value < range.lowerBound {
                distFromRange = range.lowerBound - value
            } else {
                distFromRange = value - range.upperBound
            }
            let rangeWidth = max(range.upperBound - range.lowerBound, 0.01)
            return max(0, 1.0 - distFromRange / rangeWidth)
        }
    }

    // MARK: - Regionen-Gruppierung

    /// Gruppiert benachbarte Dreiecke mit gleicher Materialklassifikation zu Regionen
    private func groupFacesIntoRegions(
        meshData: MeshData,
        faceClassifications: [(SurfaceMaterial, Float)],
        adjacency: [[Int]]
    ) -> [ClassifiedRegion] {
        let faceCount = meshData.faces.count
        var visited = [Bool](repeating: false, count: faceCount)
        var regions: [ClassifiedRegion] = []

        for startFace in 0..<faceCount {
            guard !visited[startFace] else { continue }

            let (material, _) = faceClassifications[startFace]
            visited[startFace] = true

            // BFS: Alle benachbarten Dreiecke mit gleichem Material sammeln
            var regionFaces: [Int] = [startFace]
            var queue: [Int] = [startFace]
            var totalConfidence: Float = faceClassifications[startFace].1

            while !queue.isEmpty {
                let current = queue.removeFirst()
                for neighbor in adjacency[current] {
                    guard !visited[neighbor] else { continue }
                    let (neighborMaterial, neighborConfidence) = faceClassifications[neighbor]
                    guard neighborMaterial == material else { continue }
                    visited[neighbor] = true
                    regionFaces.append(neighbor)
                    totalConfidence += neighborConfidence
                    queue.append(neighbor)
                }
            }

            // Zu kleine Regionen verwerfen
            guard regionFaces.count >= minimumFacesPerRegion else { continue }

            // Vertices der Region sammeln
            var vertexIndexSet = Set<UInt32>()
            for faceIdx in regionFaces {
                for vIdx in meshData.faces[faceIdx] {
                    vertexIndexSet.insert(vIdx)
                }
            }

            let regionVertices = vertexIndexSet.compactMap { idx -> SIMD3<Float>? in
                let i = Int(idx)
                return i < meshData.vertices.count ? meshData.vertices[i] : nil
            }

            guard !regionVertices.isEmpty else { continue }

            // Bounding Box berechnen
            var minP = regionVertices[0]
            var maxP = regionVertices[0]
            for v in regionVertices {
                minP = min(minP, v)
                maxP = max(maxP, v)
            }
            let bbox = BoundingBox(min: minP, max: maxP)

            // Flächeninhalt aller Dreiecke der Region summieren
            let area = regionFaces.reduce(Float(0)) { sum, faceIdx in
                sum + triangleArea(face: meshData.faces[faceIdx], vertices: meshData.vertices)
            }

            let avgConfidence = totalConfidence / Float(regionFaces.count)

            regions.append(ClassifiedRegion(
                id: UUID(),
                material: material,
                confidence: avgConfidence,
                vertices: regionVertices,
                boundingBox: bbox,
                area: area
            ))
        }

        return regions
    }

    /// Berechnet die Fläche eines Dreiecks aus seinen Vertex-Indizes
    private func triangleArea(face: [UInt32], vertices: [SIMD3<Float>]) -> Float {
        guard face.count >= 3 else { return 0 }
        let i0 = Int(face[0]), i1 = Int(face[1]), i2 = Int(face[2])
        guard i0 < vertices.count, i1 < vertices.count, i2 < vertices.count else { return 0 }

        let edge1 = vertices[i1] - vertices[i0]
        let edge2 = vertices[i2] - vertices[i0]
        return simd_length(simd_cross(edge1, edge2)) * 0.5
    }
}
