import SwiftUI

public struct AirportDetailView: View {
    public let airport: Airport
    @ObservedObject public var dualRadio: DualRadioManager
    @ObservedObject public var database: AirportDatabase
    
    @State private var facilityFilter: FeedType? = nil
    @State private var syncMessage: String? = nil
    
    public init(
        airport: Airport,
        dualRadio: DualRadioManager,
        database: AirportDatabase
    ) {
        self.airport = airport
        self.dualRadio = dualRadio
        self.database = database
    }
    
    // Always use the latest live data from database with O(1) dictionary lookup
    private var currentAirport: Airport {
        database.airportsByIcao[airport.icao] ?? airport
    }
    
    private var isSyncing: Bool {
        database.syncingIcaos.contains(currentAirport.icao)
    }
    
    private var syncSubtitle: String? {
        if isSyncing {
            return "Syncing LiveATC..."
        }
        if let lastSync = database.lastSyncDate(for: currentAirport.icao) {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .short
            return "LiveATC: " + formatter.localizedString(for: lastSync, relativeTo: Date())
        }
        return nil
    }
    
    public var body: some View {
        VStack(spacing: 0) {
            // Header Banner
            HStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.accentColor.opacity(0.15))
                        .frame(width: 70, height: 50)
                    
                    Text(currentAirport.icao)
                        .font(.system(size: 20, weight: .heavy, design: .monospaced))
                        .foregroundStyle(Color.accentColor)
                }
                
                VStack(alignment: .leading, spacing: 3) {
                    Text(currentAirport.name)
                        .font(.title3.weight(.bold))
                    
                    HStack(spacing: 8) {
                        Label(currentAirport.city, systemImage: "mappin.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        
                        Text("•")
                            .foregroundStyle(.secondary)
                        
                        Text(currentAirport.country)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        
                        if let syncSub = syncSubtitle {
                            Text("•")
                                .foregroundStyle(.secondary)
                            
                            HStack(spacing: 4) {
                                if isSyncing {
                                    ProgressView()
                                        .controlSize(.mini)
                                } else {
                                    Image(systemName: "checkmark.seal.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.green)
                                }
                                Text(syncSub)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(isSyncing ? Color.accentColor : .secondary)
                            }
                        }
                    }
                }
                
                Spacer()
                
                HStack(spacing: 8) {
                    // Sync Feeds Button
                    Button {
                        Task {
                            let result = await database.syncFeedsFromLiveATC(for: currentAirport.icao)
                            syncMessage = result.message
                            try? await Task.sleep(nanoseconds: 4_000_000_000)
                            if syncMessage == result.message {
                                syncMessage = nil
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if isSyncing {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Syncing...")
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                Text("Sync LiveATC")
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isSyncing)
                    .help("Fetch the real-time active volunteer feeds and METAR directly from LiveATC.net")
                    

                    // Primary Quick Play
                    if let firstFeed = currentAirport.feeds.first {
                        Button {
                            dualRadio.play(feed: firstFeed, airport: currentAirport, on: .comm1)
                            database.recordRecent(feed: firstFeed)
                        } label: {
                            Label("Play Primary", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding()
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
            
            // METAR Weather Banner if available
            if let metar = currentAirport.metar, !metar.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "cloud.sun.fill")
                        .foregroundStyle(Color.cyan)
                    Text("METAR:")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text(metar)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Color.cyan.opacity(0.08))
                .overlay(
                    Rectangle()
                        .frame(height: 1)
                        .foregroundStyle(Color.cyan.opacity(0.2)),
                    alignment: .bottom
                )
            }
            
            // Sync status toast
            if let msg = syncMessage {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(Color.accentColor)
                    Text(msg)
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    Button {
                        syncMessage = nil
                    } label: {
                        Image(systemName: "xmark.circle")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.1))
                .transition(.opacity)
            }
            
            Divider()
            
            // Facility Filters
            HStack(spacing: 8) {
                filterPill(title: "All Feeds (\(currentAirport.feeds.count))", type: nil)
                
                let types = Array(Set(currentAirport.feeds.map { $0.type })).sorted { $0.rawValue < $1.rawValue }
                ForEach(types, id: \.self) { t in
                    filterPill(title: t.rawValue, type: t)
                }
                
                Spacer()
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(Color(nsColor: .windowBackgroundColor))
            
            Divider()
            
            // Feeds List
            let displayedFeeds = currentAirport.feeds.filter { feed in
                if let filter = facilityFilter {
                    return feed.type == filter
                }
                return true
            }
            
            if displayedFeeds.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "antenna.radiowaves.left.and.right.slash")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text("No feeds found for this airport")
                        .font(.headline)
                    Text("Click 'Sync LiveATC' above to query live streams from LiveATC.net")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button {
                        Task {
                            let result = await database.syncFeedsFromLiveATC(for: currentAirport.icao)
                            syncMessage = result.message
                        }
                    } label: {
                        Label("Sync Feeds from LiveATC", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
                    Spacer()
                }
            } else {
                List {
                    ForEach(displayedFeeds) { feed in
                        FeedRowView(
                            feed: feed,
                            airport: currentAirport,
                            dualRadio: dualRadio,
                            database: database
                        )
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .task(id: currentAirport.icao) {
            database.handleUserLandedOnAirport(icao: currentAirport.icao)
        }
    }
    
    @ViewBuilder
    private func filterPill(title: String, type: FeedType?) -> some View {
        let isSelected = facilityFilter == type
        Button {
            facilityFilter = type
        } label: {
            Text(title)
                .font(.system(size: 11, weight: isSelected ? .bold : .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.12))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
