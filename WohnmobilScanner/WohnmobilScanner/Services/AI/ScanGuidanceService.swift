import Foundation
import simd
import ARKit

// MARK: - Führungsaktionen

/// Mögliche Anweisungen für den Benutzer während des Scannens
enum GuidanceAction: String, CaseIterable {
    case moveCloser = "Näher herangehen"
    case moveFarther = "Weiter entfernen"
    case moveLeft = "Nach links bewegen"
    case moveRight = "Nach rechts bewegen"
    case moveUp = "Nach oben bewegen"
    case moveDown = "Nach unten bewegen"
    case tiltDevice = "Gerät neigen"
    case slowDown = "Langsamer bewegen"
    case holdSteady = "Ruhig halten"
    case scanComplete = "Scan abgeschlossen"

    /// Beschreibung der Aktion auf Deutsch
    var beschreibung: String {
        switch self {
        case .moveCloser: return "Bitte bewegen Sie das Gerät näher an die Oberfläche."
        case .moveFarther: return "Bitte vergrößern Sie den Abstand zur Oberfläche."
        case .moveLeft: return "Bewegen Sie das Gerät nach links, um unerfasste Bereiche abzudecken."
        case .moveRight: return "Bewegen Sie das Gerät nach rechts, um unerfasste Bereiche abzudecken."
        case .moveUp: return "Bewegen Sie das Gerät nach oben, um höhere Bereiche zu erfassen."
        case .moveDown: return "Bewegen Sie das Gerät nach unten, um niedrigere Bereiche zu erfassen."
        case .tiltDevice: return "Neigen Sie das Gerät, um die Oberfläche aus einem besseren Winkel zu erfassen."
        case .slowDown: return "Bitte bewegen Sie das Gerät langsamer für bessere Scanqualität."
        case .holdSteady: return "Bitte halten Sie das Gerät einen Moment ruhig."
        case .scanComplete: return "Der Scan ist vollständig. Alle Bereiche wurden erfasst."
        }
    }
}

// MARK: - Führungsanweisung

/// Einzelne Scan-Anweisung mit Priorität und optionaler Richtung
struct GuidanceInstruction {
    let action: GuidanceAction
    let message: String
    let priority: Float        // 0.0 (niedrig) bis 1.0 (hoch)
    let direction: SIMD3<Float>?
}

// MARK: - KI-Scan-Führungssystem

/// Echtzeit-KI-Führungssystem das dem Benutzer anzeigt, wo als nächstes
/// gescannt werden soll, um optimale Abdeckung zu erreichen.
class ScanGuidanceService {

    // MARK: - Konfiguration

    /// Auflösung des Abdeckungsrasters in Metern
    private let gridResolution: Float = 0.02

    /// Idealer Abstand zur Oberfläche in Metern
    private let idealDistance: Float = 0.35

    /// Minimaler Abstand zur Oberfläche in Metern
    private let minDistance: Float = 0.15

    /// Maximaler Abstand zur Oberfläche in Metern
    private let maxDistance: Float = 0.60

    /// Maximale Scan-Geschwindigkeit in m/s (darüber wird Qualität reduziert)
    private let maxScanSpeed: Float = 0.3

    /// Minimaler Blickwinkel auf die Oberfläche in Rad (unter 15° = zu flach)
    private let minIncidenceAngle: Float = 0.26 // ~15 Grad

    /// Schwellwert für Abdeckungsraster-Zelle als "erfasst"
    private let coverageThreshold: Int = 2

    /// Abdeckungsrate ab der der Scan als vollständig gilt
    private let completionThreshold: Float = 0.95

    // MARK: - Zustand

    /// Abdeckungsraster: Zählt wie oft jede Zelle gescannt wurde
    private var coverageGrid: [[Int]] = []
    private var gridOrigin: SIMD2<Float> = .zero
    private var gridWidth: Int = 0
    private var gridHeight: Int = 0

    /// Zeitstempel und Positionen der letzten Frames zur Geschwindigkeitsberechnung
    private var frameHistory: [(position: SIMD3<Float>, timestamp: TimeInterval)] = []
    private let maxFrameHistoryCount = 30

    // MARK: - Öffentliche Schnittstelle

