import Foundation
import simd
import ARKit

// MARK: - Kantentypen

/// Typen von Kanten die im Mesh erkannt werden können
enum EdgeType: String, CaseIterable {
    case wallEdge = "Wandkante"
    case cornerEdge = "Eckkante"
    case furnitureEdge = "Möbelkante"
    case doorFrame = "Türrahmen"
    case windowFrame = "Fensterrahmen"
}

// MARK: - Erkannte Kante

/// Beschreibt eine erkannte scharfe Kante im Mesh mit Anfangs-/Endpunkt
struct DetectedEdge: Identifiable {
    let id: UUID
    let startPoint: SIMD3<Float>
    let endPoint: SIMD3<Float>
    let direction: SIMD3<Float>
    let length: Float
    let sharpness: Float               // Dihedralwinkel-Abweichung von 180° (in Grad)
    let edgeType: EdgeType
}

// MARK: - Rahmenführung

/// Zusammenfassung aller erkannten Kanten und Ecken für die Rahmenplanung
struct FramingGuide {
    let edges: [DetectedEdge]
    let corners: [SIMD3<Float>]
    let boundingFrame: BoundingBox
    let perimeterLength: Float
    let surfaceArea: Float
}

// MARK: - KI-Kantenverfeinerungsservice

/// Erkennt und verfeinert scharfe Kanten im Mesh für die Rahmenplanung.
/// Verwendet Dihedralwinkel-Analyse, RANSAC-Linienfitting und
/// Ramer-Douglas-Peucker-Vereinfachung.
class EdgeRefinementService {

    // MARK: - Konfiguration

    /// Minimaler Dihedralwinkel (Abweichung von 180°) in Grad für eine "scharfe" Kante
    private let sharpnessThreshold: Float = 20.0

    /// Maximaler Abstand (in Metern) für RANSAC-Inlier
    private let ransacDistanceThreshold: Float = 0.005

    /// Anzahl RANSAC-Iterationen
    private let ransacIterations = 100

    /// Maximaler Winkelunterschied (in Rad) für kollineare Kanten
    private let collinearAngleThreshold: Float = 0.15

    /// Maximaler Abstand (in Metern) für das Zusammenführen kollinearer Kanten
    private let collinearGapThreshold: Float = 0.03

    /// Epsilon für Ramer-Douglas-Peucker-Vereinfachung (in Metern)
    private let rdpEpsilon: Float = 0.003

    /// Typische Möbelhöhe (in Metern) für Kantenklassifikation
    private let typicalFurnitureHeight: Float = 0.80

    /// Typische Türhöhe (in Metern) für Kantenklassifikation
    private let typicalDoorHeight: Float = 2.0

    /// Typische Fensterhöhe-Untergrenze (in Metern)
    private let typicalWindowMinHeight: Float = 0.70

    /// Typische Fensterhöhe-Obergrenze (in Metern)
    private let typicalWindowMaxHeight: Float = 1.80

    // MARK: - Interne Datenstrukturen

    /// Mesh-Kante mit Dihedralwinkel-Information
    private struct MeshEdge: Hashable {
        let v0: UInt32
        let v1: UInt32

        init(_ a: UInt32, _ b: UInt32) {
            self.v0 = min(a, b)
            self.v1 = max(a, b)
        }
    }

    /// Rohe scharfe Kante vor Gruppierung
    private struct RawSharpEdge {
        let v0: Int
        let v1: Int
        let sharpness: Float     // Winkelabweichung in Grad
        let midpoint: SIMD3<Float>
        let direction: SIMD3<Float>
    }

    // MARK: - Öffentliche Schnittstelle

