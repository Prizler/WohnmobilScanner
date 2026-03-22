import Foundation
import simd
import ARKit

// MARK: - Ergebnis der Mesh-Reparatur

/// Enthält das reparierte Mesh und Statistiken über durchgeführte Korrekturen
struct MeshHealResult {
    let healedMesh: MeshData
    let filledHoleCount: Int
    let removedArtifactCount: Int
    let smoothedRegionCount: Int
}

// MARK: - KI-Mesh-Reparatur-Service

/// Repariert und verbessert Mesh-Daten durch Löcherfüllung,
/// Artefaktentfernung und gezielte Glättung beschädigter Bereiche.
class MeshHealingService {

    // MARK: - Konfiguration

    /// Maximale Lochgröße (Anzahl Randkanten) die gefüllt wird
    private let maxHoleSizeForFill = 50

    /// Minimale Cluster-Größe in Vertices; kleinere werden als Artefakte entfernt
    private let minClusterSize = 8

    /// Maximaler Abstand zwischen Randvertices für Mikrolücken-Verschmelzung (in Metern)
    private let microGapThreshold: Float = 0.002

    /// Anzahl der Laplace-Glättungsiterationen auf reparierten Bereichen
    private let smoothingIterations = 3

    /// Laplace-Glättungsfaktor (0-1)
    private let smoothingLambda: Float = 0.5

    // MARK: - Interne Datenstrukturen

    /// Kante definiert durch zwei Vertex-Indizes (sortiert)
    private struct Edge: Hashable {
        let v0: UInt32
        let v1: UInt32

        init(_ a: UInt32, _ b: UInt32) {
            self.v0 = min(a, b)
            self.v1 = max(a, b)
        }
    }

    /// Randschleife (geschlossener Kantenzug am Lochrand)
    private struct BoundaryLoop {
        let vertices: [UInt32]   // Geordnete Vertex-Indizes entlang des Randes
        let edges: [Edge]
    }

    // MARK: - Öffentliche Schnittstelle

    /// Repariert das Mesh: füllt Löcher, entfernt Artefakte, glättet reparierte Bereiche.
    ///
    /// - Parameter meshData: Die zu reparierende Mesh-Geometrie.
    /// - Returns: `MeshHealResult` mit dem reparierten Mesh und Statistiken.
    func healMesh(_ meshData: MeshData) async -> MeshHealResult {
        guard !meshData.isEmpty else {
            return MeshHealResult(healedMesh: meshData, filledHoleCount: 0, removedArtifactCount: 0, smoothedRegionCount: 0)
        }

        var vertices = meshData.vertices
        var normals = meshData.normals
        var faces = meshData.faces

        // Schritt 1: Mikrolücken schließen (nahe Randvertices verschmelzen)
        let mergeCount = mergeBoundaryVertices(&vertices, &normals, &faces)

        // Schritt 2: Selbstüberschneidende Dreiecke entfernen
        let intersectionCount = removeSelfIntersections(&vertices, &faces)

        // Schritt 3: Isolierte Cluster (Artefakte/Rauschen) entfernen
        let artifactCount = removeIsolatedClusters(&vertices, &normals, &faces)

        // Schritt 4: Löcher finden und füllen
        let boundaryLoops = findBoundaryLoops(faces: faces, vertexCount: vertices.count)
        var filledHoles = 0
        var healedVertexIndices = Set<UInt32>()

        for loop in boundaryLoops {
            guard loop.vertices.count >= 3 else { continue }
            guard loop.vertices.count <= maxHoleSizeForFill else { continue }

            let newFaces: [[UInt32]]
            if loop.vertices.count <= 6 {
                // Kleine Löcher: Advancing-Front-Methode
                newFaces = fillHoleAdvancingFront(loop: loop, vertices: vertices)
            } else {
                // Größere Löcher: Ebenen-Projektion + Ear-Clipping
                newFaces = fillHoleEarClipping(loop: loop, vertices: vertices)
            }

            if !newFaces.isEmpty {
                faces.append(contentsOf: newFaces)
                for vIdx in loop.vertices {
                    healedVertexIndices.insert(vIdx)
                }
                filledHoles += 1
            }
        }

        // Schritt 5: Normalen für neue/reparierte Faces berechnen
        recalculateNormals(&normals, vertices: vertices, faces: faces)

        // Schritt 6: Laplace-Glättung auf reparierten Bereichen
        var smoothedRegions = 0
        if !healedVertexIndices.isEmpty {
            smoothedRegions = applySmoothingToHealedRegions(
                &vertices, &normals,
                faces: faces,
                healedIndices: healedVertexIndices
            )
        }

        let healedMesh = MeshData(
            vertices: vertices,
            normals: normals,
            faces: faces,
            classifications: meshData.classifications,
            textureCoordinates: meshData.textureCoordinates
        )

        return MeshHealResult(
            healedMesh: healedMesh,
            filledHoleCount: filledHoles,
            removedArtifactCount: artifactCount + intersectionCount + mergeCount,
            smoothedRegionCount: smoothedRegions
        )
    }

