import Foundation
import Combine
import WhisperKit
import AVFoundation
import os

public struct SpeechSegment: Sendable {
    /// 16 kHz mono, for Whisper.
    public let audio: [Float]
    /// The same transmission at the stream's own sample rate (mono), saved for replay.
    public let playbackAudio: [Float]
    public let playbackRate: Double
    public let channel: RadioChannel
    public let feed: ATCFeed
    public let airport: Airport?
    public let timestamp: Date
    public let duration: TimeInterval
    /// Median level of the transmission in dBFS (squelch-open frames); used to tell
    /// controller from pilot.
    public let levelDb: Float
    public let boundary: Boundary

    /// What ended the segment.
    public enum Boundary: String, Sendable {
        case squelchBreak, silence, maxLength, flush
    }

    public init(
        audio: [Float],
        playbackAudio: [Float]? = nil,
        playbackRate: Double = 16000,
        channel: RadioChannel,
        feed: ATCFeed,
        airport: Airport?,
        timestamp: Date = Date(),
        duration: TimeInterval,
        levelDb: Float = -90,
        boundary: Boundary = .silence
    ) {
        self.audio = audio
        self.playbackAudio = playbackAudio ?? audio
        self.playbackRate = playbackAudio == nil ? 16000 : playbackRate
        self.channel = channel
        self.feed = feed
        self.airport = airport
        self.timestamp = timestamp
        self.duration = duration
        self.levelDb = levelDb
        self.boundary = boundary
    }
}

/// The one transcription model the app uses: jacktol/whisper-medium.en-fine-tuned-for-ATC,
/// converted to CoreML for WhisperKit. Loaded from ~/Models if present, else downloaded
/// from Hugging Face. (bench/README.md has how it was chosen.)
enum ATCModel {
    static let repo = "haykinson/whisper-medium.en-atc-coreml"
    static let variant = "jacktol_whisper-medium.en-fine-tuned-for-ATC"
    static let localDir = "whisper-medium.en-atc-coreml"
}

public enum TranscriptionServiceState: Equatable, Sendable {
    case disabled
    case uninitialized
    case downloading(progress: Double)
    case loading
    case ready
    case transcribing
    case error(String)
    
    public var displayText: String {
        switch self {
        case .disabled: return "Transcription Disabled"
        case .uninitialized: return "Transcription Offline"
        case .downloading(let p): return String(format: "Downloading ANE Model: %.0f%%", p * 100)
        case .loading: return "Loading Neural Engine..."
        case .ready: return "ATC Transcription Ready"
        case .transcribing: return "Streaming Transcript..."
        case .error(let msg): return "Transcription Error: \(msg)"
        }
    }
    
    public var isAvailable: Bool {
        switch self {
        case .ready, .transcribing: return true
        default: return false
        }
    }
}

// MARK: - Dedicated Background Whisper Worker
final class WhisperWorker: @unchecked Sendable {
    private var whisperKit: WhisperKit?
    private var currentModelIdentifier: String?
    /// Benchmark-only override (set by BenchmarkRunner); the app never sets it,
    /// so live behaviour keeps noSpeechThreshold = 0.75. `.some(nil)` disables the check.
    var noSpeechThresholdOverride: Float??
    /// Benchmark-only override of WhisperKit's windowClipTime (default 1.0 s, which
    /// makes WhisperKit skip any segment shorter than 1 s).
    var windowClipTimeOverride: Float?
    