    /// Erkennt scharfe Kanten im Mesh und klassifiziert sie nach Typ.
    ///
    /// Ablauf:
    /// 1. Dihedralwinkel aller Mesh-Kanten berechnen
    /// 2. Scharfe Kanten filtern
    /// 3. Kollineare Kanten per RANSAC gruppieren
    /// 4. Kantenpfade mit Ramer-Douglas-Peucker vereinfachen
    /// 5. Kantentypen klassifizieren
    ///
    /// - Parameter meshData: Die zu analysierende Mesh-Geometrie.
    /// - Returns: Array erkannter und klassifizierter Kanten.
    func detectEdges(in meshData: MeshData) async -> [DetectedEdge] {
        guard !meshData.isEmpty, meshData.faces.count >= 2 else { return [] }

        // Schritt 1: Alle scharfen Kanten finden
        let rawEdges = findSharpEdges(meshData: meshData)
        guard !rawEdges.isEmpty else { return [] }

        // Schritt 2: Kollineare Segmente per RANSAC zu Linien gruppieren
        let groupedEdges = groupCollinearEdges(rawEdges)

        // Schritt 3: Kantenpfade vereinfachen
        let simplifiedEdges = groupedEdges.map { group -> (points: [SIMD3<Float>], sharpness: Float) in
            let points = group.map { $0.midpoint }
            let avgSharpness = group.reduce(Float(0)) { $0 + $1.sharpness } / Float(group.count)
            let simplified = simplifyPath(points: points, epsilon: rdpEpsilon)
            return (simplified, avgSharpness)
        }

        // Schritt 4: DetectedEdge-Objekte erzeugen und klassifizieren
        var detectedEdges: [DetectedEdge] = []

        for (points, sharpness) in simplifiedEdges {
            guard points.count >= 2 else { continue }

            let startPoint = points.first!
            let endPoint = points.last!
            let direction = simd_normalize(endPoint - startPoint)
            let length = simd_length(endPoint - startPoint)

            guard length > 0.01 else { continue } // Kanten kürzer als 1 cm ignorieren

            let edgeType = classifyEdge(
                startPoint: startPoint,
                endPoint: endPoint,
                direction: direction,
                length: length,
                sharpness: sharpness
            )

            detectedEdges.append(DetectedEdge(
                id: UUID(),
                startPoint: startPoint,
                endPoint: endPoint,
                direction: direction,
                length: length,
                sharpness: sharpness,
                edgeType: edgeType
            ))
        }

        return detectedEdges.sorted { $0.length > $1.length }
    }

    /// Erzeugt eine Rahmenführung aus den erkannten Kanten.
    ///
    /// Findet Außenkanten, berechnet Ecken an Schnittpunkten und ermittelt
    /// Rahmenmaße für die Fertigung.
    ///
    /// - Parameter meshData: Die zu analysierende Mesh-Geometrie.
    /// - Returns: `FramingGuide` mit Kanten, Ecken und Maßen.
    func generateFramingGuide(from meshData: MeshData) async -> FramingGuide? {
        let edges = await detectEdges(in: meshData)
        guard !edges.isEmpty else { return nil }

        // Ecken finden: Schnittpunkte benachbarter Kanten
        let corners = findCorners(edges: edges)

        // Bounding Frame berechnen
        var allPoints: [SIMD3<Float>] = []
        for edge in edges {
            allPoints.append(edge.startPoint)
            allPoints.append(edge.endPoint)
        }
        allPoints.append(contentsOf: corners)

        guard !allPoints.isEmpty else { return nil }

        var minP = allPoints[0]
        var maxP = allPoints[0]
        for p in allPoints {
            minP = min(minP, p)
            maxP = max(maxP, p)
        }
        let boundingFrame = BoundingBox(min: minP, max: maxP)

        // Umfang berechnen
        let perimeterLength = edges.reduce(Float(0)) { $0 + $1.length }

        // Oberfläche schätzen (aus Bounding Box)
        let size = boundingFrame.size
        let surfaceArea = size.x * size.y * 2 + size.x * size.z * 2 + size.y * size.z * 2

        return FramingGuide(
            edges: edges,
            corners: corners,
            boundingFrame: boundingFrame,
            perimeterLength: perimeterLength,
            surfaceArea: surfaceArea
        )
    }

    // MARK: - Scharfe Kanten finden

