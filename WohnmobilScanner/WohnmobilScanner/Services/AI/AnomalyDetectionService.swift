import Foundation
import simd
import ARKit

// MARK: - Anomalie-Typen

/// Typen von Oberflächenanomalien die erkannt werden können
enum AnomalyType: String, CaseIterable {
    case dent = "Delle"
    case bump = "Beule"
    case scratch = "Kratzer"
    case crack = "Riss"
    case deformation = "Verformung"
    case warp = "Verzug"
}

// MARK: - Erkannte Oberflächenanomalie

/// Beschreibt eine einzelne erkannte Anomalie auf der gescannten Oberfläche
struct SurfaceAnomaly: Identifiable {
    let id: UUID
    let type: AnomalyType
    let position: SIMD3<Float>          // Zentrum der Anomalie
    let extent: SIMD3<Float>            // Ausdehnung (Breite, Höhe, Tiefe)
    let depth: Float                     // Maximale Tiefe/Höhe der Abweichung (negativ=Delle, positiv=Beule)
    let confidence: Float                // 0.0 - 1.0
    let affectedVertices: [Int]          // Indizes der betroffenen Vertices
}

// MARK: - KI-Anomalieerkennung

/// Erkennt Oberflächenanomalien wie Dellen, Kratzer, Beulen und Verformungen
/// durch Vergleich mit einer lokalen Referenzoberfläche.
class AnomalyDetectionService {

    // MARK: - Konfiguration

    /// Radius für die lokale Referenzebenen-Berechnung (in Metern)
    private let referenceRadius: Float = 0.05

    /// Minimale Abweichung von der Referenzebene für eine Anomalie (in Metern)
    private let minimumDeviation: Float = 0.002

    /// Minimale Anzahl zusammenhängender Anomalie-Vertices
    private let minimumAnomalySize = 5

    /// Minimale Konfidenz für die Ausgabe
    private let minimumConfidence: Float = 0.3

    /// Elongation-Schwellwert: Verhältnis Länge/Breite ab dem eine Anomalie als Kratzer gilt
    private let scratchElongationThreshold: Float = 4.0

    // MARK: - Interne Datenstrukturen

    /// Abweichungsinformationen für einen einzelnen Vertex
    private struct VertexDeviation {
        let index: Int
        let deviation: Float     // Abstand von der lokalen Referenzebene (mit Vorzeichen)
        let absDeviation: Float  // Betrag der Abweichung
    }

    /// Zusammenhängende Gruppe von Anomalie-Vertices
    private struct AnomalyCluster {
        var vertexIndices: [Int]
        var deviations: [Float]
    }

    // MARK: - Öffentliche Schnittstelle

    /// Erkennt Anomalien in den Mesh-Daten.
    ///
    /// Jeder Vertex wird gegen eine lokale Referenzebene (Least-Squares-Fit der
    /// umgebenden Vertices) verglichen. Abweichungen werden durch Connected-Component-
    /// Analyse gruppiert und per PCA klassifiziert.
    ///
    /// - Parameters:
    ///   - meshData: Die zu analysierende Mesh-Geometrie.
    ///   - sensitivityFactor: Multiplikator für den Abweichungsschwellwert (Standard: 1.0).
    /// - Returns: Nach Schwere sortiertes Array erkannter Anomalien.
    func detectAnomalies(in meshData: MeshData, sensitivityFactor: Float = 1.0) async -> [SurfaceAnomaly] {
        let vertices = meshData.vertices
        let normals = meshData.normals
        guard vertices.count > minimumAnomalySize else { return [] }

        let adjustedThreshold = minimumDeviation / max(sensitivityFactor, 0.1)

        // Schritt 1: Vertex-Adjazenz aufbauen
        let adjacency = buildVertexAdjacency(meshData: meshData)

        // Schritt 2: Abweichung jedes Vertex von der lokalen Referenzebene berechnen
        let deviations = computeDeviations(vertices: vertices, normals: normals, adjacency: adjacency)

        // Schritt 3: Anomalie-Vertices filtern (über Schwellwert)
        let anomalyVertices = deviations.filter { $0.absDeviation >= adjustedThreshold }
        guard !anomalyVertices.isEmpty else { return [] }

        // Schritt 4: Connected-Component-Analyse
        let clusters = findConnectedClusters(
            anomalyVertices: anomalyVertices,
            adjacency: adjacency,
            vertexCount: vertices.count
        )

        // Schritt 5: Jeden Cluster klassifizieren
        var anomalies: [SurfaceAnomaly] = []

        for cluster in clusters {
            guard cluster.vertexIndices.count >= minimumAnomalySize else { continue }

            let anomaly = classifyCluster(
                cluster: cluster,
                vertices: vertices,
                adjacency: adjacency
            )

            if anomaly.confidence >= minimumConfidence {
                anomalies.append(anomaly)
            }
        }

        // Nach Schwere sortieren (größte Abweichung zuerst)
        return anomalies.sorted { abs($0.depth) > abs($1.depth) }
    }