    /// Loads the ATC model, or a specific CoreML model folder (benchmark comparisons).
    func initializeModel(
        modelFolder: String? = nil,
        onProgress: @Sendable @escaping (Double) -> Void
    ) async throws {
        let identifier = modelFolder ?? ATCModel.repo
        if whisperKit != nil && currentModelIdentifier == identifier {
            return // already loaded
        }
        
        whisperKit = nil
        currentModelIdentifier = nil
        
        let folderURL: URL
        if let modelFolder {
            folderURL = URL(fileURLWithPath: modelFolder)
            guard FileManager.default.fileExists(atPath: folderURL.path) else {
                throw NSError(domain: "TranscriptionService", code: -2, userInfo: [NSLocalizedDescriptionKey: "Model directory does not exist at: \(modelFolder)"])
            }
        } else {
            // Check local converted directory first for instant zero-download loading
            let home = FileManager.default.homeDirectoryForCurrentUser
            let localSubfolder = home.appendingPathComponent("Models/\(ATCModel.localDir)/\(ATCModel.variant)")
            let localTopLevel = home.appendingPathComponent("Models/\(ATCModel.localDir)")
            
            if FileManager.default.fileExists(atPath: localSubfolder.appendingPathComponent("TextDecoder.mlmodelc").path) {
                NSLog("[Transcription] Using local converted ATC model at: %@", localSubfolder.path)
                folderURL = localSubfolder
            } else if FileManager.default.fileExists(atPath: localTopLevel.appendingPathComponent("TextDecoder.mlmodelc").path) {
                NSLog("[Transcription] Using local converted ATC model at: %@", localTopLevel.path)
                folderURL = localTopLevel
            } else {
                NSLog("[Transcription] Downloading ATC model from Hugging Face: %@", ATCModel.repo)
                folderURL = try await WhisperKit.download(
                    variant: ATCModel.variant,
                    from: ATCModel.repo,
                    progressCallback: { progress in
                        onProgress(progress.fractionCompleted)
                    }
                )
            }
        }
        
        NSLog("[Transcription] Initializing WhisperKit with folder: %@", folderURL.path)
        let kit = try await WhisperKit(
            modelFolder: folderURL.path,
            verbose: false,
            logLevel: .error,
            prewarm: false,
            load: true
        )
        
        self.whisperKit = kit
        self.currentModelIdentifier = identifier
        NSLog("[Transcription] WhisperKit initialized successfully for %@", identifier)
    }
    
    /// Benchmark-only: turn off the context prompt / facility-name correction.
    var contextPromptEnabled = true
    var facilityCorrectionEnabled = true
    private var promptTokenCache: [String: [Int]] = [:]

    func transcribe(audio: [Float], context: ATCContext? = nil) async throws -> String? {
        guard let kit = whisperKit else {
            throw NSError(domain: "TranscriptionService", code: -3, userInfo: [NSLocalizedDescriptionKey: "WhisperKit is not initialized"])
        }
        
        guard !audio.isEmpty else { return nil }
        
        // 1. Peak Normalization: scale audio so Whisper's Mel filterbank receives optimal energy
        var peak: Float = 0
        var sumSq: Float = 0
        for s in audio {
            let a = abs(s)
            if a > peak { peak = a }
            sumSq += s * s
        }
        let rms = sqrt(sumSq / Float(audio.count))
        
        // Ignore pure digital silence or near-zero noise
        guard peak > 0.005 else {
            NSLog("[Transcription] Skipping near-silent buffer (peak: %.4f, rms: %.4f)", peak, rms)
            return nil
        }
        
        // Target peak around 0.85
        let scale = min(0.85 / peak, 25.0)
        let normalizedAudio = audio.map { $0 * scale }
        
        let durationSec = Double(audio.count) / 16000.0
        NSLog("[Transcription] Transcribing segment: %.2fs (%d samples), orig peak: %.3f, rms: %.4f -> scaled %.1fx",
              durationSec, audio.count, peak, rms, scale)
        
        // 2. Decode with the feed's context as a Whisper prompt (airport + neighbour names and
        // US phraseology, see ATCContext). WhisperKit skips its prefill KV cache when a prompt
        // is set, which costs a little time per segment.
        let promptTokens = contextPromptEnabled ? context.flatMap { $0.usePrompt ? promptTokensFor($0, kit: kit) : nil } : nil
        let startTime = CFAbsoluteTimeGetCurrent()
        var rawText = try await decode(kit, normalizedAudio, promptTokens: promptTokens)

        // A prompt can make Whisper cut a short, unclear transmission down to one prompt-like
        // word ("five", "papa"). If that happens on a clip longer than 1.5 s, also decode
        // without the prompt and keep the longer reading.
        if promptTokens != nil, durationSec > 1.5, rawText.split(separator: " ").count <= 2 {
            let plain = try await decode(kit, normalizedAudio, promptTokens: nil)
            if plain.split(separator: " ").count > rawText.split(separator: " ").count {
                NSLog("[Transcription] Prompted '%@' looked truncated; using unprompted '%@'", rawText, plain)
                rawText = plain
            }
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        NSLog("[Transcription] Inference finished in %.2fs. Raw text: '%@'", elapsed, rawText)
        
        guard var cleaned = sanitizeTranscript(rawText) else {
            if !rawText.isEmpty { NSLog("[Transcription] Filtered out candidate: '%@'", rawText) }
            return nil
        }
        if facilityCorrectionEnabled, let context {
            let corrected = context.correctFacilityNames(cleaned)
            if corrected != cleaned {
                NSLog("[Transcription] Facility names corrected: '%@' -> '%@'", cleaned, corrected)
                cleaned = corrected
            }
        }
        NSLog("[Transcription] Accepted transcript: '%@'", cleaned)
        return cleaned
    }

    private func promptTokensFor(_ context: ATCContext, kit: WhisperKit) -> [Int]? {
        if let cached = promptTokenCache[context.prompt] { return cached }
        guard let tokenizer = kit.tokenizer else { return nil }
        let tokens = tokenizer.encode(text: " " + context.prompt)
            .filter { $0 < tokenizer.specialTokens.specialTokenBegin }
        promptTokenCache[context.prompt] = tokens
        return tokens
    }

    private func decode(_ kit: WhisperKit, _ audio: [Float], promptTokens: [Int]?) async throws -> String {
        var decodeOptions = DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: "en",
            temperature: 0.0,
            temperatureFallbackCount: 1,
            sampleLength: 224,
            usePrefillPrompt: true,
            usePrefillCache: promptTokens == nil,
            skipSpecialTokens: true,
            withoutTimestamps: true,
            promptTokens: promptTokens,
            suppressBlank: true
        )
        decodeOptions.firstTokenLogProbThreshold = nil // prevent false rejection on airband distortion
        decodeOptions.noSpeechThreshold = 0.75
        // WhisperKit's default windowClipTime (1 s) silently skips any segment shorter
        // than 1 s, which drops short transmissions like "roger" or "three four zero".
        decodeOptions.windowClipTime = 0
        if let override = noSpeechThresholdOverride { decodeOptions.noSpeechThreshold = override }
        if let override = windowClipTimeOverride { decodeOptions.windowClipTime = override }
        let results = try await kit.transcribe(audioArray: audio, decodeOptions: decodeOptions)
        return results.map { $0.text }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    
    private func sanitizeTranscript(_ text: String) -> String? {
        guard !text.isEmpty else { return nil }
        
        // Strip bracketed annotations like [silence], [music], (static), etc.
        var cleaned = text.replacingOccurrences(of: "\\[[^\\]]*\\]", with: "", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: "\\([^\\)]*\\)", with: "", options: .regularExpression)
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        
        guard cleaned.count >= 2 else { return nil }
        
        // Filter common Whisper hallucination artifacts
        let lower = cleaned.lowercased()
        let hallucinations = [
            "thank you", "thanks for watching", "subtitles by", "bye", "subscribe",
            "you", "watching", "the end", "silence", "applause", "transcription by",
            "thank you very much.", "thank you.", "so", "oh", "um", "uh", "cough"
        ]
        
        if hallucinations.contains(lower) {
            return nil
        }
        
        // Check word repetition ratio (e.g. "you you you you")
        let words = cleaned.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        if words.count >= 4 {
            let uniqueWords = Set(words)
            if uniqueWords.count == 1 {
                return nil
            }
        }
        
        return cleaned
    }
}

// MARK: - MainActor Transcription Manager
@MainActor
public class TranscriptionService: ObservableObject {
    public static let shared = TranscriptionService()
    
