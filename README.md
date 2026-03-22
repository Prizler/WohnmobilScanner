# WohnmobilScanner

iOS-App zum hochpräzisen 3D-Scannen von Oberflächen in Wohnmobilen mittels LiDAR-Sensor.

## Features

### Oberflächenscan (Wand/Decke/Möbel)
- Hochpräziser LiDAR-Scan mit maximaler Sensorauflösung
- Runde Scanpunkte zur Qualitätsverbesserung der Oberflächenerkennung
- Echtzeit-Anzeige nicht gescannter Bereiche (farbig markiert, ähnlich Polycam)
- Export als OBJ-Datei mit maximaler Detailtreue
- Framing-Vorbereitung an gescannten Flächen

### Bodenscan (Spezialfunktion)
- Dedizierter Scanmodus für Wohnmobil-Fußböden
- Erkennung von Sicken, Erhöhungen und Unebenheiten
- Wandanschlüsse bis max. 20 cm Höhe erfasst
- Flächenauswahl direkt im Display vor Scanbeginn
- Kompatibel mit physischen Scanpunkten und Scanspray

### KI-Funktionen
- Automatische Erkennung und Sicherung von Sicken
- Klassifizierung von Bodenstrukturen

## Technologie

- **Swift / SwiftUI** – Native iOS-App
- **ARKit + RealityKit** – LiDAR-Zugriff und AR-Darstellung
- **Metal** – GPU-beschleunigte Mesh-Verarbeitung
- **Core ML** – On-Device KI für Sickenerkennung
- **ModelIO** – OBJ-Export

## Systemanforderungen

- iPhone 12 Pro / iPad Pro (2020) oder neuer (LiDAR-Sensor erforderlich)
- iOS 16.0+
- Xcode 15+

## Projektstruktur

```
WohnmobilScanner/
├── App/                    # App-Einstiegspunkt
├── Views/
│   ├── Scanning/           # Oberflächenscan-UI
│   ├── Floor/              # Bodenscan-UI
│   ├── Export/             # Export-Ansichten
│   └── Common/             # Gemeinsame UI-Komponenten
├── Models/                 # Datenmodelle
├── Services/
│   ├── LiDAR/              # LiDAR-Session-Management
│   ├── MeshProcessing/     # Mesh-Verarbeitung & Optimierung
│   ├── AI/                 # KI-Sickenerkennung
│   └── Export/             # OBJ-Export
├── Extensions/             # Swift-Extensions
└── Resources/              # Assets, ML-Modelle
```

## Erste Schritte

1. Repository klonen
2. In Xcode öffnen (`WohnmobilScanner.xcodeproj`)
3. Entwicklerteam in Signing & Capabilities setzen
4. Auf einem LiDAR-fähigen Gerät ausführen (Simulator unterstützt kein LiDAR)

## Lizenz

MIT