    // MARK: - Randkanten und Lochfindung

    /// Findet alle Randschleifen (Löcher) im Mesh.
    /// Randkanten sind Kanten die nur einem einzigen Dreieck angehören.
    private func findBoundaryLoops(faces: [[UInt32]], vertexCount: Int) -> [BoundaryLoop] {
        // Kanten zählen: Randkanten gehören nur einem Dreieck an
        var edgeCount: [Edge: Int] = [:]
        for face in faces {
            guard face.count >= 3 else { continue }
            for i in 0..<face.count {
                let edge = Edge(face[i], face[(i + 1) % face.count])
                edgeCount[edge, default: 0] += 1
            }
        }

        // Randkanten extrahieren
        let boundaryEdges = Set(edgeCount.filter { $0.value == 1 }.keys)
        guard !boundaryEdges.isEmpty else { return [] }

        // Adjazenzliste für Randvertices aufbauen
        var adjacency: [UInt32: [UInt32]] = [:]
        for edge in boundaryEdges {
            adjacency[edge.v0, default: []].append(edge.v1)
            adjacency[edge.v1, default: []].append(edge.v0)
        }

        // Geschlossene Schleifen verfolgen
        var visited = Set<UInt32>()
        var loops: [BoundaryLoop] = []

        for startVertex in adjacency.keys {
            guard !visited.contains(startVertex) else { continue }

            var loopVertices: [UInt32] = []
            var loopEdges: [Edge] = []
            var current = startVertex
            var previous: UInt32? = nil

            var loopComplete = false
            var stepCount = 0
            let maxSteps = vertexCount + 1

            while stepCount < maxSteps {
                stepCount += 1
                visited.insert(current)
                loopVertices.append(current)

                guard let neighbors = adjacency[current] else { break }

                // Nächsten unbesuchten Nachbarn wählen (oder zurück zum Start)
                var next: UInt32? = nil
                for n in neighbors {
                    if n == startVertex && loopVertices.count >= 3 {
                        // Schleife geschlossen
                        loopEdges.append(Edge(current, n))
                        loopComplete = true
                        break
                    }
                    if n != previous && !visited.contains(n) {
                        next = n
                    }
                }

                if loopComplete { break }

                guard let nextVertex = next else { break }
                loopEdges.append(Edge(current, nextVertex))
                previous = current
                current = nextVertex
            }

            if loopComplete && loopVertices.count >= 3 {
                loops.append(BoundaryLoop(vertices: loopVertices, edges: loopEdges))
            }
        }

        return loops
    }

    // MARK: - Lochfüllung: Advancing Front

    /// Füllt kleine Löcher mit der Advancing-Front-Methode.
    /// Erzeugt iterativ Dreiecke von den kürzesten Randkanten aus.
    private func fillHoleAdvancingFront(loop: BoundaryLoop, vertices: [SIMD3<Float>]) -> [[UInt32]] {
        var boundary = loop.vertices
        var newFaces: [[UInt32]] = []

        while boundary.count >= 3 {
            if boundary.count == 3 {
                // Letztes Dreieck
                newFaces.append([boundary[0], boundary[1], boundary[2]])
                break
            }

            // Kürzeste Kante finden
            var minLength: Float = .greatestFiniteMagnitude
            var minIndex = 0

            for i in 0..<boundary.count {
                let next = (i + 1) % boundary.count
                let vi = Int(boundary[i])
                let vn = Int(boundary[next])
                guard vi < vertices.count, vn < vertices.count else { continue }
                let length = simd_length(vertices[vn] - vertices[vi])
                if length < minLength {
                    minLength = length
                    minIndex = i
                }
            }

            let prev = (minIndex - 1 + boundary.count) % boundary.count
            let next = (minIndex + 1) % boundary.count
            let nextNext = (minIndex + 2) % boundary.count

            // Dreieck aus der kürzesten Kante und dem gegenüberliegenden Vertex bilden
            newFaces.append([boundary[prev], boundary[minIndex], boundary[next]])

            // Vertex aus dem Rand entfernen
            boundary.remove(at: minIndex)
        }

        return newFaces
    }

