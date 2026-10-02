import Foundation
import Combine

@MainActor
public class AirportDatabase: ObservableObject {
    @Published public private(set) var airports: [Airport] = []
    public private(set) var airportsByIcao: [String: Airport] = [:]
    @Published public private(set) var favoriteMountIds: Set<String> = []
    @Published public private(set) var recentFeeds: [ATCFeed] = []
    @Published public var presets: [Int: ATCFeed] = [:] // 1...9
    
    // Probed feed statuses
    @Published public private(set) var feedStatuses: [String: Bool] = [:]
    
    // Ongoing LiveATC synchronizations
    @Published public var syncingIcaos: Set<String> = []
    @Published public private(set) var syncDates: [String: Date] = [:]
    public private(set) var userFocusedIcao: String? = nil
    
    private let scraper = LiveATCFeedScraper()
    private var queuedIcaos: [String] = []
    private var backgroundSyncTask: Task<Void, Never>?
    
    private let favoritesKey = "LiveATC_Favorites"
    private let recentsKey = "LiveATC_Recents"
    private let customAirportsKey = "LiveATC_CustomAirports"
    private let presetsKey = "LiveATC_Presets"
    private let syncedAirportsKey = "LiveATC_SyncedAirports"
    private let syncDatesKey = "LiveATC_AirportSyncDates"
    
    public init() {
        loadAirports()
        loadFavorites()
        loadRecents()
        loadPresets()
        loadSyncDates()
        startBackgroundSyncWorker()
    }
    
    private func loadAirports() {
        var baseAirports: [Airport] = []
        
        // Load bundled database
        if let url = Bundle.module.url(forResource: "airports_database", withExtension: "json") {
            do {
                let data = try Data(contentsOf: url)
                let decoder = JSONDecoder()
                baseAirports = try decoder.decode([Airport].self, from: data)
            } catch {
                print("Error reading bundled airports database: \(error)")
            }
        }
        
        // Merge verified LiveATC synced airports from UserDefaults (overriding default charts)
        if let syncedData = UserDefaults.standard.data(forKey: syncedAirportsKey),
           let syncedAirports = try? JSONDecoder().decode([Airport].self, from: syncedData) {
            for synced in syncedAirports {
                if let idx = baseAirports.firstIndex(where: { $0.icao == synced.icao }) {
                    var existing = baseAirports[idx]
                    existing.feeds = synced.feeds
                    if let metar = synced.metar {
                        existing.metar = metar
                    }
                    baseAirports[idx] = existing
                } else {
                    baseAirports.append(synced)
                }
            }
        }
        
        // Merge custom airports saved in UserDefaults
        if let customData = UserDefaults.standard.data(forKey: customAirportsKey),
           let customAirports = try? JSONDecoder().decode([Airport].self, from: customData) {
            for custom in customAirports {
                if let idx = baseAirports.firstIndex(where: { $0.icao == custom.icao }) {
                    // Merge feeds
                    var existing = baseAirports[idx]
                    for cf in custom.feeds {
                        if !existing.feeds.contains(where: { $0.mount == cf.mount }) {
                            existing.feeds.append(cf)
                        }
                    }
                    baseAirports[idx] = existing
                } else {
                    baseAirports.append(custom)
                }
            }
        }
        
        baseAirports.sort { $0.icao < $1.icao }
        self.airports = baseAirports
        self.airportsByIcao = Dictionary(uniqueKeysWithValues: baseAirports.map { ($0.icao, $0) })
    }
    
