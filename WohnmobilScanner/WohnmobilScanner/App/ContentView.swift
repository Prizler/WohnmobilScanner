import SwiftUI

struct ContentView: View {
    @EnvironmentObject var scanManager: ScanManager

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Image(systemName: "camera.metering.spot")
                    .font(.system(size: 64))
                    .foregroundStyle(.blue)

                Text("WohnmobilScanner")
                    .font(.largeTitle.bold())

                Text("Hochpräzises 3D-Scanning\nfür Wohnmobil-Oberflächen")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Spacer()

                NavigationLink {
                    SurfaceScanView()
                } label: {
                    ScanModeButton(
                        title: "Oberflächenscan",
                        subtitle: "Wände, Decken, Möbel",
                        icon: "square.3.layers.3d",
                        color: .blue
                    )
                }

                NavigationLink {
                    FloorScanView()
                } label: {
                    ScanModeButton(
                        title: "Bodenscan",
                        subtitle: "Sicken, Erhöhungen, Wandanschlüsse",
                        icon: "rectangle.split.3x3",
                        color: .green
                    )
                }

                NavigationLink {
                    AIResultsView()
                } label: {
                    ScanModeButton(
                        title: "KI-Analyse",
                        subtitle: "Materialerkennung, Anomalien, Kanten, Reparatur",
                        icon: "brain",
                        color: .purple
                    )
                }

                NavigationLink {
                    ExportListView()
                } label: {
                    ScanModeButton(
                        title: "Gespeicherte Scans",
                        subtitle: "OBJ-Dateien verwalten & exportieren",
                        icon: "folder",
                        color: .orange
                    )
                }

                Spacer()
            }
            .padding()
        }
    }
}

struct ScanModeButton: View {
    let title: String
    let subtitle: String
    let icon: String
    let color: Color

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(.title)
                .foregroundStyle(color)
                .frame(width: 50)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .foregroundStyle(.secondary)
        }
        .padding()
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
