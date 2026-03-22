import Foundation
import simd
import CoreML

/// KI-Service zur Erkennung von Sicken und Bodenstrukturen
class RidgeDetectionService {

    // MARK: - Sickenerkennung

    /// Erkennt Sicken im Mesh-Daten des Bodens
    func detectRidges(in meshData: MeshData) async -> [DetectedRidge] {
        var detectedRidges: [DetectedRidge] = []

        // 1. Höhenkarte aus Mesh generieren
        let heightMap = generateHeightMap(from: meshData)

        // 2. Lokale Minima/Maxima finden (Sicken sind Vertiefungen/Erhöhungen)
        let features = extractHeightFeatures(from: heightMap)

        // 3. Sicken aus Features extrahieren
        for feature in features {
            if let ridge = classifyFeature(feature, meshData: meshData) {
                detectedRidges.append(ridge)
            }
        }

        return detectedRidges
    }

    // MARK: - Höhenkarte

    private struct HeightMap {
        let width: Int
        let height: Int
        let resolution: Float  // Meter pro Pixel
        let origin: SIMD2<Float>
        var data: [[Float]]    // Höhenwerte

        func heightAt(x: Int, z: Int) -> Float? {
            guard x >= 0 && x < width && z >= 0 && z < height else { return nil }
            return data[z][x]
        }
    }

    private func generateHeightMap(from meshData: MeshData) -> HeightMap {
        guard let bbox = meshData.boundingBox else {
            return HeightMap(width: 0, height: 0, resolution: 0.005,
                           origin: .zero, data: [])
        }

        let resolution: Float = 0.005  // 5 mm Auflösung für Sicken
        let width = Int(bbox.size.x / resolution) + 1
        let height = Int(bbox.size.z / resolution) + 1
        let origin = SIMD2<Float>(bbox.min.x, bbox.min.z)

        // Initialisierung mit NaN (kein Wert)
        var data = [[Float]](repeating: [Float](repeating: .nan, count: width), count: height)
        var counts = [[Int]](repeating: [Int](repeating: 0, count: width), count: height)

        // Vertices auf Höhenkarte projizieren
        for vertex in meshData.vertices {
            let cellX = Int((vertex.x - origin.x) / resolution)
            let cellZ = Int((vertex.z - origin.y) / resolution)

            guard cellX >= 0 && cellX < width && cellZ >= 0 && cellZ < height else { continue }

            if data[cellZ][cellX].isNaN {
                data[cellZ][cellX] = vertex.y
            } else {
                // Durchschnitt bilden für genauere Höhenwerte
                let count = Float(counts[cellZ][cellX])
                data[cellZ][cellX] = (data[cellZ][cellX] * count + vertex.y) / (count + 1)
            }
            counts[cellZ][cellX] += 1
        }

        // Lücken in der Höhenkarte interpolieren
        interpolateGaps(&data, width: width, height: height)

        return HeightMap(width: width, height: height, resolution: resolution,
                        origin: origin, data: data)
    }

    private func interpolateGaps(_ data: inout [[Float]], width: Int, height: Int) {
        // Einfache bilineare Interpolation für Lücken
        for z in 0..<height {
            for x in 0..<width {
                guard data[z][x].isNaN else { continue }

                var sum: Float = 0
                var count: Float = 0
                let searchRadius = 3

                for dz in -searchRadius...searchRadius {
                    for dx in -searchRadius...searchRadius {
                        let nx = x + dx
                        let nz = z + dz
                        if nx >= 0 && nx < width && nz >= 0 && nz < height {
                            if !data[nz][nx].isNaN {
                                let dist = sqrt(Float(dx * dx + dz * dz))
                                let weight = 1.0 / max(dist, 1.0)
                                sum += data[nz][nx] * weight
                                count += weight
                            }
                        }
                    }
                }

                if count > 0 {
                    data[z][x] = sum / count
                }
            }
        }
    }

    // MARK: - Feature-Extraktion

    private struct HeightFeature {
        var cells: [(x: Int, z: Int)]
        var averageDepth: Float      // Durchschnittliche Tiefe/Höhe relativ zum Umfeld
        var direction: SIMD2<Float>  // Hauptrichtung der Struktur
        var length: Float            // Länge in Zellen
        var width: Float             // Breite in Zellen
    }