    public func addCustomFeed(icao: String, airportName: String, city: String, country: String, feedName: String, mount: String, type: FeedType, frequency: String?, streamUrl: String?) {
        let cleanIcao = icao.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMount = mount.trimmingCharacters(in: .whitespacesAndNewlines)
        
        let newFeed = ATCFeed(
            name: feedName.isEmpty ? "\(cleanIcao) \(type.rawValue)" : feedName,
            mount: cleanMount,
            type: type,
            frequency: frequency,
            streamUrl: streamUrl,
            isCustom: true
        )
        
        var customList = loadCustomAirportsFromDefaults()
        
        if let index = airports.firstIndex(where: { $0.icao == cleanIcao }) {
            var updated = airports[index]
            if !updated.feeds.contains(where: { $0.mount == cleanMount }) {
                updated.feeds.append(newFeed)
                airports[index] = updated
                airportsByIcao[cleanIcao] = updated
            }
        } else {
            let newAirport = Airport(
                icao: cleanIcao,
                name: airportName.isEmpty ? "\(cleanIcao) Airport" : airportName,
                city: city.isEmpty ? cleanIcao : city,
                country: country.isEmpty ? "Unknown" : country,
                feeds: [newFeed]
            )
            airports.append(newAirport)
            airports.sort { $0.icao < $1.icao }
            airportsByIcao[cleanIcao] = newAirport
        }
        
        // Save to custom airports
        if let idx = customList.firstIndex(where: { $0.icao == cleanIcao }) {
            var ex = customList[idx]
            if !ex.feeds.contains(where: { $0.mount == cleanMount }) {
                ex.feeds.append(newFeed)
                customList[idx] = ex
            }
        } else {
            let targetAirport = airports.first(where: { $0.icao == cleanIcao })!
            customList.append(targetAirport)
        }
        
        saveCustomAirportsToDefaults(customList)
    }
    
    // MARK: - Favorites
    public func isFavorite(feed: ATCFeed) -> Bool {
        favoriteMountIds.contains(feed.mount)
    }
    
    public func toggleFavorite(feed: ATCFeed) {
        if favoriteMountIds.contains(feed.mount) {
            favoriteMountIds.remove(feed.mount)
        } else {
            favoriteMountIds.insert(feed.mount)
        }
        saveFavorites()
    }
    
    private func saveFavorites() {
        let array = Array(favoriteMountIds)
        UserDefaults.standard.set(array, forKey: favoritesKey)
    }
    
    private func loadFavorites() {
        if let array = UserDefaults.standard.stringArray(forKey: favoritesKey) {
            self.favoriteMountIds = Set(array)
        } else {
            // Default favorites: JFK Tower, LAX Tower, SFO Tower
            self.favoriteMountIds = ["kjfk_twr", "klax_twr", "ksfo_twr"]
            saveFavorites()
        }
    }
    
    public var favoriteFeedsWithAirports: [(Airport, ATCFeed)] {
        var results: [(Airport, ATCFeed)] = []
        for airport in airports {
            for feed in airport.feeds {
                if favoriteMountIds.contains(feed.mount) {
                    results.append((airport, feed))
                }
            }
        }
        return results
    }
    
    // MARK: - Recents
    public func recordRecent(feed: ATCFeed) {
        recentFeeds.removeAll { $0.mount == feed.mount }
        recentFeeds.insert(feed, at: 0)
        if recentFeeds.count > 20 {
            recentFeeds = Array(recentFeeds.prefix(20))
        }
        saveRecents()
    }
    
    private func saveRecents() {
        if let data = try? JSONEncoder().encode(recentFeeds) {
            UserDefaults.standard.set(data, forKey: recentsKey)
        }
    }
    
    private func loadRecents() {
        if let data = UserDefaults.standard.data(forKey: recentsKey),
           let feeds = try? JSONDecoder().decode([ATCFeed].self, from: data) {
            self.recentFeeds = feeds
        }
    }
    
    // MARK: - Presets
    public func setPreset(index: Int, feed: ATCFeed) {
        guard index >= 1 && index <= 9 else { return }
        presets[index] = feed
        savePresets()
    }
    