    @Published public var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "liveatc_transcription_enabled")
            if isEnabled {
                startService()
            } else {
                state = .disabled
            }
        }
    }
    
    @Published public var state: TranscriptionServiceState = .uninitialized
    @Published public var downloadProgress: Double = 0.0
    @Published public var isTranscribing: Bool = false
    @Published public var recentEntries: [TranscriptEntry] = []
    @Published public var latestEntryComm1: TranscriptEntry?
    @Published public var latestEntryComm2: TranscriptEntry?
    
    private let worker = WhisperWorker()
    private let speakerLabeler = SpeakerLabeler()
    
    private var segmentQueue: [SpeechSegment] = []
    private var isProcessingQueue: Bool = false
    private var loadTask: Task<Void, Never>?
    
    private let maxHistoryCount = 300
    
    private init() {
        let storedEnabled = UserDefaults.standard.object(forKey: "liveatc_transcription_enabled") as? Bool ?? true
        self.isEnabled = storedEnabled
        // Model choice was removed; drop the settings older builds stored.
        for key in ["liveatc_transcription_model", "liveatc_transcription_custom_path", "liveatc_transcription_model_migrated_v2"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        
        if storedEnabled {
            startService()
        } else {
            self.state = .disabled
        }
    }
    
    public func startService() {
        // Headless benchmark runs its own engine; don't load a second model alongside it.
        if BenchmarkRunner.isRequested { return }
        guard isEnabled else {
            state = .disabled
            return
        }
        
        loadTask?.cancel()
        loadWhisperModel()
    }
    
    private func loadWhisperModel() {
        loadTask = Task { [weak self] in
            guard let self = self else { return }
            self.state = .downloading(progress: 0.0)
            self.downloadProgress = 0.0
            
            do {
                try await self.worker.initializeModel(
                    onProgress: { p in
                        Task { @MainActor [weak self] in
                            self?.downloadProgress = p
                            self?.state = .downloading(progress: p)
                        }
                    }
                )
                self.state = .ready
                self.processNextSegmentIfNeeded()
            } catch {
                if !Task.isCancelled {
                    NSLog("[Transcription] Model initialization failed: %@", error.localizedDescription)
                    self.state = .error(error.localizedDescription)
                }
            }
        }
    }
    
    nonisolated public func enqueueSpeechSegment(_ segment: SpeechSegment) {
        Task { @MainActor in
            guard TranscriptionService.shared.isEnabled else { return }
            // Bound the backlog so transcription stays near real-time. Segments are now one
            // transmission each (short), so allow a few more than before.
            if TranscriptionService.shared.segmentQueue.count >= 5 {
                let dropped = TranscriptionService.shared.segmentQueue.removeFirst()
                NSLog("[Transcription] Dropping lagged segment: %.2fs", dropped.duration)
            }
            TranscriptionService.shared.segmentQueue.append(segment)
            TranscriptionService.shared.processNextSegmentIfNeeded()
        }
    }
    
    private func addFinalEntry(_ entry: TranscriptEntry) {
        recentEntries.insert(entry, at: 0)
        if recentEntries.count > maxHistoryCount {
            let evicted = recentEntries.suffix(recentEntries.count - maxHistoryCount)
            TransmissionAudioStore.shared.delete(evicted.filter(\.hasAudio).map(\.id))
            recentEntries.removeLast(evicted.count)
        }
    }
    
    private func processNextSegmentIfNeeded() {
        guard !isProcessingQueue, state.isAvailable, !segmentQueue.isEmpty else { return }
        
        let segment = segmentQueue.removeFirst()
        isProcessingQueue = true
        isTranscribing = true
        state = .transcribing
        
        let workerRef = self.worker
        
        // Execute Whisper inference off the main thread to ensure smooth UI rendering
        Task.detached(priority: .userInitiated) { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    self.isProcessingQueue = false
                    self.isTranscribing = false
                    if self.state == .transcribing {
                        self.state = .ready
                    }
                    self.processNextSegmentIfNeeded()
                }
            }
            
            do {
                if let text = try await workerRef.transcribe(audio: segment.audio, context: ATCContext.make(for: segment.airport)) {
                    await MainActor.run { [weak self] in
                        guard let self = self else { return }
                        let label = self.speakerLabeler.label(
                            text: text,
                            levelDb: segment.levelDb,
                            feedKey: "\(segment.channel.rawValue)|\(segment.feed.id)"
                        )
                        NSLog("[Transcription] Speaker %@ (text %.1f, level %.1f dB -> audio %.1f), callsign %@, ended by %@",
                              label.role?.rawValue ?? "unknown", label.textScore, segment.levelDb, label.audioScore,
                              label.callsign ?? "-", segment.boundary.rawValue)
                        let entry = TranscriptEntry(
                            timestamp: segment.timestamp,
                            channel: segment.channel,
                            icao: segment.airport?.icao,
                            airportName: segment.airport?.name,
                            feedName: segment.feed.name,
                            frequency: segment.feed.frequency,
                            text: text,
                            duration: segment.duration,
                            isStreaming: false,
                            speaker: label.role,
                            callsign: label.callsign,
                            hasAudio: !segment.playbackAudio.isEmpty
                        )
                        if entry.hasAudio {
                            TransmissionAudioStore.shared.save(id: entry.id, samples: segment.playbackAudio, sampleRate: segment.playbackRate)
                        }
                        
                        self.addFinalEntry(entry)
                        
                        switch segment.channel {
                        case .comm1:
                            self.latestEntryComm1 = entry
                        case .comm2:
                            self.latestEntryComm2 = entry
                        }
                    }
                }
            } catch {
                NSLog("[Transcription] ERROR during transcription: %@", error.localizedDescription)
            }
        }
    }
    
    public func clearHistory() {
        TransmissionPlayer.shared.stop()
        TransmissionAudioStore.shared.deleteAll()
        recentEntries.removeAll()
        latestEntryComm1 = nil
        latestEntryComm2 = nil
    }
    
    public func copyAllTranscripts() -> String {
        return recentEntries.map { entry in
            let who = entry.speakerLabel.map { " \($0):" } ?? ""
            return "[\(entry.formattedTime)] [\(entry.channel.rawValue)] [\(entry.icao ?? "ATC")] \(entry.feedName):\(who) \(entry.text)"
        }.reversed().joined(separator: "\n")
    }
}
