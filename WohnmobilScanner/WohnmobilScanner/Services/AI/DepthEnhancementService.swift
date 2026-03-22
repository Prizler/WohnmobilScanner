import Foundation
import simd
import ARKit
import CoreVideo
import Accelerate

// MARK: - Verbesserte Tiefendaten

/// Enthält die verbesserten Tiefenwerte nach Filterung und Interpolation
struct EnhancedDepthData {
    let depthValues: [[Float]]
    let confidenceValues: [[Float]]
    let width: Int
    let height: Int
    let resolution: Float   // Meter pro Pixel
}

// MARK: - KI-Tiefenverbesserungsservice

/// Verbessert LiDAR-Tiefenkarten für höhere Mesh-Qualität durch bilaterale
/// Filterung, zeitliche Mittelung, Lückeninterpolation und Ausreißerentfernung.
class DepthEnhancementService {

    // MARK: - Konfiguration

    /// Räumlicher Kernel-Radius für bilaterale Filterung (in Pixeln)
    private let spatialKernelRadius = 3

    /// Standardabweichung des räumlichen Gauß-Kernels
    private let spatialSigma: Float = 2.0

    /// Standardabweichung des Tiefenbereich-Kernels
    private let depthRangeSigma: Float = 0.02

    /// Maximale Anzahl akkumulierter Frames für zeitliche Mittelung
    private let maxTemporalFrames = 8

    /// Schwellwert für Ausreißer: Vielfaches der lokalen Standardabweichung
    private let outlierThreshold: Float = 2.5

    /// Median-Filterradius für Ausreißererkennung
    private let medianFilterRadius = 2

    /// Interpolationsradius für Lückenfüllung (in Pixeln)
    private let interpolationRadius = 4

    // MARK: - Zeitliche Akkumulation

    /// Gespeicherte Frames für zeitliche Mittelung
    private var temporalBuffer: [(depth: [[Float]], confidence: [[Float]])] = []

    // MARK: - Öffentliche Schnittstelle

    /// Verbessert eine einzelne Tiefenkarte mit allen verfügbaren Verfahren.
    ///
    /// Ablauf:
    /// 1. Rohwerte aus CVPixelBuffer extrahieren
    /// 2. Ausreißer erkennen und entfernen (lokaler Median-Vergleich)
    /// 3. Bilaterale Filterung (kantenerhaltende Glättung)
    /// 4. Zeitliche Mittelung mit Konfidenzgewichtung
    /// 5. Lückeninterpolation
    /// 6. Konfidenzwerte aktualisieren
    ///
    /// - Parameters:
    ///   - depthBuffer: Rohe Tiefenkarte vom LiDAR-Sensor.
    ///   - confidenceBuffer: Zugehörige Konfidenzkarte.
    /// - Returns: Verbesserte Tiefendaten.
    func enhanceDepthMap(
        depthBuffer: CVPixelBuffer,
        confidenceBuffer: CVPixelBuffer?
    ) -> EnhancedDepthData {
        // Rohdaten extrahieren
        var rawDepth = extractDepthValues(from: depthBuffer)
        let rawConfidence = extractConfidenceValues(from: confidenceBuffer, width: rawDepth.first?.count ?? 0, height: rawDepth.count)

        let width = rawDepth.first?.count ?? 0
        let height = rawDepth.count
        guard width > 0, height > 0 else {
            return EnhancedDepthData(depthValues: [], confidenceValues: [], width: 0, height: 0, resolution: 0)
        }

        // Schritt 1: Ausreißer entfernen
        var confidence = rawConfidence
        rejectOutliers(&rawDepth, confidence: &confidence)

        // Schritt 2: Bilaterale Filterung
        let filtered = applyBilateralFilter(rawDepth, confidence: confidence)

        // Schritt 3: Zeitliche Mittelung
        temporalBuffer.append((depth: filtered, confidence: confidence))
        if temporalBuffer.count > maxTemporalFrames {
            temporalBuffer.removeFirst()
        }
        let (temporalDepth, temporalConfidence) = applyTemporalAveraging()

        // Schritt 4: Lückeninterpolation
        var finalDepth = temporalDepth
        var finalConfidence = temporalConfidence
        interpolateHoles(&finalDepth, confidence: &finalConfidence)

        // Schritt 5: Konfidenz anpassen basierend auf temporaler Konsistenz
        boostConfidence(&finalConfidence, depth: finalDepth)

        let resolution = estimateResolution(width: width, height: height)

        return EnhancedDepthData(
            depthValues: finalDepth,
            confidenceValues: finalConfidence,
            width: width,
            height: height,
            resolution: resolution
        )
    }

