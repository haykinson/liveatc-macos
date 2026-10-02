import Foundation
import MediaPlayer

@MainActor
public class SystemMediaManager {
    public static let shared = SystemMediaManager()
    
    private init() {}
    
    public func setupRemoteCommands(dualRadio: DualRadioManager) {
        let commandCenter = MPRemoteCommandCenter.shared()
        
        commandCenter.playCommand.isEnabled = true
        commandCenter.playCommand.addTarget { _ in
            Task { @MainActor in
                dualRadio.activePlayer.resume()
            }
            return .success
        }
        
        commandCenter.pauseCommand.isEnabled = true
        commandCenter.pauseCommand.addTarget { _ in
            Task { @MainActor in
                dualRadio.activePlayer.pause()
            }
            return .success
        }
        
        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.togglePlayPauseCommand.addTarget { _ in
            Task { @MainActor in
                dualRadio.activePlayer.togglePlayPause()
            }
            return .success
        }
        
        commandCenter.stopCommand.isEnabled = true
        commandCenter.stopCommand.addTarget { _ in
            Task { @MainActor in
                dualRadio.activePlayer.stop()
            }
            return .success
        }
    }
    
    public func updateNowPlaying(feed: ATCFeed?, airport: Airport?, isPlaying: Bool) {
        var nowPlayingInfo: [String: Any] = [:]
        
        if let feed = feed {
            let icao = airport?.icao ?? "ATC"
            nowPlayingInfo[MPMediaItemPropertyTitle] = "\(icao) - \(feed.name)"
            nowPlayingInfo[MPMediaItemPropertyArtist] = airport?.name ?? "Air Traffic Control"
            nowPlayingInfo[MPMediaItemPropertyAlbumTitle] = "LiveATC Radio"
            nowPlayingInfo[MPNowPlayingInfoPropertyIsLiveStream] = true
            nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
            
            if let freq = feed.frequency {
                nowPlayingInfo[MPMediaItemPropertyComments] = freq
            }
        }
        
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
    }
}
