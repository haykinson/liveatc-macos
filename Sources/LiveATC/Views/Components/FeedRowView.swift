import SwiftUI

public struct FeedRowView: View {
    public let feed: ATCFeed
    public let airport: Airport?
    @ObservedObject public var dualRadio: DualRadioManager
    @ObservedObject public var database: AirportDatabase
    
    public var body: some View {
        let isCom1Playing = dualRadio.comm1.currentFeed?.mount == feed.mount && dualRadio.comm1.status.isStreaming
        let isCom2Playing = dualRadio.comm2.currentFeed?.mount == feed.mount && dualRadio.comm2.status.isStreaming
        let isFav = database.isFavorite(feed: feed)
        
        HStack(spacing: 12) {
            // Type icon badge
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(typeColor.opacity(0.15))
                    .frame(width: 36, height: 36)
                
                Image(systemName: feed.type.iconName)
                    .font(.system(size: 15))
                    .foregroundStyle(typeColor)
            }
            
            // Feed Info
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(feed.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    
                    if feed.isCustom {
                        Text("CUSTOM")
                            .font(.system(size: 8, weight: .heavy))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.blue.opacity(0.15))
                            .foregroundStyle(.blue)
                            .clipShape(Capsule())
                    }
                }
                
                HStack(spacing: 8) {
                    Text(feed.type.rawValue)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    
                    if let freq = feed.frequency, !freq.isEmpty {
                        Text("•")
                            .foregroundStyle(.secondary)
                        Text(freq)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.primary)
                    }
                    
                    Text("•")
                        .foregroundStyle(.secondary)
                    Text(feed.mount)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            
            Spacer()
            
            // Channel Play Buttons
            HStack(spacing: 6) {
                // COM 1 button
                Button {
                    if isCom1Playing {
                        dualRadio.comm1.togglePlayPause()
                    } else {
                        dualRadio.play(feed: feed, airport: airport, on: .comm1)
                        database.recordRecent(feed: feed)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isCom1Playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 9))
                        Text("COM 1")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(isCom1Playing ? Color.green : Color.secondary.opacity(0.12))
                    .foregroundStyle(isCom1Playing ? Color.black : Color.primary)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                
                // COM 2 button
                Button {
                    if isCom2Playing {
                        dualRadio.comm2.togglePlayPause()
                    } else {
                        dualRadio.play(feed: feed, airport: airport, on: .comm2)
                        database.recordRecent(feed: feed)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isCom2Playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 9))
                        Text("COM 2")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(isCom2Playing ? Color.cyan : Color.secondary.opacity(0.12))
                    .foregroundStyle(isCom2Playing ? Color.black : Color.primary)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                
                // Star Favorite
                Button {
                    database.toggleFavorite(feed: feed)
                } label: {
                    Image(systemName: isFav ? "star.fill" : "star")
                        .font(.system(size: 13))
                        .foregroundStyle(isFav ? Color.yellow : Color.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill((isCom1Playing || isCom2Playing) ? Color.accentColor.opacity(0.08) : Color.clear)
        )
        .contextMenu {
            Button("Play on COM 1") {
                dualRadio.play(feed: feed, airport: airport, on: .comm1)
                database.recordRecent(feed: feed)
            }
            Button("Play on COM 2") {
                dualRadio.play(feed: feed, airport: airport, on: .comm2)
                database.recordRecent(feed: feed)
            }
            Divider()
            Button(isFav ? "Remove from Favorites" : "Add to Favorites") {
                database.toggleFavorite(feed: feed)
            }
            Menu("Assign to Preset") {
                ForEach(1...9, id: \.self) { num in
                    Button("Preset \(num) (⌘\(num))") {
                        database.setPreset(index: num, feed: feed)
                    }
                }
            }
            Divider()
            Button("Copy Stream URL") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(feed.streamUrl, forType: .string)
            }
        }
    }
    
    private var typeColor: Color {
        switch feed.type {
        case .tower: return .blue
        case .ground: return .orange
        case .approach, .departure: return .purple
        case .delivery: return .teal
        case .center: return .indigo
        case .atis: return .yellow
        case .general: return .gray
        }
    }
}