    /// Führt kantenerhaltende Hochskalierung der Tiefenkarte durch.
    ///
    /// Verdoppelt die Auflösung unter Berücksichtigung von Kantenpositionen
    /// aus dem Kamerabild.
    ///
    /// - Parameters:
    ///   - depthData: Eingabe-Tiefendaten.
    ///   - cameraEdges: Kantenkarte des Kamerabilds (gleiche Auflösung wie Tiefe).
    /// - Returns: Tiefendaten mit doppelter Auflösung.
    func edgeAwareUpsample(
        depthData: EnhancedDepthData,
        cameraEdges: [[Float]]
    ) -> EnhancedDepthData {
        let srcWidth = depthData.width
        let srcHeight = depthData.height
        let dstWidth = srcWidth * 2
        let dstHeight = srcHeight * 2

        guard srcWidth > 0, srcHeight > 0 else { return depthData }

        var upsampled = [[Float]](repeating: [Float](repeating: 0, count: dstWidth), count: dstHeight)
        var upsampledConf = [[Float]](repeating: [Float](repeating: 0, count: dstWidth), count: dstHeight)

        let depth = depthData.depthValues
        let conf = depthData.confidenceValues

        for y in 0..<dstHeight {
            for x in 0..<dstWidth {
                let srcX = Float(x) / 2.0
                let srcY = Float(y) / 2.0

                let x0 = Int(floor(srcX))
                let y0 = Int(floor(srcY))
                let x1 = min(x0 + 1, srcWidth - 1)
                let y1 = min(y0 + 1, srcHeight - 1)

                let fx = srcX - Float(x0)
                let fy = srcY - Float(y0)

                // Tiefenwerte der 4 Nachbarpixel
                let d00 = depth[y0][x0]
                let d10 = depth[y0][x1]
                let d01 = depth[y1][x0]
                let d11 = depth[y1][x1]

                // Kantenstärke an diesem Pixel (wenn verfügbar)
                let edgeStrength: Float
                if y0 < cameraEdges.count && x0 < (cameraEdges.first?.count ?? 0) {
                    edgeStrength = cameraEdges[y0][x0]
                } else {
                    edgeStrength = 0
                }

                if edgeStrength > 0.3 {
                    // An Kanten: nächsten Nachbarn verwenden statt Interpolation
                    let candidates = [(d00, 0, 0), (d10, 1, 0), (d01, 0, 1), (d11, 1, 1)]
                        .filter { !$0.0.isNaN && $0.0 > 0 }

                    if let nearest = candidates.min(by: {
                        let dx0 = fx - Float($0.1)
                        let dy0 = fy - Float($0.2)
                        let dx1 = fx - Float($1.1)
                        let dy1 = fy - Float($1.2)
                        return dx0*dx0 + dy0*dy0 < dx1*dx1 + dy1*dy1
                    }) {
                        upsampled[y][x] = nearest.0
                    } else {
                        upsampled[y][x] = 0
                    }
                } else {
                    // Bilineare Interpolation an glatten Stellen
                    let validValues = [d00, d10, d01, d11].filter { !$0.isNaN && $0 > 0 }
                    if validValues.count == 4 {
                        upsampled[y][x] = d00 * (1 - fx) * (1 - fy)
                            + d10 * fx * (1 - fy)
                            + d01 * (1 - fx) * fy
                            + d11 * fx * fy
                    } else if let avg = validValues.isEmpty ? nil : validValues.reduce(0, +) / Float(validValues.count) {
                        upsampled[y][x] = avg
                    } else {
                        upsampled[y][x] = 0
                    }
                }

                // Konfidenz interpolieren
                let c00 = conf[y0][x0]
                let c10 = conf[y0][x1]
                let c01 = conf[y1][x0]
                let c11 = conf[y1][x1]
                upsampledConf[y][x] = c00 * (1 - fx) * (1 - fy)
                    + c10 * fx * (1 - fy)
                    + c01 * (1 - fx) * fy
                    + c11 * fx * fy
            }
        }

        return EnhancedDepthData(
            depthValues: upsampled,
            confidenceValues: upsampledConf,
            width: dstWidth,
            height: dstHeight,
            resolution: depthData.resolution / 2.0
        )
    }