    private func savePresets() {
        var dict: [String: ATCFeed] = [:]
        for (k, v) in presets {
            dict["\(k)"] = v
        }
        if let data = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(data, forKey: presetsKey)
        }
    }
    
    private func loadPresets() {
        if let data = UserDefaults.standard.data(forKey: presetsKey),
           let dict = try? JSONDecoder().decode([String: ATCFeed].self, from: data) {
            var loaded: [Int: ATCFeed] = [:]
            for (k, v) in dict {
                if let intK = Int(k) {
                    loaded[intK] = v
                }
            }
            self.presets = loaded
        }
    }
    
    // MARK: - Online Health Probe
    public func probeFeedStatus(feed: ATCFeed) async {
        guard let url = URL(string: feed.streamUrl) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 3.0
        request.setValue("LiveATC-macOS/1.0", forHTTPHeaderField: "User-Agent")
        
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse {
                let isUp = (http.statusCode == 200 || http.statusCode == 302)
                feedStatuses[feed.mount] = isUp
            }
        } catch {
            feedStatuses[feed.mount] = false
        }
    }
    
    // MARK: - Sync Tracking & Priority Queue Engine
    private func loadSyncDates() {
        if let dict = UserDefaults.standard.dictionary(forKey: syncDatesKey) {
            var loaded: [String: Date] = [:]
            for (key, val) in dict {
                if let date = val as? Date {
                    loaded[key] = date
                } else if let timestamp = val as? Double {
                    loaded[key] = Date(timeIntervalSince1970: timestamp)
                }
            }
            self.syncDates = loaded
        }
    }
    
    public func saveSyncDate(for icao: String) {
        let cleanIcao = icao.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        syncDates[cleanIcao] = Date()
        
        var dict: [String: Double] = [:]
        for (k, d) in syncDates {
            dict[k] = d.timeIntervalSince1970
        }
        UserDefaults.standard.set(dict, forKey: syncDatesKey)
    }
    
    public func lastSyncDate(for icao: String) -> Date? {
        let cleanIcao = icao.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return syncDates[cleanIcao]
    }
    
    public func needsSync(icao: String) -> Bool {
        guard let lastSync = lastSyncDate(for: icao) else {
            return true
        }
        // Resync if 7 days or more since last sync (7 days = 604,800 seconds)
        return Date().timeIntervalSince(lastSync) >= (7 * 86_400)
    }
    
    public func setUserFocusedAirport(icao: String) {
        let cleanIcao = icao.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard userFocusedIcao != cleanIcao else { return }
        userFocusedIcao = cleanIcao
        
        // Reorder asynchronously so clicking is instantaneous and never blocks the UI
        Task { [weak self] in
            self?.reorderSyncQueue()
        }
    }
    
    public func handleUserLandedOnAirport(icao: String) {
        let cleanIcao = icao.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        setUserFocusedAirport(icao: cleanIcao)
        
        if needsSync(icao: cleanIcao) && !syncingIcaos.contains(cleanIcao) {
            Task { [weak self] in
                _ = await self?.syncFeedsFromLiveATC(for: cleanIcao)
            }
        }
    }
    
    private func reorderSyncQueue() {
        guard let focusedIcao = userFocusedIcao,
              let focusedAirport = airportsByIcao[focusedIcao] else {
            return
        }
        
        // Fast O(N) precomputation of distances using dictionary lookups
        var distances: [String: Double] = [:]
        distances.reserveCapacity(queuedIcaos.count)
        for icao in queuedIcaos {
            if icao == focusedIcao {
                distances[icao] = 0.0
            } else if let ap = airportsByIcao[icao] {
                distances[icao] = AirportLocationHelper.distance(from: focusedAirport, to: ap)
            } else {
                distances[icao] = 100_000.0
            }
        }
        
        queuedIcaos.sort { (distances[$0] ?? 100_000.0) < (distances[$1] ?? 100_000.0) }
    }
    
    private func refreshSyncQueueIfNeeded() {
        let needingSync = airports.filter { needsSync(icao: $0.icao) }.map { $0.icao }
        var combined = queuedIcaos.filter { needsSync(icao: $0) }
        for icao in needingSync {
            if !combined.contains(icao) {
                combined.append(icao)
            }
        }
        queuedIcaos = combined
        reorderSyncQueue()
    }
    
    private func startBackgroundSyncWorker() {
        backgroundSyncTask?.cancel()
        backgroundSyncTask = Task { [weak self] in
            // Startup delay so UI finishes launching
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            
            while !Task.isCancelled {
                guard let self = self else { break }
                
                if self.queuedIcaos.isEmpty {
                    self.refreshSyncQueueIfNeeded()
                }
                
                if self.queuedIcaos.isEmpty {
                    // All airports are fresh (synced within last 7 days). Sleep 15 minutes before re-checking.
                    try? await Task.sleep(nanoseconds: 15 * 60 * 1_000_000_000)
                    continue
                }
                
                let nextIcao = self.queuedIcaos.removeFirst()
                
                if self.needsSync(icao: nextIcao) && !self.syncingIcaos.contains(nextIcao) {
                    _ = await self.syncFeedsFromLiveATC(for: nextIcao)
                    // Pacing: 5 seconds between requests to protect LiveATC resources & Cloudflare limit
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                } else {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
            }
        }
    }
    
    // MARK: - LiveATC Feed Synchronization
    public func syncFeedsFromLiveATC(for icao: String) async -> (success: Bool, message: String) {
        let cleanIcao = icao.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !syncingIcaos.contains(cleanIcao) else {
            return (false, "Sync already in progress")
        }
        
        syncingIcaos.insert(cleanIcao)
        defer { syncingIcaos.remove(cleanIcao) }
        
        do {
            let (scrapedFeeds, metar) = try await scraper.fetchFeeds(for: cleanIcao)
            if scrapedFeeds.isEmpty {
                saveSyncDate(for: cleanIcao)
                return (false, "No active streams found on LiveATC.net for \(cleanIcao)")
            }
            
            if let idx = airports.firstIndex(where: { $0.icao == cleanIcao }) {
                var updated = airports[idx]
                updated.feeds = scrapedFeeds
                if let metar = metar {
                    updated.metar = metar
                }
                airports[idx] = updated
                airportsByIcao[cleanIcao] = updated
                saveSyncedAirport(updated)
                saveSyncDate(for: cleanIcao)
                return (true, "Updated \(scrapedFeeds.count) feeds from LiveATC.net")
            } else {
                let newAirport = Airport(
                    icao: cleanIcao,
                    name: "\(cleanIcao) Airport",
                    city: cleanIcao,
                    country: "Unknown",
                    feeds: scrapedFeeds,
                    metar: metar
                )
                airports.append(newAirport)
                airports.sort { $0.icao < $1.icao }
                airportsByIcao[cleanIcao] = newAirport
                saveSyncedAirport(newAirport)
                saveSyncDate(for: cleanIcao)
                return (true, "Added \(cleanIcao) with \(scrapedFeeds.count) feeds from LiveATC.net")
            }
        } catch {
            return (false, "Sync error: \(error.localizedDescription)")
        }
    }
    
    // MARK: - Synced Airports Storage
    private func saveSyncedAirport(_ airport: Airport) {
        var list = loadSyncedAirports()
        list.removeAll { $0.icao == airport.icao }
        list.append(airport)
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: syncedAirportsKey)
        }
    }
    
    private func loadSyncedAirports() -> [Airport] {
        guard let data = UserDefaults.standard.data(forKey: syncedAirportsKey),
              let list = try? JSONDecoder().decode([Airport].self, from: data) else {
            return []
        }
        return list
    }
    
    // MARK: - Custom Airports Storage
    private func loadCustomAirportsFromDefaults() -> [Airport] {
        guard let data = UserDefaults.standard.data(forKey: customAirportsKey),
              let list = try? JSONDecoder().decode([Airport].self, from: data) else {
            return []
        }
        return list
    }
    
    private func saveCustomAirportsToDefaults(_ list: [Airport]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: customAirportsKey)
        }
    }
    
    public func airportForFeed(feed: ATCFeed) -> Airport? {
        airports.first(where: { $0.feeds.contains(where: { $0.mount == feed.mount }) })
    }
}
