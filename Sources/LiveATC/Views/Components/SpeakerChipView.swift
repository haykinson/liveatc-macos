import SwiftUI

/// Small "who is talking" tag for a transcript line: orange for the controller,
/// blue for a pilot, gray when only the callsign is known.
struct SpeakerChipView: View {
    let entry: TranscriptEntry
    var fontSize: CGFloat = 10

    var body: some View {
        if let label = entry.speakerLabel {
            Text(label)
                .font(.system(size: fontSize, weight: .bold, design: .monospaced))
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(color.opacity(0.18))
                .foregroundStyle(color)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .help(help)
        }
    }

    private var color: Color {
        switch entry.speaker {
        case .controller: return .orange
        case .pilot: return .blue
        case nil: return .secondary
        }
    }

    private var help: String {
        switch entry.speaker {
        case .controller: return "Controller" + (entry.callsign.map { ", talking to \($0)" } ?? "")
        case .pilot: return "Pilot" + (entry.callsign.map { " of \($0)" } ?? "")
        case nil: return "Speaker not identified"
        }
    }
}