    // MARK: - Vertex-Adjazenz

    /// Erstellt eine Adjazenzliste für alle Vertices basierend auf den Dreiecken
    private func buildVertexAdjacency(meshData: MeshData) -> [[Int]] {
        let vertexCount = meshData.vertices.count
        var adjacency = [[Int]](repeating: [], count: vertexCount)

        for face in meshData.faces {
            for i in 0..<face.count {
                let vi = Int(face[i])
                let vj = Int(face[(i + 1) % face.count])
                guard vi < vertexCount, vj < vertexCount else { continue }

                if !adjacency[vi].contains(vj) {
                    adjacency[vi].append(vj)
                }
                if !adjacency[vj].contains(vi) {
                    adjacency[vj].append(vi)
                }
            }
        }

        return adjacency
    }

    // MARK: - Abweichungsberechnung

    /// Berechnet die Abweichung jedes Vertex von seiner lokalen Referenzebene
    private func computeDeviations(
        vertices: [SIMD3<Float>],
        normals: [SIMD3<Float>],
        adjacency: [[Int]]
    ) -> [VertexDeviation] {
        let radiusSq = referenceRadius * referenceRadius

        return (0..<vertices.count).map { idx -> VertexDeviation in
            let vertex = vertices[idx]

            // Alle Vertices im Referenzradius sammeln (BFS mit Distanzprüfung)
            var neighborPositions: [SIMD3<Float>] = []
            var visited = Set<Int>()
            var queue: [Int] = [idx]
            visited.insert(idx)

            while !queue.isEmpty {
                let current = queue.removeFirst()
                for neighbor in adjacency[current] {
                    guard !visited.contains(neighbor) else { continue }
                    visited.insert(neighbor)

                    let diff = vertices[neighbor] - vertex
                    if simd_dot(diff, diff) <= radiusSq {
                        neighborPositions.append(vertices[neighbor])
                        queue.append(neighbor)
                    }
                }
            }

            guard neighborPositions.count >= 3 else {
                return VertexDeviation(index: idx, deviation: 0, absDeviation: 0)
            }

            // Lokale Referenzebene durch Least-Squares-Fit bestimmen
            let (planeCenter, planeNormal) = fitPlane(to: neighborPositions)

            // Abweichung: vorzeichenbehafteter Abstand zur Ebene
            let deviation = simd_dot(vertex - planeCenter, planeNormal)

            return VertexDeviation(index: idx, deviation: deviation, absDeviation: abs(deviation))
        }
    }

