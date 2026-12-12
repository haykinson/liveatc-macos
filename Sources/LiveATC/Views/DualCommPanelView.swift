import SwiftUI

public struct DualCommPanelView: View {
    @ObservedObject public var dualRadio: DualRadioManager
    @ObservedObject public var database: AirportDatabase
    
    public var body: some View {
        VStack(spacing: 16) {
            // Audio Panel Top Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("AVIONICS AUDIO CONTROL PANEL")
                        .font(.system(size: 11, weight: .black, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text("Dual Airband Transceiver Monitoring (COMM 1 & COMM 2)")
                        .font(.system(size: 13, weight: .semibold))
                }
                
                Spacer()
                
                // Monitor Mode
                HStack(spacing: 8) {
                    Text("MONITOR:")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundStyle(.secondary)
                    
                    HStack(spacing: 2) {
                        ForEach(AudioMonitorMode.allCases) { mode in
                            let isSelected = dualRadio.monitorMode == mode
                            Button {
                                dualRadio.monitorMode = mode
                            } label: {
                                Text(mode.rawValue)
                                    .font(.system(size: 11, weight: isSelected ? .bold : .medium, design: .monospaced))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(isSelected ? Color.accentColor : Color.clear)
                                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.2), lineWidth: 1))
                }
                
                Button {
                    dualRadio.swapChannels()
                } label: {
                    Label("Swap COMMs", systemImage: "arrow.left.arrow.right")
                }
                .buttonStyle(.bordered)
            }
            .padding()
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            
            // Side-by-side COMM 1 and COMM 2 Panels
            HStack(spacing: 16) {
                commBox(player: dualRadio.comm1, channel: .comm1, accent: .green)
                commBox(player: dualRadio.comm2, channel: .comm2, accent: .cyan)
            }
            
            Spacer()
        }
        .padding()
    }
    
    @ViewBuilder
    private func commBox(player: AudioStreamPlayer, channel: RadioChannel, accent: Color) -> some View {
        let isCurrentActive = dualRadio.activeChannel == channel
        let feed = player.currentFeed
        let airport = player.currentAirport
        
        VStack(alignment: .leading, spacing: 14) {
            // Channel Header
            HStack {
                Text(channel.rawValue)
                    .font(.system(size: 14, weight: .black, design: .monospaced))
                    .foregroundStyle(accent)
                
                if isCurrentActive {
                    Text("TRANSMIT / CONTROL ACTIVE")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.2))
                        .foregroundStyle(accent)
                        .clipShape(Capsule())
                }
                
                Spacer()
                
                Button {
                    dualRadio.activeChannel = channel
                } label: {
                    Text(isCurrentActive ? "Active" : "Select")
                        .font(.system(size: 11, weight: .bold))
                }
                .buttonStyle(.bordered)
                .disabled(isCurrentActive)
            }
            
            Divider()
            
            // Frequency & Station Details
            if let feed = feed {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(accent.opacity(0.15))
                                .frame(width: 50, height: 32)
                            Text(airport?.icao ?? "ATC")
                                .font(.system(size: 14, weight: .bold, design: .monospaced))
                                .foregroundStyle(accent)
                        }
                        
                        VStack(alignment: .leading, spacing: 2) {
                            Text(feed.name)
                                .font(.system(size: 14, weight: .bold))
                            Text(airport?.name ?? "")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        
                        Spacer()
                        
                        CommStationFrequencyView(
                            frequency: feed.frequency ?? "AIRBAND",
                            label: channel.shortLabel,
                            player: player
                        )
                    }
                    
                    // Audio Meter
                    CommStationMeterView(
                        player: player,
                        accent: accent
                    )
                    