    // MARK: - Lochfüllung: Ear Clipping

    /// Füllt größere Löcher durch Projektion auf eine Ebene und
    /// Triangulierung mit dem Ear-Clipping-Algorithmus.
    private func fillHoleEarClipping(loop: BoundaryLoop, vertices: [SIMD3<Float>]) -> [[UInt32]] {
        let loopVerts = loop.vertices
        guard loopVerts.count >= 3 else { return [] }

        // Loch-Ebene durch Least-Squares-Fit bestimmen
        let positions = loopVerts.compactMap { idx -> SIMD3<Float>? in
            Int(idx) < vertices.count ? vertices[Int(idx)] : nil
        }
        guard positions.count >= 3 else { return [] }

        let (center, normal) = fitPlane(to: positions)

        // Lokales 2D-Koordinatensystem auf der Ebene aufbauen
        let (uAxis, vAxis) = createPlaneBasis(normal: normal)

        // 3D-Randpunkte auf 2D projizieren
        let projected: [SIMD2<Float>] = positions.map { p in
            let d = p - center
            return SIMD2<Float>(simd_dot(d, uAxis), simd_dot(d, vAxis))
        }

        // Ear-Clipping auf 2D-Polygon
        var indexList = Array(0..<loopVerts.count)
        var newFaces: [[UInt32]] = []
        var safetyCounter = loopVerts.count * loopVerts.count

        while indexList.count >= 3 && safetyCounter > 0 {
            safetyCounter -= 1
            var earFound = false

            for i in 0..<indexList.count {
                let prevIdx = (i - 1 + indexList.count) % indexList.count
                let nextIdx = (i + 1) % indexList.count

                let a = projected[indexList[prevIdx]]
                let b = projected[indexList[i]]
                let c = projected[indexList[nextIdx]]

                // Prüfe ob das Dreieck ein konvexes "Ohr" ist
                guard isConvex(a, b, c) else { continue }

                // Prüfe ob kein anderer Punkt innerhalb des Dreiecks liegt
                var containsOther = false
                for j in 0..<indexList.count {
                    if j == prevIdx || j == i || j == nextIdx { continue }
                    if pointInTriangle(projected[indexList[j]], a, b, c) {
                        containsOther = true
                        break
                    }
                }

                guard !containsOther else { continue }

                // Ohr gefunden: Dreieck erzeugen
                let face = [
                    loopVerts[indexList[prevIdx]],
                    loopVerts[indexList[i]],
                    loopVerts[indexList[nextIdx]]
                ]
                newFaces.append(face)
                indexList.remove(at: i)
                earFound = true
                break
            }

            if !earFound { break }
        }

        return newFaces
    }

