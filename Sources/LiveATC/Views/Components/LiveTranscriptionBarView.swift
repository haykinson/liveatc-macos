import SwiftUI
import AppKit

public struct LiveTranscriptionBarView: View {
    @ObservedObject public var dualRadio: DualRadioManager
    @ObservedObject private var transcription = TranscriptionService.shared
    public var onExpand: () -> Void
    
    @State private var copied: Bool = false
    
    public init(
        dualRadio: DualRadioManager,
        onExpand: @escaping () -> Void
    ) {
        self.dualRadio = dualRadio
        self.onExpand = onExpand
    }
    
    private var activeEntry: TranscriptEntry? {
        // Priority to currently transmitting channel or active channel
        if dualRadio.activeChannel == .comm1 {
            return transcription.latestEntryComm1 ?? transcription.recentEntries.first
        } else {
            return transcription.latestEntryComm2 ?? transcription.recentEntries.first
        }
    }
    
    public var body: some View {
        HStack(spacing: 10) {
            // Live / State Badge
            HStack(spacing: 5) {
                if transcription.isTranscribing {
                    ProgressView()
                        .controlSize(.mini)
                    Text("DECODING")
                        .font(.system(size: 9, weight: .black, design: .monospaced))
                        .foregroundStyle(.orange)
                } else if case .downloading(let p) = transcription.state {
                    ProgressView(value: p)
                        .progressViewStyle(.linear)
                        .frame(width: 40)
                    Text(String(format: "DL %.0f%%", p * 100))
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(.yellow)
                } else {
                    Circle()
                        .fill(transcription.isEnabled ? Color.green : Color.gray)
                        .frame(width: 6, height: 6)
                    Text("LIVE ATC")
                        .font(.system(size: 9, weight: .black, design: .monospaced))
                        .foregroundStyle(transcription.isEnabled ? .green : .secondary)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 5))
            
            // Latest Transcript Snippet
            if let entry = activeEntry {
                HStack(spacing: 6) {
                    // Channel Tag
                    Text(entry.channel.rawValue)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(entry.channel == .comm1 ? Color.green.opacity(0.2) : Color.cyan.opacity(0.2))
                        .foregroundStyle(entry.channel == .comm1 ? Color.green : Color.cyan)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    
                    if let icao = entry.icao {
                        Text(icao)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    
                    Text(entry.text)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(.primary)
                }
            } else {
                Text(transcription.isEnabled ? "Monitoring airband audio for transmissions..." : "Transcription is currently turned off.")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            
            Spacer()
            
            // Action Buttons
            HStack(spacing: 6) {
                if let entry = activeEntry {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(entry.text, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copied = false
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(copied ? .green : .secondary)
                            .frame(width: 22, height: 22)
                            .background(Color(nsColor: .controlBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                    .help("Copy current transcript to clipboard")
                }
                
                Button {
                    onExpand()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "text.bubble.fill")
                            .font(.system(size: 10))
                        Text("Scrollback")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                        if !transcription.recentEntries.isEmpty {
                            Text("\(transcription.recentEntries.count)")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.3))
                                .clipShape(Capsule())
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.2), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Open full transcription history scrollback")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.12), lineWidth: 1))
    }
}
