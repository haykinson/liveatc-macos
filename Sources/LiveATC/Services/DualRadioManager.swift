import Foundation
import Combine

public enum AudioMonitorMode: String, CaseIterable, Identifiable, Sendable {
    case comm1Only = "COM 1"
    case both = "BOTH"
    case comm2Only = "COM 2"
    
    public var id: String { rawValue }
}

@MainActor
public class DualRadioManager: ObservableObject {
    @Published public var comm1: AudioStreamPlayer
    @Published public var comm2: AudioStreamPlayer
    
    @Published public var activeChannel: RadioChannel = .comm1
    @Published public var monitorMode: AudioMonitorMode = .comm1Only {
        didSet {
            applyMonitorMode()
        }
    }
    
    @Published public var masterVolume: Float = 0.9 {
        didSet {
            updateEffectiveVolumes()
        }
    }
    
    @Published public var isMasterMuted: Bool = false {
        didSet {
            updateEffectiveVolumes()
        }
    }
    
    private var cancellables = Set<AnyCancellable>()
    
    public init() {
        self.comm1 = AudioStreamPlayer(channel: .comm1)
        self.comm2 = AudioStreamPlayer(channel: .comm2)
        
        // Setup initial panning: COM 1 slightly left (-0.5), COM 2 slightly right (+0.5) for natural stereo separation
        self.comm1.pan = -0.3
        self.comm2.pan = 0.3
        
        // Forward discrete state changes without high-frequency visualizer metering ticks
        for player in [comm1, comm2] {
            Publishers.MergeMany(
                player.$status.map { _ in () }.eraseToAnyPublisher(),
                player.$currentFeed.map { _ in () }.eraseToAnyPublisher(),
                player.$currentAirport.map { _ in () }.eraseToAnyPublisher(),
                player.$volume.map { _ in () }.eraseToAnyPublisher(),
                player.$isMuted.map { _ in () }.eraseToAnyPublisher(),
                player.$pan.map { _ in () }.eraseToAnyPublisher(),
                player.$streamMetadata.map { _ in () }.eraseToAnyPublisher(),
                player.$connectionRetries.map { _ in () }.eraseToAnyPublisher()
            )
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        }
        
        applyMonitorMode()
    }
    
    public var activePlayer: AudioStreamPlayer {
        switch activeChannel {
        case .comm1: return comm1
        case .comm2: return comm2
        }
    }
    
    public func play(feed: ATCFeed, airport: Airport? = nil, on channel: RadioChannel? = nil) {
        let targetChannel = channel ?? activeChannel
        self.activeChannel = targetChannel
        switch targetChannel {
        case .comm1:
            comm1.play(feed: feed, airport: airport)
            if monitorMode == .comm2Only {
                monitorMode = .both
            }
        case .comm2:
            comm2.play(feed: feed, airport: airport)
            if monitorMode == .comm1Only {
                monitorMode = .both
            }
        }
    }
    
    public func tune(feed: ATCFeed, airport: Airport? = nil, on channel: RadioChannel? = nil) {
        let targetChannel = channel ?? activeChannel
        switch targetChannel {
        case .comm1:
            comm1.tune(feed: feed, airport: airport)
        case .comm2:
            comm2.tune(feed: feed, airport: airport)
        }
    }
    
    public func swapChannels() {
        let c1Feed = comm1.currentFeed
        let c1Airport = comm1.currentAirport
        let c1Streaming = comm1.status.isStreaming
        
        let c2Feed = comm2.currentFeed
        let c2Airport = comm2.currentAirport
        let c2Streaming = comm2.status.isStreaming
        
        // Stop current audio playback
        comm1.stop()
        comm2.stop()
        
        // Transfer Channel 2 into COMM 1
        if let f2 = c2Feed {
            if c2Streaming {
                comm1.play(feed: f2, airport: c2Airport)
            } else {
                comm1.tune(feed: f2, airport: c2Airport)
            }
        } else {
            comm1.clear()
        }
        
        // Transfer Channel 1 into COMM 2
        if let f1 = c1Feed {
            if c1Streaming {
                comm2.play(feed: f1, airport: c1Airport)
            } else {
                comm2.tune(feed: f1, airport: c1Airport)
            }
        } else {
            comm2.clear()
        }
        
        // If monitoring only one channel, follow the audio to the swapped channel
        switch monitorMode {
        case .comm1Only:
            monitorMode = .comm2Only
        case .comm2Only:
            monitorMode = .comm1Only
        case .both:
            break
        }
        
        // Toggle the active control channel so the UI focuses on the swapped radio
        activeChannel = (activeChannel == .comm1) ? .comm2 : .comm1
    }
    
    public func stopAll() {
        comm1.stop()
        comm2.stop()
    }
    
    public func toggleActivePlayPause() {
        activePlayer.togglePlayPause()
    }
    
    private func applyMonitorMode() {
        switch monitorMode {
        case .comm1Only:
            comm1.isMuted = isMasterMuted
            comm2.isMuted = true
        case .comm2Only:
            comm1.isMuted = true
            comm2.isMuted = isMasterMuted
        case .both:
            comm1.isMuted = isMasterMuted
            comm2.isMuted = isMasterMuted
        }
    }
    
    private func updateEffectiveVolumes() {
        applyMonitorMode()
        if !isMasterMuted {
            comm1.volume = masterVolume
            comm2.volume = masterVolume
        }
    }
}