                    // Live Transcription Row
                    CommTranscriptionRow(
                        channel: channel,
                        accent: accent
                    )
                }
            } else {
                VStack(spacing: 8) {
                    Text("No feed tuned to \(channel.rawValue)")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("Assign a feed to this channel from the airport list")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary.opacity(0.7))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 90)
            }
            
            Divider()
            
            // Channel Controls (Volume & Stereo Pan)
            VStack(spacing: 12) {
                // Volume
                HStack {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                    Text("VOL")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.secondary)
                    
                    Slider(value: Binding(
                        get: { Double(player.volume) },
                        set: { player.volume = Float($0) }
                    ), in: 0...1)
                    
                    Text("\(Int(player.volume * 100))%")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 32)
                }
                
                // Stereo Pan
                HStack {
                    Text("L")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.secondary)
                    
                    Text("PAN")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.secondary)
                    
                    Slider(value: Binding(
                        get: { Double(player.pan) },
                        set: { player.pan = Float($0) }
                    ), in: -1...1)
                    
                    Text("R")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.secondary)
                    
                    Button("Center") {
                        player.pan = 0.0
                    }
                    .font(.system(size: 9))
                    .buttonStyle(.borderless)
                }
                
                // Transport Buttons
                HStack(spacing: 12) {
                    Button {
                        player.togglePlayPause()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: player.status.isStreaming ? "pause.fill" : "play.fill")
                            Text(player.status.isStreaming ? "Pause" : "Play")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .disabled(feed == nil)
                    
                    Button {
                        player.stop()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "stop.fill")
                            Text("Stop")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(feed == nil || player.status == .stopped)
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(isCurrentActive ? accent.opacity(0.6) : Color.gray.opacity(0.3), lineWidth: isCurrentActive ? 2 : 1)
                )
        )
    }
}

private struct CommStationFrequencyView: View {
    let frequency: String
    let label: String
    @ObservedObject var player: AudioStreamPlayer
    
    var body: some View {
        FrequencyDisplayView(
            frequency: frequency,
            label: label,
            isTransmitting: player.isTransmitting,
            isLive: player.status == .playing
        )
    }
}

private struct CommStationMeterView: View {
    @ObservedObject var player: AudioStreamPlayer
    let accent: Color
    
    var body: some View {
        HStack {
            Text("RX SIGNAL:")
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
            
            AudioVisualizerView(
                level: player.audioLevel,
                isTransmitting: player.isTransmitting,
                barCount: 24,
                accentColor: accent
            )
            .frame(maxWidth: .infinity)
        }
    }
}

private struct CommTranscriptionRow: View {
    let channel: RadioChannel
    let accent: Color
    @ObservedObject private var transcription = TranscriptionService.shared
    @State private var copied: Bool = false
    
    private var entry: TranscriptEntry? {
        channel == .comm1 ? transcription.latestEntryComm1 : transcription.latestEntryComm2
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                HStack(spacing: 4) {
                    Image(systemName: "quote.bubble.fill")
                        .font(.system(size: 9))
                    Text(entry?.isStreaming == true ? "LIVE STREAMING (RX)" : "LIVE TRANSCRIPT (RX)")
                        .font(.system(size: 9, weight: .black, design: .monospaced))
                }
                .foregroundStyle(entry?.isStreaming == true ? Color.green : accent)
                
                Spacer()
                
                if let entry = entry {
                    if entry.isStreaming {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 5, height: 5)
                            Text("LIVE")
                                .font(.system(size: 8, weight: .black, design: .monospaced))
                                .foregroundStyle(.red)
                        }
                    } else {
                        Text(entry.formattedTime)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(entry.text, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                            copied = false
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9))
                            .foregroundStyle(copied ? .green : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Copy transcript")
                }
            }
            
            if let entry = entry {
                SpeakerChipView(entry: entry, fontSize: 9)
                Text(entry.text + (entry.isStreaming ? " ▋" : ""))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(entry.isStreaming ? .head : .tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(transcription.isEnabled ? "Waiting for speech transmission on \(channel.rawValue)..." : "Transcription disabled")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(accent.opacity(0.2), lineWidth: 1))
    }
}