    /// Initialisiert das Abdeckungsraster für den angegebenen Scanbereich.
    ///
    /// - Parameter boundingBox: Der erwartete Scanbereich.
    func initializeCoverageGrid(for boundingBox: BoundingBox) {
        gridWidth = max(1, Int(boundingBox.size.x / gridResolution) + 1)
        gridHeight = max(1, Int(boundingBox.size.z / gridResolution) + 1)
        gridOrigin = SIMD2<Float>(boundingBox.min.x, boundingBox.min.z)
        coverageGrid = [[Int]](repeating: [Int](repeating: 0, count: gridWidth), count: gridHeight)
        frameHistory.removeAll()
    }

    /// Aktualisiert die Abdeckung basierend auf neuen Scan-Daten.
    ///
    /// - Parameter vertices: Neue Mesh-Vertices aus dem aktuellen Frame.
    func updateCoverage(with vertices: [SIMD3<Float>]) {
        for v in vertices {
            let cellX = Int((v.x - gridOrigin.x) / gridResolution)
            let cellZ = Int((v.z - gridOrigin.y) / gridResolution)
            guard cellX >= 0, cellX < gridWidth, cellZ >= 0, cellZ < gridHeight else { continue }
            coverageGrid[cellZ][cellX] += 1
        }
    }

    /// Registriert einen neuen Frame mit Geräteposition und Zeitstempel.
    ///
    /// - Parameters:
    ///   - position: Aktuelle Geräteposition im Weltkoordinatensystem.
    ///   - timestamp: Zeitstempel des Frames.
    func registerFrame(position: SIMD3<Float>, timestamp: TimeInterval) {
        frameHistory.append((position: position, timestamp: timestamp))
        if frameHistory.count > maxFrameHistoryCount {
            frameHistory.removeFirst()
        }
    }

    /// Berechnet die aktuelle Abdeckungsrate (0.0 bis 1.0).
    func currentCoverageRatio() -> Float {
        guard gridWidth > 0, gridHeight > 0 else { return 0 }

        var coveredCells = 0
        let totalCells = gridWidth * gridHeight

        for row in coverageGrid {
            for count in row {
                if count >= coverageThreshold {
                    coveredCells += 1
                }
            }
        }

        return Float(coveredCells) / Float(totalCells)
    }