    /// Least-Squares-Ebenenanpassung mittels Kovarianzmatrix und kleinstem Eigenvektor
    private func fitPlane(to points: [SIMD3<Float>]) -> (center: SIMD3<Float>, normal: SIMD3<Float>) {
        let n = Float(points.count)
        let center = points.reduce(SIMD3<Float>.zero, +) / n

        // Kovarianzmatrix aufbauen
        var cxx: Float = 0, cxy: Float = 0, cxz: Float = 0
        var cyy: Float = 0, cyz: Float = 0, czz: Float = 0

        for p in points {
            let d = p - center
            cxx += d.x * d.x; cxy += d.x * d.y; cxz += d.x * d.z
            cyy += d.y * d.y; cyz += d.y * d.z; czz += d.z * d.z
        }

        // Determinante der 2x2 Minor-Matrizen
        let detX = cyy * czz - cyz * cyz
        let detY = cxx * czz - cxz * cxz
        let detZ = cxx * cyy - cxy * cxy

        // Wähle die Achse mit der größten Determinante für numerische Stabilität
        var normal: SIMD3<Float>
        let maxDet = max(detX, max(detY, detZ))

        if maxDet == detX {
            normal = SIMD3<Float>(detX, cxz * cyz - cxy * czz, cxy * cyz - cxz * cyy)
        } else if maxDet == detY {
            normal = SIMD3<Float>(cxz * cyz - cxy * czz, detY, cxy * cxz - cyz * cxx)
        } else {
            normal = SIMD3<Float>(cxy * cyz - cxz * cyy, cxy * cxz - cyz * cxx, detZ)
        }

        let len = simd_length(normal)
        if len > 1e-8 {
            normal = normal / len
        } else {
            normal = SIMD3<Float>(0, 1, 0)
        }

        return (center, normal)
    }

    // MARK: - Connected-Component-Analyse

    /// Gruppiert Anomalie-Vertices zu zusammenhängenden Clustern
    private func findConnectedClusters(
        anomalyVertices: [VertexDeviation],
        adjacency: [[Int]],
        vertexCount: Int
    ) -> [AnomalyCluster] {
        // Set der Anomalie-Vertex-Indizes für schnellen Lookup
        var isAnomaly = [Bool](repeating: false, count: vertexCount)
        var deviationMap = [Int: Float]()

        for dv in anomalyVertices {
            isAnomaly[dv.index] = true
            deviationMap[dv.index] = dv.deviation
        }

        var visited = [Bool](repeating: false, count: vertexCount)
        var clusters: [AnomalyCluster] = []

        for dv in anomalyVertices {
            guard !visited[dv.index] else { continue }

            var cluster = AnomalyCluster(vertexIndices: [], deviations: [])
            var queue: [Int] = [dv.index]
            visited[dv.index] = true

            while !queue.isEmpty {
                let current = queue.removeFirst()
                cluster.vertexIndices.append(current)
                cluster.deviations.append(deviationMap[current] ?? 0)

                for neighbor in adjacency[current] {
                    guard !visited[neighbor], isAnomaly[neighbor] else { continue }
                    visited[neighbor] = true
                    queue.append(neighbor)
                }
            }

            clusters.append(cluster)
        }

        return clusters
    }

    // MARK: - Anomalie-Klassifikation

    /// Klassifiziert einen Anomalie-Cluster nach Typ basierend auf Form und Abweichung
    private func classifyCluster(
        cluster: AnomalyCluster,
        vertices: [SIMD3<Float>],
        adjacency: [[Int]]
    ) -> SurfaceAnomaly {
        let positions = cluster.vertexIndices.compactMap { idx -> SIMD3<Float>? in
            idx < vertices.count ? vertices[idx] : nil
        }

        // Zentrum berechnen
        let center = positions.reduce(SIMD3<Float>.zero, +) / Float(max(positions.count, 1))

        // Mittlere und maximale Abweichung
        let meanDeviation = cluster.deviations.reduce(0, +) / Float(max(cluster.deviations.count, 1))
        let maxDeviation = cluster.deviations.max(by: { abs($0) < abs($1) }) ?? 0

        // PCA für Formanalyse (Elongation bestimmen)
        let (eigenvalues, eigenvectors) = performPCA(on: positions)

        // Ausdehnung entlang der Hauptachsen
        let extent = computeExtent(positions: positions, center: center, eigenvectors: eigenvectors)

        // Elongation: Verhältnis der größten zur zweitgrößten Ausdehnung
        let sortedEigen = eigenvalues.sorted(by: >)
        let elongation: Float
        if sortedEigen.count >= 2 && sortedEigen[1] > 1e-8 {
            elongation = sortedEigen[0] / sortedEigen[1]
        } else {
            elongation = 1.0
        }

        // Anomalie-Typ bestimmen
        let anomalyType = determineAnomalyType(
            meanDeviation: meanDeviation,
            maxDeviation: maxDeviation,
            elongation: elongation,
            size: Float(cluster.vertexIndices.count),
            extent: extent
        )

        // Konfidenz berechnen
        let confidence = computeConfidence(
            clusterSize: cluster.vertexIndices.count,
            maxDeviation: abs(maxDeviation),
            elongation: elongation,
            type: anomalyType
        )

        return SurfaceAnomaly(
            id: UUID(),
            type: anomalyType,
            position: center,
            extent: extent,
            depth: maxDeviation,
            confidence: confidence,
            affectedVertices: cluster.vertexIndices
        )
    }

