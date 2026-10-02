import SwiftUI

public enum NavigationSection: String, CaseIterable, Identifiable {
    case allAirports = "All Airports"
    case favorites = "Favorites"
    case recents = "Recent Feeds"
    case dualComm = "Dual Radio Monitor"
    case recordings = "Recordings"
    case transcripts = "Live Transcripts"
    
    public var id: String { rawValue }
    
    public var iconName: String {
        switch self {
        case .allAirports: return "airplane"
        case .favorites: return "star.fill"
        case .recents: return "clock.fill"
        case .dualComm: return "slider.horizontal.2.square"
        case .recordings: return "recordingtape"
        case .transcripts: return "waveform.badge.magnifyingglass"
        }
    }
}

public struct ContentView: View {
    @ObservedObject public var dualRadio: DualRadioManager
    @ObservedObject public var database: AirportDatabase
    @ObservedObject public var recorder: StreamRecorder
    
    @State private var selectedSection: NavigationSection? = .allAirports
    @State private var selectedAirport: Airport?
    @State private var searchText: String = ""
    @State private var countryFilter: String = "All"
    @State private var isSearchingLiveATC: Bool = false
    
    public init(
        dualRadio: DualRadioManager = DualRadioManager(),
        database: AirportDatabase = AirportDatabase(),
        recorder: StreamRecorder = StreamRecorder()
    ) {
        self.dualRadio = dualRadio
        self.database = database
        self.recorder = recorder
    }
    
    public var body: some View {
        NavigationSplitView {
            sidebarContent
        } detail: {
            VStack(spacing: 0) {
                // Top Master Avionics Player Header
                PlayerHeaderView(
                    dualRadio: dualRadio,
                    recorder: recorder,
                    database: database
                )
                
                Divider()
                
                // Main Detail Stage
                detailContent
            }
        }
        .frame(minWidth: 920, minHeight: 620)
        .onAppear {
            SystemMediaManager.shared.setupRemoteCommands(dualRadio: dualRadio)
            if selectedAirport == nil {
                selectedAirport = database.airports.first(where: { $0.icao == "KHHR" }) ?? database.airports.first(where: { $0.icao == "KJFK" }) ?? database.airports.first
            }
        }
    }
    
