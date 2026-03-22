import SwiftUI

/// Echtzeit-KI-Führungsanzeige während des Scannens
struct GuidanceOverlayView: View {
    let instructions: [GuidanceInstruction]

    var body: some View {
        VStack(spacing: 8) {
            // Höchste Priorität-Anweisung groß anzeigen
            if let primary = instructions.first {
                PrimaryGuidanceView(instruction: primary)
            }

            // Weitere Anweisungen kompakt
            if instructions.count > 1 {
                HStack(spacing: 8) {
                    ForEach(Array(instructions.dropFirst().prefix(3).enumerated()), id: \.offset) { _, instruction in
                        SecondaryGuidanceView(instruction: instruction)
                    }
                }
            }
        }
        .padding(.horizontal)
        .animation(.easeInOut(duration: 0.3), value: instructions.count)
    }
}

// MARK: - Primäre Anweisung

struct PrimaryGuidanceView: View {
    let instruction: GuidanceInstruction

    var body: some View {
        HStack(spacing: 12) {
            // Richtungspfeil
            Image(systemName: actionIcon(instruction.action))
                .font(.title2)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(actionColor(instruction.action))
                .clipShape(Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(instruction.message)
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
                    .lineLimit(2)

                // Prioritätsbalken
                GeometryReader { geometry in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(actionColor(instruction.action).opacity(0.7))
                        .frame(width: geometry.size.width * CGFloat(instruction.priority), height: 3)
                }
                .frame(height: 3)
            }

            Spacer()
        }
        .padding(12)
        .background(.black.opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func actionIcon(_ action: GuidanceAction) -> String {
        switch action {
        case .moveCloser: return "arrow.up.circle.fill"
        case .moveFarther: return "arrow.down.circle.fill"
        case .moveLeft: return "arrow.left.circle.fill"
        case .moveRight: return "arrow.right.circle.fill"
        case .moveUp: return "arrow.up.to.line.circle.fill"
        case .moveDown: return "arrow.down.to.line.circle.fill"
        case .tiltDevice: return "iphone.gen3.radiowaves.left.and.right"
        case .slowDown: return "tortoise.fill"
        case .holdSteady: return "hand.raised.fill"
        case .scanComplete: return "checkmark.circle.fill"
        }
    }

    private func actionColor(_ action: GuidanceAction) -> Color {
        switch action {
        case .scanComplete: return .green
        case .holdSteady: return .blue
        case .slowDown: return .orange
        default: return .cyan
        }
    }
}

// MARK: - Sekundäre Anweisung

struct SecondaryGuidanceView: View {
    let instruction: GuidanceInstruction

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: compactIcon(instruction.action))
                .font(.caption)
                .foregroundStyle(compactColor(instruction.action))

            Text(shortMessage(instruction.action))
                .font(.caption2)
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.black.opacity(0.6))
        .clipShape(Capsule())
    }

    private func compactIcon(_ action: GuidanceAction) -> String {
        switch action {
        case .moveCloser: return "arrow.up"
        case .moveFarther: return "arrow.down"
        case .moveLeft: return "arrow.left"
        case .moveRight: return "arrow.right"
        case .moveUp: return "arrow.up"
        case .moveDown: return "arrow.down"
        case .tiltDevice: return "iphone.gen3"
        case .slowDown: return "tortoise"
        case .holdSteady: return "hand.raised"
        case .scanComplete: return "checkmark"
        }
    }

    private func compactColor(_ action: GuidanceAction) -> Color {
        switch action {
        case .scanComplete: return .green
        case .slowDown: return .orange
        default: return .cyan
        }
    }

    private func shortMessage(_ action: GuidanceAction) -> String {
        switch action {
        case .moveCloser: return "Näher"
        case .moveFarther: return "Weiter"
        case .moveLeft: return "Links"
        case .moveRight: return "Rechts"
        case .moveUp: return "Höher"
        case .moveDown: return "Tiefer"
        case .tiltDevice: return "Neigen"
        case .slowDown: return "Langsamer"
        case .holdSteady: return "Halten"
        case .scanComplete: return "Fertig"
        }
    }
}
