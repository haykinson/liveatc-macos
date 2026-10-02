import Foundation

public struct TranscriptEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let channel: RadioChannel
    public let icao: String?
    public let airportName: String?
    public let feedName: String
    public let frequency: String?
    public let text: String
    public let duration: TimeInterval
    public let isStreaming: Bool
    
    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        channel: RadioChannel,
        icao: String? = nil,
        airportName: String? = nil,
        feedName: String,
        frequency: String? = nil,
        text: String,
        duration: TimeInterval = 0,
        isStreaming: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.channel = channel
        self.icao = icao
        self.airportName = airportName
        self.feedName = feedName
        self.frequency = frequency
        self.text = text
        self.duration = duration
        self.isStreaming = isStreaming
    }
    
    public var formattedTime: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: timestamp)
    }
    
    public var formattedDuration: String {
        return String(format: "%.1fs", duration)
    }
}