    // MARK: - Sidebar
    private var sidebarContent: some View {
        List(selection: $selectedSection) {
            Section("Radio Channels") {
                // Quick Comm 1 item
                Button {
                    dualRadio.activeChannel = .comm1
                    selectedSection = .dualComm
                } label: {
                    HStack {
                        Circle().fill(dualRadio.comm1.status.isStreaming ? Color.green : Color.gray.opacity(0.4)).frame(width: 7, height: 7)
                        Text("COMM 1")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                        Spacer()
                        if let icao = dualRadio.comm1.currentAirport?.icao {
                            Text(icao)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
                
                // Quick Comm 2 item
                Button {
                    dualRadio.activeChannel = .comm2
                    selectedSection = .dualComm
                } label: {
                    HStack {
                        Circle().fill(dualRadio.comm2.status.isStreaming ? Color.cyan : Color.gray.opacity(0.4)).frame(width: 7, height: 7)
                        Text("COMM 2")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                        Spacer()
                        if let icao = dualRadio.comm2.currentAirport?.icao {
                            Text(icao)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
                
                NavigationLink(value: NavigationSection.dualComm) {
                    Label("Dual Radio Panel", systemImage: NavigationSection.dualComm.iconName)
                }
            }
            
            Section("Library") {
                NavigationLink(value: NavigationSection.allAirports) {
                    Label(NavigationSection.allAirports.rawValue, systemImage: NavigationSection.allAirports.iconName)
                }
                
                NavigationLink(value: NavigationSection.favorites) {
                    HStack {
                        Label(NavigationSection.favorites.rawValue, systemImage: NavigationSection.favorites.iconName)
                        Spacer()
                        Text("\(database.favoriteMountIds.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                
                NavigationLink(value: NavigationSection.recents) {
                    Label(NavigationSection.recents.rawValue, systemImage: NavigationSection.recents.iconName)
                }
            }
            
            Section("Tools") {
                NavigationLink(value: NavigationSection.recordings) {
                    HStack {
                        Label(NavigationSection.recordings.rawValue, systemImage: NavigationSection.recordings.iconName)
                        Spacer()
                        if !recorder.recordings.isEmpty {
                            Text("\(recorder.recordings.count)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                
                NavigationLink(value: NavigationSection.transcripts) {
                    HStack {
                        Label(NavigationSection.transcripts.rawValue, systemImage: NavigationSection.transcripts.iconName)
                        Spacer()
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .frame(minWidth: 200)
    }
    
    // MARK: - Detail
    @ViewBuilder
    private var detailContent: some View {
        switch selectedSection ?? .allAirports {
        case .allAirports:
            airportsBrowserView
        case .favorites:
            favoritesView
        case .recents:
            recentsView
        case .dualComm:
            DualCommPanelView(dualRadio: dualRadio, database: database)
        case .recordings:
            RecordingsListView(recorder: recorder)
        case .transcripts:
            TranscriptionInspectorView()
        }
    }
    
    // MARK: - Airports Browser
    private var airportsBrowserView: some View {
        HSplitView {
            // Left column: Airport list with search and country filter
            VStack(spacing: 0) {
                // Search bar
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search ICAO, Airport or City...", text: $searchText)
                        .textFieldStyle(.plain)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                
                // Country filter pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(["All", "USA", "Canada", "International"], id: \.self) { c in
                            Button {
                                countryFilter = c
                            } label: {
                                Text(c)
                                    .font(.system(size: 11, weight: countryFilter == c ? .bold : .medium))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(countryFilter == c ? Color.accentColor : Color.secondary.opacity(0.12))
                                    .foregroundStyle(countryFilter == c ? Color.white : Color.primary)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                }
                
                Divider()
                
                // Filtered airports list (fast path for unfiltered database)
                let filtered: [Airport] = {
                    if countryFilter == "All" && searchText.isEmpty {
                        return database.airports
                    }
                    let query = searchText.lowercased().trimmingCharacters(in: .whitespaces)
                    return database.airports.filter { airport in
                        if countryFilter != "All" && airport.country != countryFilter {
                            return false
                        }
                        if !query.isEmpty {
                            return airport.icao.lowercased().contains(query) ||
                                   airport.name.lowercased().contains(query) ||
                                   airport.city.lowercased().contains(query) ||
                                   airport.country.lowercased().contains(query)
                        }
                        return true
                    }
                }()
                
                let activeAirspaces: Set<String> = {
                    var set = Set<String>()
                    if dualRadio.comm1.status.isStreaming, let icao = dualRadio.comm1.currentAirport?.icao {
                        set.insert(icao)
                    }
                    if dualRadio.comm2.status.isStreaming, let icao = dualRadio.comm2.currentAirport?.icao {
                        set.insert(icao)
                    }
                    return set
                }()
                let syncingIcaos = database.syncingIcaos
                let selectedIcao = selectedAirport?.icao
                
                List(selection: $selectedAirport) {
                    // If search has no results or user enters a custom 3-4 letter ICAO, allow 1-click sync
                    if !searchText.isEmpty && filtered.isEmpty {
                        let cleanQuery = searchText.uppercased().trimmingCharacters(in: .whitespaces)
                        Section {
                            Button {
                                Task {
                                    isSearchingLiveATC = true
                                    _ = await database.syncFeedsFromLiveATC(for: cleanQuery)
                                    isSearchingLiveATC = false
                                    if let found = database.airports.first(where: { $0.icao == cleanQuery }) {
                                        selectedAirport = found
                                    }
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    if isSearchingLiveATC {
                                        ProgressView().controlSize(.small)
                                        Text("Querying LiveATC.net...")
                                            .font(.system(size: 12))
                                    } else {
                                        Image(systemName: "arrow.triangle.2.circlepath")
                                            .foregroundStyle(Color.accentColor)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("Search LiveATC for '\(cleanQuery)'")
                                                .font(.system(size: 12, weight: .bold))
                                                .foregroundStyle(Color.accentColor)
                                            Text("Query live volunteer streams for this code")
                                                .font(.system(size: 10))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                            .disabled(isSearchingLiveATC)
                        } header: {
                            Text("Network Search")
                        }
                    }
                    
                    Section {
                        ForEach(filtered, id: \.icao) { airport in
                            Button {
                                selectedAirport = airport
                            } label: {
                                AirportRowView(
                                    airport: airport,
                                    isSelected: selectedIcao == airport.icao,
                                    isAirspaceActive: activeAirspaces.contains(airport.icao),
                                    isSyncing: syncingIcaos.contains(airport.icao)
                                )
                                .equatable()
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .tag(airport)
                        }
                    } header: {
                        Text("\(filtered.count) Airports")
                    }
                }
                .listStyle(.inset)
            }
            .frame(minWidth: 280, maxWidth: 380)
            
            // Right column: Selected Airport Detail
            if let airport = selectedAirport {
                AirportDetailView(
                    airport: airport,
                    dualRadio: dualRadio,
                    database: database
                )
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "airplane.circle")
                        .font(.system(size: 48))
                        .foregroundStyle(.secondary)
                    Text("Select an Airport")
                        .font(.title3.weight(.medium))
                    Text("Choose an airport from the list to explore and play live frequencies.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
    
    // MARK: - Favorites View
    private var favoritesView: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Starred Airband Feeds")
                        .font(.headline)
                    Text("\(database.favoriteFeedsWithAirports.count) favorite feeds")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding()
            
            Divider()
            
            if database.favoriteFeedsWithAirports.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "star")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text("No Favorites Added")
                        .font(.title3.weight(.medium))
                    Text("Click the star next to any ATC frequency to pin it here for instant access.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(database.favoriteFeedsWithAirports, id: \.1.mount) { item in
                        FeedRowView(
                            feed: item.1,
                            airport: item.0,
                            dualRadio: dualRadio,
                            database: database
                        )
                    }
                }
            }
        }
    }
    
    // MARK: - Recents View
    private var recentsView: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recently Listened")
                        .font(.headline)
                    Text("History of your recent airband frequencies")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding()
            
            Divider()
            
            if database.recentFeeds.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "clock")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text("No Recent Feeds")
                        .font(.title3.weight(.medium))
                    Text("Streams you tune into will automatically appear here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(database.recentFeeds) { feed in
                        let apt = database.airportForFeed(feed: feed)
                        FeedRowView(
                            feed: feed,
                            airport: apt,
                            dualRadio: dualRadio,
                            database: database
                        )
                    }
                }
            }
        }
    }
}
