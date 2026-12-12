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
    /// Controller or pilot, when SpeakerLabeler is confident enough.
    public var speaker: SpeakerRole?
    /// Callsign heard in the transmission: the aircraft addressed (controller) or speaking (pilot).
    public var callsign: String?
    /// The transmission's audio was saved (TransmissionAudioStore) and can be replayed.
    public var hasAudio: Bool
    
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
        isStreaming: Bool = false,
        speaker: SpeakerRole? = nil,
        callsign: String? = nil,
        hasAudio: Bool = false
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
        self.speaker = speaker
        self.callsign = callsign
        self.hasAudio = hasAudio
    }
    
    /// Short label for who is talking: "ATC", "ATC → JetBlue 162", "JetBlue 162", "Pilot".
    public var speakerLabel: String? {
        switch speaker {
        case .controller: return callsign.map { "ATC → \($0)" } ?? "ATC"
        case .pilot: return callsign ?? "Pilot"
        case nil: return callsign
        }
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
