import Foundation
import AVFoundation
import os

/// Keeps the audio of each transcribed transmission on disk so the scrollback can replay it.
///
/// One small AAC file per transcript line, named by the entry's id, in
/// ~/Library/Application Support/LiveATC/Transmissions. The scrollback lives only in memory,
/// so the folder is emptied at launch, files go when their line falls off the end of the
/// scrollback (TranscriptionService keeps 300 lines), and all of them go when it is cleared.
/// At about 5 KB per second of audio plus ~25 KB per file, a full scrollback is 10-30 MB.
final class TransmissionAudioStore: @unchecked Sendable {
    static let shared = TransmissionAudioStore()

    let folder: URL
    private let queue = DispatchQueue(label: "liveatc.transmission-audio", qos: .utility)

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        folder = base.appendingPathComponent("LiveATC/Transmissions", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func url(for id: UUID) -> URL {
        folder.appendingPathComponent("\(id.uuidString).m4a")
    }

    func exists(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: url(for: id).path)
    }

    /// Writes the transmission in the background. Mono Float32 samples at `sampleRate`.
    func save(id: UUID, samples: [Float], sampleRate: Double) {
        guard !samples.isEmpty, sampleRate >= 8000 else { return }
        let url = url(for: id)
        queue.async {
            do {
                var settings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: sampleRate,
                    AVNumberOfChannelsKey: 1,
                ]
                let file: AVAudioFile
                do {
                    // LiveATC feeds are 8-22 kHz mono at 8-32 kbps; the encoder refuses
                    // 32 kbps at 8 kHz, so fall back to its own choice when it objects.
                    var withRate = settings
                    withRate[AVEncoderBitRateKey] = sampleRate >= 11025 ? 32000 : 16000
                    file = try AVAudioFile(forWriting: url, settings: withRate, commonFormat: .pcmFormatFloat32, interleaved: false)
                } catch {
                    settings[AVEncoderBitRateKey] = nil
                    file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
                }
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
                buffer.frameLength = AVAudioFrameCount(samples.count)
                samples.withUnsafeBufferPointer { src in
                    buffer.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
                }
                try file.write(from: buffer)
                if #available(macOS 15, *) { file.close() } // flush the last partial block now
            } catch {
                NSLog("[TransmissionAudio] Could not save %@: %@", url.lastPathComponent, error.localizedDescription)
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    func delete(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let urls = ids.map(url(for:))
        queue.async {
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }
    }

    func deleteAll() {
        let folder = folder
        queue.async {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for url in files { try? FileManager.default.removeItem(at: url) }
        }
    }
}

/// Plays one saved transmission at a time from the scrollback.
@MainActor
final class TransmissionPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = TransmissionPlayer()

    @Published private(set) var playingID: UUID?
    private var player: AVAudioPlayer?

    func toggle(_ id: UUID) {
        if playingID == id {
            stop()
            return
        }
        stop()
        let url = TransmissionAudioStore.shared.url(for: id)
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.prepareToPlay()
            guard p.play() else { return }
            player = p
            playingID = id
        } catch {
            NSLog("[TransmissionAudio] Could not play %@: %@", url.lastPathComponent, error.localizedDescription)
        }
    }

    func stop() {
        player?.stop()
        player = nil
        playingID = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finished = ObjectIdentifier(player)
        Task { @MainActor in
            if let current = self.player, ObjectIdentifier(current) == finished { self.stop() }
        }
    }
}