    /// Setzt den temporalen Puffer zurück (z.B. bei neuem Scan).
    func resetTemporalBuffer() {
        temporalBuffer.removeAll()
    }

    // MARK: - CVPixelBuffer-Extraktion

    /// Extrahiert Tiefenwerte aus einem CVPixelBuffer
    private func extractDepthValues(from buffer: CVPixelBuffer) -> [[Float]] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)

        guard let baseAddress = CVPixelBufferGetBaseAddress(buffer) else {
            return [[Float]](repeating: [Float](repeating: 0, count: width), count: height)
        }

        var result = [[Float]](repeating: [Float](repeating: 0, count: width), count: height)

        let pixelFormat = CVPixelBufferGetPixelFormatType(buffer)

        if pixelFormat == kCVPixelFormatType_DepthFloat32 {
            for y in 0..<height {
                let rowPtr = baseAddress.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float.self)
                for x in 0..<width {
                    result[y][x] = rowPtr[x]
                }
            }
        } else if pixelFormat == kCVPixelFormatType_DepthFloat16 {
            for y in 0..<height {
                let rowPtr = baseAddress.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt16.self)
                for x in 0..<width {
                    var half = rowPtr[x]
                    var floatVal: Float = 0
                    var src = vImage_Buffer(data: &half, height: 1, width: 1, rowBytes: 2)
                    var dst = vImage_Buffer(data: &floatVal, height: 1, width: 1, rowBytes: 4)
                    vImageConvert_Planar16FtoPlanarF(&src, &dst, 0)
                    result[y][x] = floatVal
                }
            }
        } else {
            // Fallback: als Float32 behandeln
            for y in 0..<height {
                let rowPtr = baseAddress.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float.self)
                for x in 0..<min(width, bytesPerRow / MemoryLayout<Float>.stride) {
                    result[y][x] = rowPtr[x]
                }
            }
        }

        return result
    }

    /// Extrahiert Konfidenzwerte aus dem Konfidenz-Buffer
    private func extractConfidenceValues(from buffer: CVPixelBuffer?, width: Int, height: Int) -> [[Float]] {
        guard let buffer = buffer else {
            return [[Float]](repeating: [Float](repeating: 0.5, count: width), count: height)
        }

        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

        let bufWidth = CVPixelBufferGetWidth(buffer)
        let bufHeight = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)

        guard let baseAddress = CVPixelBufferGetBaseAddress(buffer) else {
            return [[Float]](repeating: [Float](repeating: 0.5, count: width), count: height)
        }

        var result = [[Float]](repeating: [Float](repeating: 0, count: bufWidth), count: bufHeight)

        for y in 0..<bufHeight {
            let rowPtr = baseAddress.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<bufWidth {
                // ARKit Konfidenzwerte: 0 = niedrig, 1 = mittel, 2 = hoch
                let rawValue = rowPtr[x]
                switch rawValue {
                case 0: result[y][x] = 0.33
                case 1: result[y][x] = 0.66
                case 2: result[y][x] = 1.0
                default: result[y][x] = Float(rawValue) / 255.0
                }
            }
        }

        return result
    }

    // MARK: - Ausreißerentfernung

    /// Entfernt Tiefenwerte die signifikant vom lokalen Median abweichen
    private func rejectOutliers(_ depth: inout [[Float]], confidence: inout [[Float]]) {
        let height = depth.count
        guard height > 0 else { return }
        let width = depth[0].count
        guard width > 0 else { return }

        let r = medianFilterRadius

        for y in 0..<height {
            for x in 0..<width {
                let centerDepth = depth[y][x]
                guard centerDepth > 0, !centerDepth.isNaN else { continue }

                // Lokale Nachbarwerte sammeln
                var neighbors: [Float] = []
                for dy in -r...r {
                    for dx in -r...r {
                        if dx == 0 && dy == 0 { continue }
                        let nx = x + dx
                        let ny = y + dy
                        guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }
                        let d = depth[ny][nx]
                        if d > 0 && !d.isNaN {
                            neighbors.append(d)
                        }
                    }
                }

                guard neighbors.count >= 3 else { continue }

                // Median berechnen
                neighbors.sort()
                let median = neighbors[neighbors.count / 2]

                // Standardabweichung
                let mean = neighbors.reduce(0, +) / Float(neighbors.count)
                let variance = neighbors.reduce(Float(0)) { sum, v in
                    let diff = v - mean
                    return sum + diff * diff
                } / Float(neighbors.count)
                let stdDev = sqrt(variance)

                // Ausreißer-Prüfung
                if abs(centerDepth - median) > outlierThreshold * max(stdDev, 0.005) {
                    depth[y][x] = 0 // Markiere als ungültig
                    confidence[y][x] = 0
                }
            }
        }
    }

    // MARK: - Bilaterale Filterung

    /// Wendet bilaterale Filterung an: glättet Tiefenwerte bei gleichzeitiger Kantenerhaltung.
    /// Verwendet einen räumlichen Gauß-Kernel und einen Tiefen-Kernel.
    private func applyBilateralFilter(_ depth: [[Float]], confidence: [[Float]]) -> [[Float]] {
        let height = depth.count
        guard height > 0 else { return depth }
        let width = depth[0].count
        guard width > 0 else { return depth }

        let r = spatialKernelRadius
        let spatialSigmaSq = 2.0 * spatialSigma * spatialSigma
        let depthSigmaSq = 2.0 * depthRangeSigma * depthRangeSigma

        var result = depth

        for y in 0..<height {
            for x in 0..<width {
                let centerDepth = depth[y][x]
                guard centerDepth > 0, !centerDepth.isNaN else { continue }

                var weightedSum: Float = 0
                var totalWeight: Float = 0

                for dy in -r...r {
                    for dx in -r...r {
                        let nx = x + dx
                        let ny = y + dy
                        guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }

                        let neighborDepth = depth[ny][nx]
                        guard neighborDepth > 0, !neighborDepth.isNaN else { continue }

                        // Räumlicher Kernel
                        let spatialDistSq = Float(dx * dx + dy * dy)
                        let spatialWeight = exp(-spatialDistSq / spatialSigmaSq)

                        // Tiefenbereich-Kernel
                        let depthDiff = centerDepth - neighborDepth
                        let depthWeight = exp(-(depthDiff * depthDiff) / depthSigmaSq)

                        // Konfidenzgewichtung
                        let confWeight = confidence[ny][nx]

                        let weight = spatialWeight * depthWeight * confWeight
                        weightedSum += neighborDepth * weight
                        totalWeight += weight
                    }
                }

                if totalWeight > 0 {
                    result[y][x] = weightedSum / totalWeight
                }
            }
        }

        return result
    }

    // MARK: - Zeitliche Mittelung

    /// Mittelt Tiefenwerte über mehrere Frames mit Konfidenzgewichtung
    private func applyTemporalAveraging() -> (depth: [[Float]], confidence: [[Float]]) {
        guard let first = temporalBuffer.first else {
            return (depth: [], confidence: [])
        }

        let height = first.depth.count
        let width = first.depth.first?.count ?? 0
        guard width > 0, height > 0 else {
            return (depth: first.depth, confidence: first.confidence)
        }

        if temporalBuffer.count == 1 {
            return (depth: first.depth, confidence: first.confidence)
        }

        var avgDepth = [[Float]](repeating: [Float](repeating: 0, count: width), count: height)
        var avgConf = [[Float]](repeating: [Float](repeating: 0, count: width), count: height)

        for y in 0..<height {
            for x in 0..<width {
                var weightedDepthSum: Float = 0
                var totalConfidence: Float = 0

                // Neuere Frames bekommen mehr Gewicht
                for (frameIdx, frame) in temporalBuffer.enumerated() {
                    guard y < frame.depth.count, x < frame.depth[y].count else { continue }
                    guard y < frame.confidence.count, x < frame.confidence[y].count else { continue }

                    let d = frame.depth[y][x]
                    let c = frame.confidence[y][x]
                    guard d > 0, !d.isNaN else { continue }

                    let temporalWeight = Float(frameIdx + 1) / Float(temporalBuffer.count)
                    let weight = c * temporalWeight

                    weightedDepthSum += d * weight
                    totalConfidence += weight
                }

                if totalConfidence > 0 {
                    avgDepth[y][x] = weightedDepthSum / totalConfidence
                    avgConf[y][x] = min(1.0, totalConfidence / Float(temporalBuffer.count))
                }
            }
        }

        return (depth: avgDepth, confidence: avgConf)
    }

    // MARK: - Lückeninterpolation

    /// Füllt fehlende Tiefenpixel durch konfidenzgewichtete Interpolation der Nachbarn
    private func interpolateHoles(_ depth: inout [[Float]], confidence: inout [[Float]]) {
        let height = depth.count
        guard height > 0 else { return }
        let width = depth[0].count
        guard width > 0 else { return }

        let r = interpolationRadius

        for y in 0..<height {
            for x in 0..<width {
                // Nur fehlende Pixel füllen
                guard depth[y][x] <= 0 || depth[y][x].isNaN else { continue }

                var weightedSum: Float = 0
                var totalWeight: Float = 0

                for dy in -r...r {
                    for dx in -r...r {
                        if dx == 0 && dy == 0 { continue }
                        let nx = x + dx
                        let ny = y + dy
                        guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }

                        let d = depth[ny][nx]
                        guard d > 0, !d.isNaN else { continue }

                        let distSq = Float(dx * dx + dy * dy)
                        let spatialWeight = 1.0 / max(distSq, 1.0)
                        let confWeight = confidence[ny][nx]
                        let weight = spatialWeight * confWeight

                        weightedSum += d * weight
                        totalWeight += weight
                    }
                }

                if totalWeight > 0 {
                    depth[y][x] = weightedSum / totalWeight
                    // Interpolierte Werte erhalten niedrigere Konfidenz
                    confidence[y][x] = min(0.5, totalWeight / Float((2 * r + 1) * (2 * r + 1)))
                }
            }
        }
    }

    // MARK: - Konfidenz-Verbesserung

    /// Erhöht die Konfidenz für Bereiche die über mehrere Frames konsistent sind
    private func boostConfidence(_ confidence: inout [[Float]], depth: [[Float]]) {
        guard temporalBuffer.count >= 2 else { return }

        let height = confidence.count
        guard height > 0 else { return }
        let width = confidence[0].count
        guard width > 0 else { return }

        for y in 0..<height {
            for x in 0..<width {
                let currentDepth = depth[y][x]
                guard currentDepth > 0, !currentDepth.isNaN else { continue }

                // Wie konsistent ist dieser Pixel über die letzten Frames?
                var consistentFrames = 0
                for frame in temporalBuffer {
                    guard y < frame.depth.count, x < frame.depth[y].count else { continue }
                    let frameDepth = frame.depth[y][x]
                    guard frameDepth > 0, !frameDepth.isNaN else { continue }

                    if abs(frameDepth - currentDepth) < 0.01 {
                        consistentFrames += 1
                    }
                }

                let consistencyRatio = Float(consistentFrames) / Float(temporalBuffer.count)
                // Konfidenz um bis zu 20% erhöhen bei hoher Konsistenz
                let boost = consistencyRatio * 0.2
                confidence[y][x] = min(1.0, confidence[y][x] + boost)
            }
        }
    }

    // MARK: - Hilfsfunktionen

    /// Schätzt die räumliche Auflösung der Tiefenkarte in Metern pro Pixel
    private func estimateResolution(width: Int, height: Int) -> Float {
        // LiDAR-Tiefenkarte auf dem iPad/iPhone ist typischerweise 256x192
        // mit einem Sichtfeld von ca. 60° bei 1m Abstand
        let typicalFOV: Float = 1.0 // ~1m Breite bei 1m Abstand
        return typicalFOV / Float(max(width, 1))
    }
}