    /// Berechnet Dihedralwinkel aller Mesh-Kanten und filtert scharfe
    private func findSharpEdges(meshData: MeshData) -> [RawSharpEdge] {
        let vertices = meshData.vertices
        let faces = meshData.faces

        // Kante -> benachbarte Face-Indizes zuordnen
        var edgeToFaces: [MeshEdge: [Int]] = [:]
        for (fi, face) in faces.enumerated() {
            guard face.count >= 3 else { continue }
            for i in 0..<face.count {
                let edge = MeshEdge(face[i], face[(i + 1) % face.count])
                edgeToFaces[edge, default: []].append(fi)
            }
        }

        // Face-Normalen vorberechnen
        let faceNormals: [SIMD3<Float>] = faces.map { face in
            guard face.count >= 3 else { return SIMD3<Float>(0, 1, 0) }
            let i0 = Int(face[0]), i1 = Int(face[1]), i2 = Int(face[2])
            guard i0 < vertices.count, i1 < vertices.count, i2 < vertices.count else {
                return SIMD3<Float>(0, 1, 0)
            }
            let cross = simd_cross(vertices[i1] - vertices[i0], vertices[i2] - vertices[i0])
            let len = simd_length(cross)
            return len > 1e-10 ? cross / len : SIMD3<Float>(0, 1, 0)
        }

        var sharpEdges: [RawSharpEdge] = []

        for (meshEdge, faceIndices) in edgeToFaces {
            guard faceIndices.count == 2 else { continue }

            let n0 = faceNormals[faceIndices[0]]
            let n1 = faceNormals[faceIndices[1]]

            // Dihedralwinkel: Winkel zwischen den Normalen
            let dotProduct = simd_clamp(simd_dot(n0, n1), -1.0, 1.0)
            let dihedralAngle = acos(dotProduct) * 180.0 / .pi  // In Grad

            // Schärfe = Abweichung von 180° (flache Oberfläche)
            let sharpness = dihedralAngle
            guard sharpness >= sharpnessThreshold else { continue }

            let vi0 = Int(meshEdge.v0)
            let vi1 = Int(meshEdge.v1)
            guard vi0 < vertices.count, vi1 < vertices.count else { continue }

            let midpoint = (vertices[vi0] + vertices[vi1]) / 2
            let dir = simd_normalize(vertices[vi1] - vertices[vi0])

            sharpEdges.append(RawSharpEdge(
                v0: vi0,
                v1: vi1,
                sharpness: sharpness,
                midpoint: midpoint,
                direction: dir
            ))
        }

        return sharpEdges
    }

    // MARK: - Kollineare Kanten gruppieren (RANSAC)

    /// Gruppiert kollineare Kantensegmente zu durchgehenden Linien
    private func groupCollinearEdges(_ edges: [RawSharpEdge]) -> [[RawSharpEdge]] {
        var ungrouped = Set(0..<edges.count)
        var groups: [[RawSharpEdge]] = []

        while ungrouped.count >= 2 {
            // RANSAC: Beste Linie finden
            var bestInliers: [Int] = []

            let iterations = min(ransacIterations, ungrouped.count * (ungrouped.count - 1) / 2)
            let ungroupedArray = Array(ungrouped)

            for _ in 0..<iterations {
                guard ungroupedArray.count >= 2 else { break }

                // Zufällige Kante als Modell wählen
                let sampleIdx = ungroupedArray.randomElement()!
                let sampleEdge = edges[sampleIdx]

                // Inlier finden: Kanten die kollinear zur Modellkante liegen
                var inliers: [Int] = []

                for idx in ungroupedArray {
                    let candidate = edges[idx]

                    // Richtungsvergleich
                    let angleDot = abs(simd_dot(sampleEdge.direction, candidate.direction))
                    guard angleDot > cos(collinearAngleThreshold) else { continue }

                    // Abstandsprüfung: Punkt-Gerade-Abstand
                    let toCandidate = candidate.midpoint - sampleEdge.midpoint
                    let projection = simd_dot(toCandidate, sampleEdge.direction) * sampleEdge.direction
                    let perpendicular = toCandidate - projection
                    let distance = simd_length(perpendicular)

                    guard distance < ransacDistanceThreshold else { continue }

                    inliers.append(idx)
                }

                if inliers.count > bestInliers.count {
                    bestInliers = inliers
                }
            }

            if bestInliers.count >= 2 {
                let group = bestInliers.map { edges[$0] }

                // Kanten entlang der Hauptrichtung sortieren
                let mainDir = group.first!.direction
                let sortedGroup = group.sorted { a, b in
                    simd_dot(a.midpoint, mainDir) < simd_dot(b.midpoint, mainDir)
                }

                // Prüfen ob die Kanten zusammenhängend sind (keine zu großen Lücken)
                var connectedGroup: [RawSharpEdge] = [sortedGroup[0]]
                for i in 1..<sortedGroup.count {
                    let gap = simd_length(sortedGroup[i].midpoint - sortedGroup[i - 1].midpoint)
                    if gap <= collinearGapThreshold {
                        connectedGroup.append(sortedGroup[i])
                    }
                }

                if connectedGroup.count >= 2 {
                    groups.append(connectedGroup)
                }

                for idx in bestInliers {
                    ungrouped.remove(idx)
                }
            } else {
                // Keine Gruppe mehr findbar - einzelne Kanten ausgeben
                break
            }
        }

        // Einzelne übriggebliebene Kanten als eigene Gruppen
        for idx in ungrouped {
            groups.append([edges[idx]])
        }

        return groups
    }

