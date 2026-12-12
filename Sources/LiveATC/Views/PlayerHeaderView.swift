import SwiftUI

public struct PlayerHeaderView: View {
    @ObservedObject public var dualRadio: DualRadioManager
    @ObservedObject public var recorder: StreamRecorder
    @ObservedObject public var database: AirportDatabase
    
    @State private var showTranscriptionInspector: Bool = false
    
    public var body: some View {
        let player = dualRadio.activePlayer
        let feed = player.currentFeed
        let airport = player.currentAirport
        let isRecordingCurrent = recorder.isRecording && recorder.currentFeed?.mount == feed?.mount
        
        VStack(spacing: 12) {
            // Top Row: Active Channel Selector & Master Avionics Controls
            HStack(spacing: 24) {
                // Radio Channel Selector
                HStack(spacing: 8) {
                    Text("ACTIVE RADIO:")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundStyle(.secondary)
                    
                    HStack(spacing: 2) {
                        ForEach(RadioChannel.allCases) { channel in
                            let isSelected = dualRadio.activeChannel == channel
                            Button {
                                dualRadio.activeChannel = channel
                            } label: {
                                Text(channel.rawValue)
                                    .font(.system(size: 11, weight: isSelected ? .bold : .medium, design: .monospaced))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(isSelected ? (channel == .comm1 ? Color.green.opacity(0.85) : Color.cyan.opacity(0.85)) : Color.clear)
                                    .foregroundStyle(isSelected ? Color.black : Color.primary)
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
                                    .padding(.vertical, 4)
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
                
                // Swap Channels Button
                Button {
                    dualRadio.swapChannels()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: 10, weight: .bold))
                        Text("Swap")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .help("Swap COMM 1 and COMM 2 feeds")
                
                Spacer()
                
                // Status Pill
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor(player.status))
                        .frame(width: 8, height: 8)
                        .shadow(color: statusColor(player.status), radius: 3)
                    
                    Text(player.status.displayText)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(statusColor(player.status))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(statusColor(player.status).opacity(0.3), lineWidth: 1))
            }
            
            Divider()
            
            // Bottom Row: Current Station Details & Controls
            HStack(spacing: 16) {
                // Airport & Feed Info
                if let feed = feed {
                    HStack(spacing: 12) {
                        // ICAO Badge
                        ZStack {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.accentColor.opacity(0.2))
                                .frame(width: 56, height: 44)
                            
                            Text(airport?.icao ?? "ATC")
                                .font(.system(size: 16, weight: .heavy, design: .monospaced))
                                .foregroundStyle(Color.accentColor)
                        }
                        
                        VStack(alignment: .leading, spacing: 2) {
                            Text(feed.name)
                                .font(.system(size: 15, weight: .bold))
                                .lineLimit(1)
                            
                            let subtitle: String = {
                                if let aptName = airport?.name, let city = airport?.city, !city.isEmpty {
                                    return "\(aptName) • \(city)"
                                }
                                return airport?.name ?? "Live ATC Feed"
                            }()
                            Text(subtitle)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .frame(minWidth: 240, maxWidth: 320, alignment: .leading)
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: "radio")
                            .font(.system(size: 24))
                            .foregroundStyle(.secondary)
                        
                        VStack(alignment: .leading, spacing: 2) {
                            Text("No Active Stream")
                                .font(.system(size: 14, weight: .semibold))
                            Text("Select an airport feed below to begin listening")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(minWidth: 240, maxWidth: 320, alignment: .leading)
                }
                
                // Frequency LCD Display & Audio Visualizer Meter
                ActivePlayerVisualizerSection(
                    player: player,
                    channel: dualRadio.activeChannel
                )
                
                Spacer()
                
                // Audio Transport Controls
                HStack(spacing: 12) {
                    // Record Button
                    Button {
                        if isRecordingCurrent {
                            recorder.stopRecording()
                        } else if let feed = feed {
                            recorder.startRecording(feed: feed, airport: airport)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(isRecordingCurrent ? Color.red : Color.gray)
                                .frame(width: 8, height: 8)
                                .shadow(color: isRecordingCurrent ? .red : .clear, radius: 4)
                            
                            Text(isRecordingCurrent ? formatDuration(recorder.currentDuration) : "REC")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .frame(minWidth: 32)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(isRecordingCurrent ? Color.red.opacity(0.15) : Color(nsColor: .controlBackgroundColor))
                        .foregroundStyle(isRecordingCurrent ? Color.red : Color.primary)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isRecordingCurrent ? Color.red.opacity(0.5) : Color.gray.opacity(0.3), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(feed == nil)
                    .help(isRecordingCurrent ? "Stop Recording" : "Record Live Transmission to MP3")
                    
                    // Play / Pause Button
                    Button {
                        player.togglePlayPause()
                    } label: {
                        Image(systemName: player.status.isStreaming ? "pause.fill" : "play.fill")
                            .font(.system(size: 16))
                            .frame(width: 32, height: 32)
                            .background(Color.accentColor)
                            .foregroundStyle(.white)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(feed == nil)
                    
                    // Stop Button
                    Button {
                        player.stop()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 12))
                            .frame(width: 28, height: 28)
                            .background(Color.secondary.opacity(0.15))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(feed == nil || player.status == .stopped)
                    
                    // Mute & Volume
                    HStack(spacing: 6) {
                        Button {
                            player.isMuted.toggle()
                        } label: {
                            Image(systemName: player.isMuted ? "speaker.slash.fill" : (player.volume > 0.5 ? "speaker.wave.3.fill" : "speaker.wave.1.fill"))
                                .font(.system(size: 12))
                                .frame(width: 20)
                        }
                        .buttonStyle(.plain)
                        
                        Slider(value: Binding(
                            get: { Double(player.volume) },
                            set: { player.volume = Float($0) }
                        ), in: 0...1)
                        .frame(width: 75)
                    }
                }
            }
            
            // Sub-radio Real-time Transcription Bar
            Divider()
            LiveTranscriptionBarView(dualRadio: dualRadio) {
                showTranscriptionInspector = true
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showTranscriptionInspector) {
            TranscriptionInspectorView()
        }
    }
    
    private func statusColor(_ status: StreamStatus) -> Color {
        switch status {
        case .stopped: return .gray
        case .connecting: return .yellow
        case .buffering: return .orange
        case .reconnecting: return .orange
        case .playing: return .green
        case .error: return .red
        }
    }
    
    private func formatDuration(_ duration: TimeInterval) -> String {
        let mins = Int(duration) / 60
        let secs = Int(duration) % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

private struct ActivePlayerVisualizerSection: View {
    @ObservedObject var player: AudioStreamPlayer
    let channel: RadioChannel
    
    var body: some View {
        HStack(spacing: 16) {
            FrequencyDisplayView(
                frequency: player.currentFeed?.frequency ?? (player.currentFeed != nil ? "AIRBAND" : "---.---"),
                label: channel.shortLabel,
                isTransmitting: player.isTransmitting,
                isLive: player.status == .playing
            )
            
            AudioVisualizerView(
                level: player.audioLevel,
                isTransmitting: player.isTransmitting,
                barCount: 18,
                accentColor: channel == .comm1 ? .green : .cyan
            )
            .frame(width: 130)
        }
    }
}
