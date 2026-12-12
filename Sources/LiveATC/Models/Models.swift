import Foundation

public enum FeedType: String, Codable, CaseIterable, Sendable {
    case tower = "Tower"
    case ground = "Ground"
    case approach = "Approach"
    case departure = "Departure"
    case delivery = "Delivery"
    case center = "Center"
    case atis = "ATIS"
    case general = "General"
    
    public var iconName: String {
        switch self {
        case .tower: return "antenna.radiowaves.left.and.right"
        case .ground: return "airplane.departure"
        case .approach: return "arrow.down.right.and.arrow.up.left"
        case .departure: return "arrow.up.right"
        case .delivery: return "doc.text.fill"
        case .center: return "globe.americas.fill"
        case .atis: return "info.circle.fill"
        case .general: return "waveform"
        }
    }
}

public struct ATCFeed: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var mount: String
    public var type: FeedType
    public var frequency: String?
    public var streamUrl: String
    public var isCustom: Bool
    
    public init(
        id: String? = nil,
        name: String,
        mount: String,
        type: FeedType = .general,
        frequency: String? = nil,
        streamUrl: String? = nil,
        isCustom: Bool = false
    ) {
        let actualMount = mount.trimmingCharacters(in: .whitespacesAndNewlines)
        self.mount = actualMount
        self.id = id ?? actualMount
        self.name = name
        self.type = type
        self.frequency = frequency
        self.streamUrl = streamUrl ?? "https://d.liveatc.net/\(actualMount)"
        self.isCustom = isCustom
    }
    
    enum CodingKeys: String, CodingKey {
        case id, name, mount, type, frequency, streamUrl, isCustom
    }
    
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let mountVal = try container.decode(String.self, forKey: .mount)
        self.mount = mountVal
        self.id = try container.decodeIfPresent(String.self, forKey: .id) ?? mountVal
        self.name = try container.decode(String.self, forKey: .name)
        
        if let typeStr = try container.decodeIfPresent(String.self, forKey: .type) {
            self.type = FeedType(rawValue: typeStr) ?? .general
        } else {
            self.type = .general
        }
        
        self.frequency = try container.decodeIfPresent(String.self, forKey: .frequency)
        if let explicitUrl = try container.decodeIfPresent(String.self, forKey: .streamUrl), !explicitUrl.isEmpty {
            self.streamUrl = explicitUrl
        } else {
            self.streamUrl = "https://d.liveatc.net/\(mountVal)"
        }
        self.isCustom = try container.decodeIfPresent(Bool.self, forKey: .isCustom) ?? false
    }
}

public struct Airport: Identifiable, Codable, Hashable, Sendable {
    public var id: String { icao }
    public var icao: String
    public var name: String
    public var city: String
    public var country: String
    public var feeds: [ATCFeed]
    public var metar: String?
    
    public init(
        icao: String,
        name: String,
        city: String,
        country: String,
        feeds: [ATCFeed] = [],
        metar: String? = nil
    ) {
        self.icao = icao.uppercased()
        self.name = name
        self.city = city
        self.country = country
        self.feeds = feeds
        self.metar = metar
    }
}

public enum StreamStatus: Equatable, Sendable {
    case stopped
    case connecting
    case buffering
    case playing
    case reconnecting(String)
    case error(String)
    
    public var displayText: String {
        switch self {
        case .stopped: return "STOPPED"
        case .connecting: return "CONNECTING..."
        case .buffering: return "BUFFERING..."
        case .playing: return "LIVE"
        case .reconnecting(let why): return "\(why.uppercased())… RETRYING"
        case .error(let msg): return "ERR: \(msg)"
        }
    }
    
    public var isStreaming: Bool {
        switch self {
        case .connecting, .buffering, .playing, .reconnecting: return true
        default: return false
        }
    }
}

public enum RadioChannel: String, CaseIterable, Identifiable, Codable, Sendable {
    case comm1 = "COMM 1"
    case comm2 = "COMM 2"
    
    public var id: String { rawValue }
    
    public var shortLabel: String {
        switch self {
        case .comm1: return "COM 1"
        case .comm2: return "COM 2"
        }
    }
}

public struct RecordingItem: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let title: String
    public let icao: String
    public let date: Date
    public let duration: TimeInterval
    public let fileURL: URL
    public let fileSize: Int64
    
    public init(
        id: UUID = UUID(),
        title: String,
        icao: String,
        date: Date = Date(),
        duration: TimeInterval,
        fileURL: URL,
        fileSize: Int64
    ) {
        self.id = id
        self.title = title
        self.icao = icao
        self.date = date
        self.duration = duration
        self.fileURL = fileURL
        self.fileSize = fileSize
    }
    
    public var formattedDuration: String {
        let mins = Int(duration) / 60
        let secs = Int(duration) % 60
        return String(format: "%02d:%02d", mins, secs)
    }
    
    public var formattedFileSize: String {
        let kb = Double(fileSize) / 1024.0
        if kb < 1024 {
            return String(format: "%.1f KB", kb)
        }
        let mb = kb / 1024.0
        return String(format: "%.2f MB", mb)
    }
}
