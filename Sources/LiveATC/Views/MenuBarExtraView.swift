import SwiftUI
import AppKit

public struct MenuBarExtraView: View {
    @ObservedObject public var dualRadio: DualRadioManager
    @ObservedObject public var database: AirportDatabase
    
    public var body: some View {
        let player = dualRadio.activePlayer
        let feed = player.currentFeed
        let airport = player.currentAirport
        
        VStack(alignment: .leading, spacing: 10) {
            // Status Header
            HStack(spacing: 8) {
                Circle()
                    .fill(player.status == .playing ? Color.green : (player.status.isStreaming ? Color.orange : Color.gray))
                    .frame(width: 8, height: 8)
                
                VStack(alignment: .leading, spacing: 1) {
                    Text(feed != nil ? "\(airport?.icao ?? "ATC"): \(feed!.name)" : "LiveATC Radio")
                        .font(.system(size: 12, weight: .bold))
                        .lineLimit(1)
                    
                    Text(player.status.displayText)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                
                Spacer()
                
                Text(dualRadio.activeChannel.rawValue)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.15))
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            
            Divider()
            
            // Transport Controls
            HStack(spacing: 12) {
                Button {
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.status.isStreaming ? "pause.fill" : "play.fill")
                        .font(.system(size: 14))
                }
                .buttonStyle(.plain)
                .disabled(feed == nil)
                
                Button {
                    player.stop()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .disabled(feed == nil || player.status == .stopped)
                
                Slider(value: Binding(
                    get: { Double(player.volume) },
                    set: { player.volume = Float($0) }
                ), in: 0...1)
                .frame(width: 90)
                
                Text("\(Int(player.volume * 100))%")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            
            Divider()
            
            // Quick Favorites
            if !database.favoriteFeedsWithAirports.isEmpty {
                Text("FAVORITES")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                
                ForEach(database.favoriteFeedsWithAirports.prefix(6), id: \.1.mount) { item in
                    let apt = item.0
                    let fd = item.1
                    let isPlayingThis = player.currentFeed?.mount == fd.mount && player.status.isStreaming
                    
                    Button {
                        dualRadio.play(feed: fd, airport: apt)
                        database.recordRecent(feed: fd)
                    } label: {
                        HStack {
                            Text(apt.icao)
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                            Text(fd.name)
                                .font(.system(size: 11))
                                .lineLimit(1)
                            Spacer()
                            if isPlayingThis {
                                Image(systemName: "speaker.wave.2.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                }
                
                Divider()
            }
            
            // Bottom Action Links
            HStack {
                Button("Open Window") {
                    NSApp.activate(ignoringOtherApps: true)
                    for window in NSApp.windows {
                        window.makeKeyAndOrderFront(nil)
                    }
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
                
                Spacer()
                
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.red)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
        .frame(width: 250)
    }
}