    /// Prüft ob der Winkel bei B konvex ist (gegen den Uhrzeigersinn)
    private func isConvex(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Bool {
        let cross = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        return cross > 0
    }

    /// Prüft ob ein Punkt innerhalb eines 2D-Dreiecks liegt
    private func pointInTriangle(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Bool {
        let d1 = sign2D(p, a, b)
        let d2 = sign2D(p, b, c)
        let d3 = sign2D(p, c, a)

        let hasNeg = (d1 < 0) || (d2 < 0) || (d3 < 0)
        let hasPos = (d1 > 0) || (d2 > 0) || (d3 > 0)

        return !(hasNeg && hasPos)
    }

    private func sign2D(_ p1: SIMD2<Float>, _ p2: SIMD2<Float>, _ p3: SIMD2<Float>) -> Float {
        return (p1.x - p3.x) * (p2.y - p3.y) - (p2.x - p3.x) * (p1.y - p3.y)
    }

    // MARK: - Ebenen-Anpassung

    /// Bestimmt eine Ausgleichsebene (Mittelpunkt + Normale) durch Least-Squares
    private func fitPlane(to points: [SIMD3<Float>]) -> (center: SIMD3<Float>, normal: SIMD3<Float>) {
        let center = points.reduce(SIMD3<Float>.zero, +) / Float(points.count)

        // Kovarianzmatrix berechnen
        var cxx: Float = 0, cxy: Float = 0, cxz: Float = 0
        var cyy: Float = 0, cyz: Float = 0, czz: Float = 0

        for p in points {
            let d = p - center
            cxx += d.x * d.x
            cxy += d.x * d.y
            cxz += d.x * d.z
            cyy += d.y * d.y
            cyz += d.y * d.z
            czz += d.z * d.z
        }

        // Normalen als Eigenvektor des kleinsten Eigenwertes bestimmen
        // Vereinfachte Methode: Kreuzprodukt-basiert
        let weighted1 = SIMD3<Float>(cxx, cxy, cxz)
        let weighted2 = SIMD3<Float>(cxy, cyy, cyz)
        let weighted3 = SIMD3<Float>(cxz, cyz, czz)

        var normal = simd_cross(weighted1, weighted2)
        if simd_length(normal) < 1e-8 {
            normal = simd_cross(weighted1, weighted3)
        }
        if simd_length(normal) < 1e-8 {
            normal = simd_cross(weighted2, weighted3)
        }
        if simd_length(normal) < 1e-8 {
            normal = SIMD3<Float>(0, 1, 0)
        } else {
            normal = simd_normalize(normal)
        }

        return (center, normal)
    }

    /// Erzeugt zwei orthogonale Achsen auf einer Ebene mit gegebener Normaler
    private func createPlaneBasis(normal: SIMD3<Float>) -> (u: SIMD3<Float>, v: SIMD3<Float>) {
        let reference: SIMD3<Float> = abs(simd_dot(normal, SIMD3<Float>(0, 1, 0))) < 0.9
            ? SIMD3<Float>(0, 1, 0)
            : SIMD3<Float>(1, 0, 0)

        let u = simd_normalize(simd_cross(normal, reference))
        let v = simd_normalize(simd_cross(normal, u))
        return (u, v)
    }

    // MARK: - Mikrolücken verschmelzen

    /// Verschmelzt nahe beieinanderliegende Randvertices um Mikrolücken zu schließen
    private func mergeBoundaryVertices(
        _ vertices: inout [SIMD3<Float>],
        _ normals: inout [SIMD3<Float>],
        _ faces: inout [[UInt32]]
    ) -> Int {
        // Randvertices finden
        var edgeCount: [Edge: Int] = [:]
        for face in faces {
            guard face.count >= 3 else { continue }
            for i in 0..<face.count {
                let edge = Edge(face[i], face[(i + 1) % face.count])
                edgeCount[edge, default: 0] += 1
            }
        }

        var boundaryVertices = Set<UInt32>()
        for (edge, count) in edgeCount where count == 1 {
            boundaryVertices.insert(edge.v0)
            boundaryVertices.insert(edge.v1)
        }

        guard boundaryVertices.count >= 2 else { return 0 }

        // Nahe Randvertex-Paare finden
        let boundaryList = Array(boundaryVertices)
        var mergeMap: [UInt32: UInt32] = [:]
        var mergeCount = 0
        let thresholdSq = microGapThreshold * microGapThreshold

        for i in 0..<boundaryList.count {
            let vi = Int(boundaryList[i])
            guard vi < vertices.count, mergeMap[boundaryList[i]] == nil else { continue }

            for j in (i + 1)..<boundaryList.count {
                let vj = Int(boundaryList[j])
                guard vj < vertices.count, mergeMap[boundaryList[j]] == nil else { continue }

                let diff = vertices[vi] - vertices[vj]
                if simd_dot(diff, diff) < thresholdSq {
                    // Vertex j auf Vertex i verschmelzen
                    let midPoint = (vertices[vi] + vertices[vj]) / 2
                    vertices[vi] = midPoint
                    mergeMap[boundaryList[j]] = boundaryList[i]
                    mergeCount += 1
                }
            }
        }

        // Faces aktualisieren: verschmolzene Indizes ersetzen
        if !mergeMap.isEmpty {
            for fi in 0..<faces.count {
                for vi in 0..<faces[fi].count {
                    if let target = mergeMap[faces[fi][vi]] {
                        faces[fi][vi] = target
                    }
                }
            }

            // Degenerierte Dreiecke entfernen (Dreiecke mit doppelten Vertices)
            faces = faces.filter { face in
                guard face.count >= 3 else { return false }
                return Set(face).count == face.count
            }
        }

        return mergeCount
    }

    // MARK: - Selbstüberschneidungen entfernen

    /// Entfernt Dreiecke die sich selbst überschneiden (degenerierte Geometrie)
    private func removeSelfIntersections(
        _ vertices: inout [SIMD3<Float>],
        _ faces: inout [[UInt32]]
    ) -> Int {
        var removed = 0

        // Degenerierte Dreiecke (Fläche ~0) entfernen
        let originalCount = faces.count
        faces = faces.filter { face in
            guard face.count >= 3 else { return false }
            let i0 = Int(face[0]), i1 = Int(face[1]), i2 = Int(face[2])
            guard i0 < vertices.count, i1 < vertices.count, i2 < vertices.count else { return false }

            let edge1 = vertices[i1] - vertices[i0]
            let edge2 = vertices[i2] - vertices[i0]
            let crossProduct = simd_cross(edge1, edge2)
            let area = simd_length(crossProduct) * 0.5

            // Dreiecke mit verschwindender Fläche entfernen
            return area > 1e-10
        }

        removed = originalCount - faces.count

        // Dreiecke mit umgekehrten Normalen erkennen (lokale Konsistenz prüfen)
        // Aufbau der Face-Adjazenz
        var edgeToFaces: [Edge: [Int]] = [:]
        for (fi, face) in faces.enumerated() {
            guard face.count >= 3 else { continue }
            for i in 0..<face.count {
                let edge = Edge(face[i], face[(i + 1) % face.count])
                edgeToFaces[edge, default: []].append(fi)
            }
        }

        // Dreiecke markieren deren Normale stark von allen Nachbarn abweicht
        var toRemove = Set<Int>()
        for (fi, face) in faces.enumerated() {
            guard face.count >= 3 else { continue }
            let i0 = Int(face[0]), i1 = Int(face[1]), i2 = Int(face[2])
            guard i0 < vertices.count, i1 < vertices.count, i2 < vertices.count else { continue }

            let faceNormal = simd_normalize(simd_cross(
                vertices[i1] - vertices[i0],
                vertices[i2] - vertices[i0]
            ))

            // Nachbar-Normalen sammeln
            var neighborNormals: [SIMD3<Float>] = []
            for i in 0..<face.count {
                let edge = Edge(face[i], face[(i + 1) % face.count])
                for neighborFi in edgeToFaces[edge, default: []] where neighborFi != fi {
                    let nf = faces[neighborFi]
                    guard nf.count >= 3 else { continue }
                    let ni0 = Int(nf[0]), ni1 = Int(nf[1]), ni2 = Int(nf[2])
                    guard ni0 < vertices.count, ni1 < vertices.count, ni2 < vertices.count else { continue }
                    let n = simd_normalize(simd_cross(
                        vertices[ni1] - vertices[ni0],
                        vertices[ni2] - vertices[ni0]
                    ))
                    neighborNormals.append(n)
                }
            }

            // Wenn alle Nachbarn entgegengesetzte Normalen haben = umgedrehtes Dreieck
            if neighborNormals.count >= 2 {
                let allOpposite = neighborNormals.allSatisfy { n in
                    simd_dot(faceNormal, n) < -0.5
                }
                if allOpposite {
                    toRemove.insert(fi)
                }
            }
        }

        if !toRemove.isEmpty {
            faces = faces.enumerated().compactMap { (i, f) in
                toRemove.contains(i) ? nil : f
            }
            removed += toRemove.count
        }

        return removed
    }

    // MARK: - Isolierte Cluster entfernen

    /// Entfernt isolierte Vertex-Cluster (Rauschen/Artefakte) die zu klein sind
    private func removeIsolatedClusters(
        _ vertices: inout [SIMD3<Float>],
        _ normals: inout [SIMD3<Float>],
        _ faces: inout [[UInt32]]
    ) -> Int {
        let vertexCount = vertices.count
        guard vertexCount > 0 else { return 0 }

        // Vertex-Adjazenz aus Faces aufbauen
        var vertexAdjacency: [[Int]] = Array(repeating: [], count: vertexCount)
        for face in faces {
            for i in 0..<face.count {
                let vi = Int(face[i])
                let vj = Int(face[(i + 1) % face.count])
                guard vi < vertexCount, vj < vertexCount else { continue }
                vertexAdjacency[vi].append(vj)
                vertexAdjacency[vj].append(vi)
            }
        }

        // Connected Components finden
        var visited = [Bool](repeating: false, count: vertexCount)
        var components: [[Int]] = []

        for start in 0..<vertexCount {
            guard !visited[start] else { continue }

            var component: [Int] = []
            var queue: [Int] = [start]
            visited[start] = true

            while !queue.isEmpty {
                let current = queue.removeFirst()
                component.append(current)

                for neighbor in vertexAdjacency[current] {
                    guard !visited[neighbor] else { continue }
                    visited[neighbor] = true
                    queue.append(neighbor)
                }
            }

            components.append(component)
        }

        // Größte Komponente behalten, kleine entfernen
        guard components.count > 1 else { return 0 }

        let largestComponentSize = components.max(by: { $0.count < $1.count })?.count ?? 0
        var verticesToRemove = Set<UInt32>()

        for component in components {
            if component.count < minClusterSize && component.count < largestComponentSize {
                for v in component {
                    verticesToRemove.insert(UInt32(v))
                }
            }
        }

        guard !verticesToRemove.isEmpty else { return 0 }

        // Faces entfernen die Vertices aus entfernten Clustern verwenden
        let originalFaceCount = faces.count
        faces = faces.filter { face in
            !face.contains(where: { verticesToRemove.contains($0) })
        }

        return originalFaceCount - faces.count
    }

    // MARK: - Normalen-Neuberechnung

    /// Berechnet Vertex-Normalen neu basierend auf den anliegenden Dreiecken
    private func recalculateNormals(
        _ normals: inout [SIMD3<Float>],
        vertices: [SIMD3<Float>],
        faces: [[UInt32]]
    ) {
        let vertexCount = vertices.count
        guard vertexCount > 0 else { return }

        // Sicherstellen dass genug Normalen vorhanden sind
        while normals.count < vertexCount {
            normals.append(SIMD3<Float>(0, 1, 0))
        }

        var normalAccum = [SIMD3<Float>](repeating: .zero, count: vertexCount)
        var normalCount = [Int](repeating: 0, count: vertexCount)

        for face in faces {
            guard face.count >= 3 else { continue }
            let i0 = Int(face[0]), i1 = Int(face[1]), i2 = Int(face[2])
            guard i0 < vertexCount, i1 < vertexCount, i2 < vertexCount else { continue }

            let faceNormal = simd_cross(vertices[i1] - vertices[i0], vertices[i2] - vertices[i0])
            // Nicht normalisiert, damit größere Dreiecke mehr Gewicht haben

            for idx in face {
                let i = Int(idx)
                guard i < vertexCount else { continue }
                normalAccum[i] += faceNormal
                normalCount[i] += 1
            }
        }

        for i in 0..<vertexCount {
            if normalCount[i] > 0 {
                let len = simd_length(normalAccum[i])
                normals[i] = len > 0 ? normalAccum[i] / len : SIMD3<Float>(0, 1, 0)
            }
        }
    }

    // MARK: - Laplace-Glättung

    /// Wendet Laplace-Glättung nur auf Vertices in reparierten Bereichen an.
    /// Original-Scan-Detail bleibt erhalten.
    private func applySmoothingToHealedRegions(
        _ vertices: inout [SIMD3<Float>],
        _ normals: inout [SIMD3<Float>],
        faces: [[UInt32]],
        healedIndices: Set<UInt32>
    ) -> Int {
        let vertexCount = vertices.count
        guard vertexCount > 0 else { return 0 }

        // Vertex-Nachbarschaft aufbauen
        var adjacency: [Set<Int>] = Array(repeating: Set<Int>(), count: vertexCount)
        for face in faces {
            for i in 0..<face.count {
                let vi = Int(face[i])
                let vj = Int(face[(i + 1) % face.count])
                guard vi < vertexCount, vj < vertexCount else { continue }
                adjacency[vi].insert(vj)
                adjacency[vj].insert(vi)
            }
        }

        // Glättungsbereich: reparierte Vertices plus direkte Nachbarn (Übergang)
        var smoothSet = Set<Int>()
        for idx in healedIndices {
            let i = Int(idx)
            guard i < vertexCount else { continue }
            smoothSet.insert(i)
            for neighbor in adjacency[i] {
                smoothSet.insert(neighbor)
            }
        }

        // Laplace-Glättung iterieren
        for _ in 0..<smoothingIterations {
            var newPositions = vertices

            for vIdx in smoothSet {
                let neighbors = adjacency[vIdx]
                guard !neighbors.isEmpty else { continue }

                var laplacian = SIMD3<Float>.zero
                for nIdx in neighbors {
                    laplacian += vertices[nIdx]
                }
                laplacian = laplacian / Float(neighbors.count) - vertices[vIdx]

                newPositions[vIdx] = vertices[vIdx] + smoothingLambda * laplacian
            }

            vertices = newPositions
        }

        // Normalen im geglätteten Bereich neu berechnen
        recalculateNormals(&normals, vertices: vertices, faces: faces)

        return smoothSet.isEmpty ? 0 : 1
    }
}