    /// Generiert priorisierte Scan-Anweisungen basierend auf dem aktuellen Zustand.
    ///
    /// Analysiert Abdeckungslücken, Scan-Geschwindigkeit, Geräteabstand und
    /// Blickwinkel um dem Benutzer optimale Anweisungen zu geben.
    ///
    /// - Parameters:
    ///   - devicePosition: Aktuelle Position des Geräts.
    ///   - deviceDirection: Blickrichtung des Geräts (Normalisierter Vektor).
    ///   - surfaceDistance: Gemessener Abstand zur nächsten Oberfläche (in Metern).
    ///   - surfaceNormal: Normale der nächsten Oberfläche.
    /// - Returns: Nach Priorität sortierte Liste von Anweisungen.
    func generateGuidance(
        devicePosition: SIMD3<Float>,
        deviceDirection: SIMD3<Float>,
        surfaceDistance: Float?,
        surfaceNormal: SIMD3<Float>?
    ) -> [GuidanceInstruction] {
        var instructions: [GuidanceInstruction] = []

        // Prüfung: Scan vollständig?
        let coverage = currentCoverageRatio()
        if coverage >= completionThreshold {
            instructions.append(GuidanceInstruction(
                action: .scanComplete,
                message: "Scan ist zu \(Int(coverage * 100))% abgeschlossen. Alle Bereiche erfasst.",
                priority: 1.0,
                direction: nil
            ))
            return instructions
        }

        // Prüfung: Geschwindigkeit
        let speed = calculateCurrentSpeed()
        if speed > maxScanSpeed {
            let priority = min(1.0, speed / maxScanSpeed - 0.5)
            instructions.append(GuidanceInstruction(
                action: .slowDown,
                message: "Bitte langsamer bewegen (\(String(format: "%.1f", speed * 100)) cm/s). Die Qualität wird beeinträchtigt.",
                priority: priority,
                direction: nil
            ))
        }

        // Prüfung: Ruhig halten (sehr hohe Beschleunigung = Wackeln)
        let jitter = calculateJitter()
        if jitter > 0.02 {
            instructions.append(GuidanceInstruction(
                action: .holdSteady,
                message: "Bitte das Gerät ruhiger halten für schärfere Aufnahmen.",
                priority: 0.7,
                direction: nil
            ))
        }

        // Prüfung: Abstand zur Oberfläche
        if let distance = surfaceDistance {
            if distance < minDistance {
                instructions.append(GuidanceInstruction(
                    action: .moveFarther,
                    message: "Abstand zu gering (\(Int(distance * 100)) cm). Bitte etwas weiter entfernen.",
                    priority: 0.8,
                    direction: nil
                ))
            } else if distance > maxDistance {
                instructions.append(GuidanceInstruction(
                    action: .moveCloser,
                    message: "Abstand zu groß (\(Int(distance * 100)) cm). Bitte näher herangehen.",
                    priority: 0.8,
                    direction: nil
                ))
            }
        }

        // Prüfung: Blickwinkel
        if let normal = surfaceNormal {
            let incidenceAngle = acos(simd_clamp(abs(simd_dot(deviceDirection, normal)), 0, 1))
            if incidenceAngle > (.pi / 2 - minIncidenceAngle) {
                instructions.append(GuidanceInstruction(
                    action: .tiltDevice,
                    message: "Blickwinkel zu flach. Bitte das Gerät stärker auf die Oberfläche richten.",
                    priority: 0.6,
                    direction: normal
                ))
            }
        }

        // Abdeckungslücken analysieren und Richtungsanweisungen erzeugen
        let gapInstructions = analyzeGapsAndSuggestDirection(devicePosition: devicePosition)
        instructions.append(contentsOf: gapInstructions)

        // Nach Priorität sortieren (höchste zuerst)
        return instructions.sorted { $0.priority > $1.priority }
    }

    // MARK: - Geschwindigkeitsberechnung

    /// Berechnet die aktuelle Scan-Geschwindigkeit aus den letzten Frames
    private func calculateCurrentSpeed() -> Float {
        guard frameHistory.count >= 2 else { return 0 }

        let recent = frameHistory.suffix(5)
        guard let first = recent.first, let last = recent.last else { return 0 }

        let timeDelta = Float(last.timestamp - first.timestamp)
        guard timeDelta > 0 else { return 0 }

        let distance = simd_length(last.position - first.position)
        return distance / timeDelta
    }

    /// Berechnet das Wackeln des Geräts (Jitter) anhand der Positionsänderungen
    private func calculateJitter() -> Float {
        guard frameHistory.count >= 4 else { return 0 }

        let recent = Array(frameHistory.suffix(6))
        var velocities: [SIMD3<Float>] = []

        for i in 1..<recent.count {
            let dt = Float(recent[i].timestamp - recent[i - 1].timestamp)
            guard dt > 0 else { continue }
            let velocity = (recent[i].position - recent[i - 1].position) / dt
            velocities.append(velocity)
        }

        guard velocities.count >= 2 else { return 0 }

        // Varianz der Geschwindigkeitsvektoren als Jitter-Maß
        let meanVelocity = velocities.reduce(SIMD3<Float>.zero, +) / Float(velocities.count)
        let variance = velocities.reduce(Float(0)) { sum, v in
            let diff = v - meanVelocity
            return sum + simd_dot(diff, diff)
        } / Float(velocities.count)

        return sqrt(variance)
    }

    // MARK: - Lückenanalyse