    /// Bestimmt den Anomalietyp anhand der Formeigenschaften
    private func determineAnomalyType(
        meanDeviation: Float,
        maxDeviation: Float,
        elongation: Float,
        size: Float,
        extent: SIMD3<Float>
    ) -> AnomalyType {
        // Elongierte Anomalien
        if elongation > scratchElongationThreshold {
            if abs(maxDeviation) < 0.005 {
                return .scratch   // Flach und lang = Kratzer
            } else {
                return .crack     // Tief und lang = Riss
            }
        }

        // Große, flache Anomalien
        let maxExtent = max(extent.x, max(extent.y, extent.z))
        if maxExtent > 0.1 && abs(maxDeviation) < 0.01 {
            return .warp   // Große, sanfte Verformung = Verzug
        }

        // Größere nicht-elongierte Anomalien
        if size > 50 {
            return .deformation
        }

        // Vorzeichen der Abweichung
        if meanDeviation < 0 {
            return .dent   // Vertiefung = Delle
        } else {
            return .bump   // Erhöhung = Beule
        }
    }

    /// Berechnet einen Konfidenzwert basierend auf Cluster-Eigenschaften
    private func computeConfidence(
        clusterSize: Int,
        maxDeviation: Float,
        elongation: Float,
        type: AnomalyType
    ) -> Float {
        // Größen-Konfidenz: Mehr Vertices = mehr Sicherheit
        let sizeConfidence = min(1.0, Float(clusterSize) / 30.0)

        // Abweichungs-Konfidenz: Stärkere Abweichung = deutlicheres Signal
        let deviationConfidence = min(1.0, maxDeviation / 0.01)

        // Form-Konfidenz: Wie eindeutig ist die Formklassifikation?
        let formConfidence: Float
        switch type {
        case .scratch, .crack:
            formConfidence = min(1.0, elongation / (scratchElongationThreshold * 2))
        case .dent, .bump:
            formConfidence = elongation < 2.0 ? 0.8 : 0.5
        case .warp, .deformation:
            formConfidence = sizeConfidence > 0.5 ? 0.7 : 0.4
        }

        return (sizeConfidence * 0.3 + deviationConfidence * 0.4 + formConfidence * 0.3)
    }

    // MARK: - PCA (Hauptkomponentenanalyse)

    /// Führt PCA auf einem Satz von 3D-Punkten durch.
    /// Gibt Eigenwerte und Eigenvektoren zurück (nach Größe sortiert).
    private func performPCA(on points: [SIMD3<Float>]) -> (eigenvalues: [Float], eigenvectors: [SIMD3<Float>]) {
        guard points.count >= 2 else {
            return ([1, 1, 1], [SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0), SIMD3<Float>(0, 0, 1)])
        }

        let n = Float(points.count)
        let center = points.reduce(SIMD3<Float>.zero, +) / n

        // 3x3 Kovarianzmatrix
        var c = [[Float]](repeating: [Float](repeating: 0, count: 3), count: 3)
        for p in points {
            let d = p - center
            let dArray = [d.x, d.y, d.z]
            for i in 0..<3 {
                for j in i..<3 {
                    c[i][j] += dArray[i] * dArray[j]
                }
            }
        }
        // Symmetrische Einträge
        c[1][0] = c[0][1]; c[2][0] = c[0][2]; c[2][1] = c[1][2]