    private func extractHeightFeatures(from heightMap: HeightMap) -> [HeightFeature] {
        guard heightMap.width > 0 && heightMap.height > 0 else { return [] }

        var features: [HeightFeature] = []

        // Referenzhöhe berechnen (Medianwert als Bodenniveau)
        let allHeights = heightMap.data.flatMap { $0 }.filter { !$0.isNaN }
        guard !allHeights.isEmpty else { return [] }
        let sortedHeights = allHeights.sorted()
        let referenceHeight = sortedHeights[sortedHeights.count / 2]

        // Schwellwert für Sicken (Abweichung vom Bodenniveau)
        let threshold: Float = 0.002  // 2 mm Abweichung = Sicke

        // Zellen markieren die über/unter dem Schwellwert liegen
        var significantCells: [[Bool]] = Array(
            repeating: Array(repeating: false, count: heightMap.width),
            count: heightMap.height
        )

        for z in 0..<heightMap.height {
            for x in 0..<heightMap.width {
                let h = heightMap.data[z][x]
                if !h.isNaN && abs(h - referenceHeight) > threshold {
                    significantCells[z][x] = true
                }
            }
        }

        // Connected Component Labeling (zusammenhängende Bereiche finden)
        var visited = Array(
            repeating: Array(repeating: false, count: heightMap.width),
            count: heightMap.height
        )

        for z in 0..<heightMap.height {
            for x in 0..<heightMap.width {
                guard significantCells[z][x] && !visited[z][x] else { continue }

                // BFS um zusammenhängende Region zu finden
                var regionCells: [(x: Int, z: Int)] = []
                var queue: [(x: Int, z: Int)] = [(x, z)]
                visited[z][x] = true

                while !queue.isEmpty {
                    let cell = queue.removeFirst()
                    regionCells.append(cell)

                    for (dx, dz) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                        let nx = cell.x + dx
                        let nz = cell.z + dz
                        if nx >= 0 && nx < heightMap.width && nz >= 0 && nz < heightMap.height {
                            if significantCells[nz][nx] && !visited[nz][nx] {
                                visited[nz][nx] = true
                                queue.append((nx, nz))
                            }
                        }
                    }
                }

                // Mindestgröße für Sicke: 10 Zellen (bei 5mm = 5cm Minimum)
                guard regionCells.count >= 10 else { continue }

                // Feature aus Region berechnen
                let avgDepth = regionCells.reduce(Float(0)) { sum, cell in
                    sum + (heightMap.data[cell.z][cell.x] - referenceHeight)
                } / Float(regionCells.count)

                // Hauptrichtung via PCA (vereinfacht)
                let direction = calculatePrincipalDirection(cells: regionCells)

                let feature = HeightFeature(
                    cells: regionCells,
                    averageDepth: avgDepth,
                    direction: direction,
                    length: Float(regionCells.count),  // Vereinfacht
                    width: 1.0
                )

                features.append(feature)
            }
        }

        return features
    }

    private func calculatePrincipalDirection(cells: [(x: Int, z: Int)]) -> SIMD2<Float> {
        let count = Float(cells.count)
        let meanX = cells.reduce(Float(0)) { $0 + Float($1.x) } / count
        let meanZ = cells.reduce(Float(0)) { $0 + Float($1.z) } / count

        var cov_xx: Float = 0
        var cov_xz: Float = 0
        var cov_zz: Float = 0

        for cell in cells {
            let dx = Float(cell.x) - meanX
            let dz = Float(cell.z) - meanZ
            cov_xx += dx * dx
            cov_xz += dx * dz
            cov_zz += dz * dz
        }

        // Eigenwert-Berechnung für 2x2 Matrix
        let trace = cov_xx + cov_zz
        let det = cov_xx * cov_zz - cov_xz * cov_xz
        let discriminant = max(0, trace * trace / 4 - det)
        let eigenvalue = trace / 2 + sqrt(discriminant)

        // Eigenvektor
        let vx = cov_xz
        let vz = eigenvalue - cov_xx
        let length = sqrt(vx * vx + vz * vz)

        if length > 0 {
            return SIMD2<Float>(vx / length, vz / length)
        }
        return SIMD2<Float>(1, 0)
    }

    // MARK: - Klassifikation

    private func classifyFeature(_ feature: HeightFeature, meshData: MeshData) -> DetectedRidge? {
        guard let bbox = meshData.boundingBox else { return nil }

        let resolution: Float = 0.005

        // Pfad der Sicke berechnen (Zellen -> Weltkoordinaten)
        let path = feature.cells.map { cell -> SIMD3<Float> in
            let x = bbox.min.x + Float(cell.x) * resolution
            let z = bbox.min.z + Float(cell.z) * resolution
            let y = meshData.vertices.first?.y ?? 0  // Referenzhöhe
            return SIMD3<Float>(x, y, z)
        }

        // Breite aus dem Feature schätzen
        let width = Float(feature.width) * resolution
        let depth = abs(feature.averageDepth)

        // Sicken-Typ bestimmen
        let type: RidgeType
        let aspectRatio = feature.length / max(feature.width, 1)
        let dirAngle = atan2(feature.direction.y, feature.direction.x)

        if aspectRatio > 5 {
            // Längliche Struktur
            if abs(dirAngle) < 0.3 || abs(dirAngle - .pi) < 0.3 {
                type = .lengthwise
            } else if abs(dirAngle - .pi / 2) < 0.3 {
                type = .crosswise
            } else {
                type = .lengthwise
            }
        } else if aspectRatio < 2 {
            type = .circular
        } else {
            type = .irregular
        }

        // Konfidenz basierend auf Größe und Tiefe
        let sizeConfidence = min(1.0, Float(feature.cells.count) / 100.0)
        let depthConfidence = min(1.0, depth / 0.01)  // 1 cm Tiefe = volle Konfidenz
        let confidence = (sizeConfidence + depthConfidence) / 2

        // Nur Sicken mit ausreichender Konfidenz zurückgeben
        guard confidence > 0.3 else { return nil }

        return DetectedRidge(
            path: path,
            width: width,
            depth: depth,
            confidence: confidence,
            type: type
        )
    }
}