    /// Analysiert das Abdeckungsraster, findet die größten Lücken und erzeugt
    /// Richtungsanweisungen um diese zu schließen
    private func analyzeGapsAndSuggestDirection(devicePosition: SIMD3<Float>) -> [GuidanceInstruction] {
        var instructions: [GuidanceInstruction] = []

        // Größte unerfasste Regionen finden
        let gaps = findLargestGaps(maxResults: 3)

        for (gapCenter, gapSize) in gaps {
            // Relative Richtung vom Gerät zur Lücke
            let directionToGap = gapCenter - SIMD2<Float>(devicePosition.x, devicePosition.z)
            let distance = simd_length(directionToGap)
            guard distance > 0 else { continue }

            let normalizedDir = directionToGap / distance
            let direction3D = SIMD3<Float>(normalizedDir.x, 0, normalizedDir.y)

            // Priorität basierend auf Lückengröße
            let priority = min(0.9, Float(gapSize) / Float(max(gridWidth * gridHeight, 1)) * 10.0)

            // Richtung in Aktion übersetzen
            let action = directionToAction(normalizedDir)
            let richtung = richtungsBeschreibung(normalizedDir)

            instructions.append(GuidanceInstruction(
                action: action,
                message: "Unerfasster Bereich \(richtung) erkannt (\(Int(distance * 100)) cm entfernt). Bitte dorthin scannen.",
                priority: priority,
                direction: direction3D
            ))
        }

        return instructions
    }

    /// Findet die größten zusammenhängenden Lücken im Abdeckungsraster
    private func findLargestGaps(maxResults: Int) -> [(center: SIMD2<Float>, size: Int)] {
        guard gridWidth > 0, gridHeight > 0 else { return [] }

        var visited = [[Bool]](repeating: [Bool](repeating: false, count: gridWidth), count: gridHeight)
        var gaps: [(center: SIMD2<Float>, size: Int)] = []

        for z in 0..<gridHeight {
            for x in 0..<gridWidth {
                guard coverageGrid[z][x] < coverageThreshold, !visited[z][x] else { continue }

                // BFS um zusammenhängende Lücke zu finden
                var regionCells: [(x: Int, z: Int)] = []
                var queue: [(x: Int, z: Int)] = [(x, z)]
                visited[z][x] = true

                while !queue.isEmpty {
                    let cell = queue.removeFirst()
                    regionCells.append(cell)

                    for (dx, dz) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                        let nx = cell.x + dx
                        let nz = cell.z + dz
                        guard nx >= 0, nx < gridWidth, nz >= 0, nz < gridHeight else { continue }
                        guard coverageGrid[nz][nx] < coverageThreshold, !visited[nz][nx] else { continue }
                        visited[nz][nx] = true
                        queue.append((nx, nz))
                    }
                }

                // Lückenzentrum in Weltkoordinaten
                let meanX = regionCells.reduce(Float(0)) { $0 + Float($1.x) } / Float(regionCells.count)
                let meanZ = regionCells.reduce(Float(0)) { $0 + Float($1.z) } / Float(regionCells.count)
                let worldCenter = SIMD2<Float>(
                    gridOrigin.x + meanX * gridResolution,
                    gridOrigin.y + meanZ * gridResolution
                )

                gaps.append((center: worldCenter, size: regionCells.count))
            }
        }

        // Nach Größe sortieren, größte zuerst
        return Array(gaps.sorted { $0.size > $1.size }.prefix(maxResults))
    }

    /// Übersetzt einen 2D-Richtungsvektor in eine passende GuidanceAction
    private func directionToAction(_ direction: SIMD2<Float>) -> GuidanceAction {
        let absX = abs(direction.x)
        let absY = abs(direction.y)

        if absX > absY {
            return direction.x > 0 ? .moveRight : .moveLeft
        } else {
            return direction.y > 0 ? .moveDown : .moveUp
        }
    }

    /// Erzeugt eine deutsche Richtungsbeschreibung aus einem 2D-Vektor
    private func richtungsBeschreibung(_ direction: SIMD2<Float>) -> String {
        let absX = abs(direction.x)
        let absY = abs(direction.y)

        if absX > absY * 2 {
            return direction.x > 0 ? "rechts" : "links"
        } else if absY > absX * 2 {
            return direction.y > 0 ? "vor Ihnen" : "hinter Ihnen"
        } else if direction.x > 0 {
            return direction.y > 0 ? "rechts vorne" : "rechts hinten"
        } else {
            return direction.y > 0 ? "links vorne" : "links hinten"
        }
    }

    /// Setzt den gesamten Führungszustand zurück.
    func reset() {
        coverageGrid = []
        gridWidth = 0
        gridHeight = 0
        frameHistory.removeAll()
    }
}