        // Eigenwerte/Eigenvektoren durch Jacobi-Iteration (3x3)
        return jacobiEigen3x3(c)
    }

    /// Jacobi-Eigendekomposition für symmetrische 3x3-Matrix
    private func jacobiEigen3x3(_ matrix: [[Float]]) -> (eigenvalues: [Float], eigenvectors: [SIMD3<Float>]) {
        var a = matrix
        // Eigenvektoren als Einheitsmatrix initialisieren
        var v: [[Float]] = [[1,0,0],[0,1,0],[0,0,1]]

        let maxIterations = 50

        for _ in 0..<maxIterations {
            // Größtes Off-Diagonal-Element finden
            var maxVal: Float = 0
            var p = 0, q = 1

            for i in 0..<3 {
                for j in (i+1)..<3 {
                    if abs(a[i][j]) > maxVal {
                        maxVal = abs(a[i][j])
                        p = i; q = j
                    }
                }
            }

            if maxVal < 1e-10 { break }

            // Rotationswinkel berechnen
            let theta: Float
            if abs(a[p][p] - a[q][q]) < 1e-10 {
                theta = .pi / 4
            } else {
                theta = 0.5 * atan2(2 * a[p][q], a[p][p] - a[q][q])
            }

            let cosT = cos(theta)
            let sinT = sin(theta)

            // Givens-Rotation anwenden
            var newA = a
            newA[p][p] = cosT * cosT * a[p][p] + 2 * sinT * cosT * a[p][q] + sinT * sinT * a[q][q]
            newA[q][q] = sinT * sinT * a[p][p] - 2 * sinT * cosT * a[p][q] + cosT * cosT * a[q][q]
            newA[p][q] = 0
            newA[q][p] = 0

            for r in 0..<3 {
                if r != p && r != q {
                    newA[p][r] = cosT * a[p][r] + sinT * a[q][r]
                    newA[r][p] = newA[p][r]
                    newA[q][r] = -sinT * a[p][r] + cosT * a[q][r]
                    newA[r][q] = newA[q][r]
                }
            }

            a = newA

            // Eigenvektoren aktualisieren
            var newV = v
            for r in 0..<3 {
                newV[r][p] = cosT * v[r][p] + sinT * v[r][q]
                newV[r][q] = -sinT * v[r][p] + cosT * v[r][q]
            }
            v = newV
        }

        let eigenvalues = [a[0][0], a[1][1], a[2][2]]
        let eigenvectors = [
            SIMD3<Float>(v[0][0], v[1][0], v[2][0]),
            SIMD3<Float>(v[0][1], v[1][1], v[2][1]),
            SIMD3<Float>(v[0][2], v[1][2], v[2][2])
        ]

        return (eigenvalues, eigenvectors)
    }

    // MARK: - Ausdehnung

    /// Berechnet die Ausdehnung eines Clusters entlang der PCA-Hauptachsen
    private func computeExtent(
        positions: [SIMD3<Float>],
        center: SIMD3<Float>,
        eigenvectors: [SIMD3<Float>]
    ) -> SIMD3<Float> {
        guard !positions.isEmpty, eigenvectors.count >= 3 else {
            return SIMD3<Float>.zero
        }

        var maxProjections = SIMD3<Float>.zero

        for p in positions {
            let d = p - center
            let proj0 = abs(simd_dot(d, eigenvectors[0]))
            let proj1 = abs(simd_dot(d, eigenvectors[1]))
            let proj2 = abs(simd_dot(d, eigenvectors[2]))

            maxProjections.x = max(maxProjections.x, proj0)
            maxProjections.y = max(maxProjections.y, proj1)
            maxProjections.z = max(maxProjections.z, proj2)
        }

        // Ausdehnung = doppelte maximale Projektion (von Mitte zum Rand)
        return maxProjections * 2
    }
}