    // MARK: - Ramer-Douglas-Peucker-Vereinfachung

    /// Vereinfacht einen Kantenpfad mit dem Ramer-Douglas-Peucker-Algorithmus
    private func simplifyPath(points: [SIMD3<Float>], epsilon: Float) -> [SIMD3<Float>] {
        guard points.count > 2 else { return points }

        // Punkt mit dem größten Abstand von der Verbindungslinie finden
        let first = points.first!
        let last = points.last!
        let lineDir = last - first
        let lineLength = simd_length(lineDir)

        guard lineLength > 1e-8 else {
            return [first, last]
        }

        let lineDirNorm = lineDir / lineLength

        var maxDistance: Float = 0
        var maxIndex = 0

        for i in 1..<(points.count - 1) {
            let toPoint = points[i] - first
            let projection = simd_dot(toPoint, lineDirNorm) * lineDirNorm
            let perpendicular = toPoint - projection
            let distance = simd_length(perpendicular)

            if distance > maxDistance {
                maxDistance = distance
                maxIndex = i
            }
        }

        // Wenn die maximale Abweichung den Schwellwert überschreitet, rekursiv teilen
        if maxDistance > epsilon {
            let left = simplifyPath(points: Array(points[0...maxIndex]), epsilon: epsilon)
            let right = simplifyPath(points: Array(points[maxIndex...]), epsilon: epsilon)

            // Links ohne letzten Punkt + rechts (Überlappung vermeiden)
            return Array(left.dropLast()) + right
        } else {
            return [first, last]
        }
    }

    // MARK: - Kantenklassifikation

    /// Klassifiziert eine Kante nach ihrem Typ basierend auf Orientierung und Position
    private func classifyEdge(
        startPoint: SIMD3<Float>,
        endPoint: SIMD3<Float>,
        direction: SIMD3<Float>,
        length: Float,
        sharpness: Float
    ) -> EdgeType {
        let absDirection = SIMD3<Float>(abs(direction.x), abs(direction.y), abs(direction.z))

        // Vertikalität: Wie stark zeigt die Kante nach oben/unten?
        let verticalComponent = absDirection.y

        // Horizontalität: Wie stark liegt die Kante in der XZ-Ebene?
        let horizontalComponent = sqrt(absDirection.x * absDirection.x + absDirection.z * absDirection.z)

        let midHeight = (startPoint.y + endPoint.y) / 2

        // Eckkante: Stark vertikal, hohe Schärfe (~90°)
        if verticalComponent > 0.85 && sharpness > 70 {
            return .cornerEdge
        }

        // Türrahmen: Vertikale Kante mit Länge nahe Türhöhe
        if verticalComponent > 0.8 && abs(length - typicalDoorHeight) < 0.3 {
            return .doorFrame
        }

        // Fensterrahmen: Kante auf typischer Fensterhöhe
        if horizontalComponent > 0.8 && midHeight > typicalWindowMinHeight && midHeight < typicalWindowMaxHeight {
            return .windowFrame
        }

        // Möbelkante: Horizontale Kante auf typischer Möbelhöhe
        if horizontalComponent > 0.7 && abs(midHeight - typicalFurnitureHeight) < 0.25 {
            return .furnitureEdge
        }

        // Wandkante: Horizontale Kante am Boden oder an der Decke
        if horizontalComponent > 0.8 && (midHeight < 0.1 || midHeight > 2.2) {
            return .wallEdge
        }

        // Standard: Wandkante für alle anderen langen, scharfen Kanten
        if length > 0.5 {
            return .wallEdge
        }

        return .furnitureEdge
    }

    // MARK: - Ecken finden

    /// Findet Eckpunkte als Schnittpunkte benachbarter Kanten
    private func findCorners(edges: [DetectedEdge]) -> [SIMD3<Float>] {
        var corners: [SIMD3<Float>] = []
        let maxIntersectionDistance: Float = 0.05

        for i in 0..<edges.count {
            for j in (i + 1)..<edges.count {
                let edgeA = edges[i]
                let edgeB = edges[j]

                // Schnittpunkt nur suchen wenn die Kanten sich nahe kommen
                let endpointDistances = [
                    simd_length(edgeA.startPoint - edgeB.startPoint),
                    simd_length(edgeA.startPoint - edgeB.endPoint),
                    simd_length(edgeA.endPoint - edgeB.startPoint),
                    simd_length(edgeA.endPoint - edgeB.endPoint)
                ]

                let minEndpointDist = endpointDistances.min()!
                guard minEndpointDist < maxIntersectionDistance else { continue }

                // Prüfe ob die Kanten nicht parallel sind
                let dotDirs = abs(simd_dot(edgeA.direction, edgeB.direction))
                guard dotDirs < 0.95 else { continue }

                // Nächsten Punkt zwischen den beiden Geraden berechnen
                if let intersection = closestPointBetweenLines(
                    p0: edgeA.startPoint, d0: edgeA.direction,
                    p1: edgeB.startPoint, d1: edgeB.direction
                ) {
                    // Prüfe ob der Schnittpunkt nahe an beiden Kanten liegt
                    let distToA = pointToSegmentDistance(
                        point: intersection,
                        segStart: edgeA.startPoint,
                        segEnd: edgeA.endPoint
                    )
                    let distToB = pointToSegmentDistance(
                        point: intersection,
                        segStart: edgeB.startPoint,
                        segEnd: edgeB.endPoint
                    )

                    if distToA < maxIntersectionDistance && distToB < maxIntersectionDistance {
                        // Prüfe ob bereits eine nahe Ecke existiert
                        let isDuplicate = corners.contains { existing in
                            simd_length(existing - intersection) < maxIntersectionDistance
                        }

                        if !isDuplicate {
                            corners.append(intersection)
                        }
                    }
                }
            }
        }

        return corners
    }

    /// Berechnet den nächstliegenden Punkt zwischen zwei Geraden im 3D-Raum
    private func closestPointBetweenLines(
        p0: SIMD3<Float>, d0: SIMD3<Float>,
        p1: SIMD3<Float>, d1: SIMD3<Float>
    ) -> SIMD3<Float>? {
        let w0 = p0 - p1

        let a = simd_dot(d0, d0)
        let b = simd_dot(d0, d1)
        let c = simd_dot(d1, d1)
        let d = simd_dot(d0, w0)
        let e = simd_dot(d1, w0)

        let denom = a * c - b * b
        guard abs(denom) > 1e-8 else { return nil }

        let s = (b * e - c * d) / denom
        let t = (a * e - b * d) / denom

        let closest0 = p0 + s * d0
        let closest1 = p1 + t * d1

        return (closest0 + closest1) / 2
    }

    /// Berechnet den kürzesten Abstand eines Punktes zu einem Liniensegment
    private func pointToSegmentDistance(point: SIMD3<Float>, segStart: SIMD3<Float>, segEnd: SIMD3<Float>) -> Float {
        let segDir = segEnd - segStart
        let segLengthSq = simd_dot(segDir, segDir)

        guard segLengthSq > 1e-10 else {
            return simd_length(point - segStart)
        }

        let t = simd_clamp(simd_dot(point - segStart, segDir) / segLengthSq, 0, 1)
        let projection = segStart + t * segDir

        return simd_length(point - projection)
    }
}
