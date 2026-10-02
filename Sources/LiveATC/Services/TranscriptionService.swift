import Foundation
import Combine
import WhisperKit
import os

public struct SpeechSegment: Sendable {
    public let audio: [Float]
    public let channel: RadioChannel
    public let feed: ATCFeed
    public let airport: Airport?
    public let timestamp: Date
    public let duration: TimeInterval
    
    public init(
        audio: [Float],
        channel: RadioChannel,
        feed: ATCFeed,
        airport: Airport?,
        timestamp: Date = Date(),
        duration: TimeInterval
    ) {
        self.audio = audio
        self.channel = channel
        self.feed = feed
        self.airport = airport
        self.timestamp = timestamp
        self.duration = duration
    }
}

public enum TranscriptionModelOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case atc = "haykinson/whisper-large-v3-atc-coreml"
    case turbo = "openai_whisper-large-v3-v20240930_turbo_632MB"
    case base = "openai_whisper-base.en"
    case custom = "custom"
    
    public var id: String { rawValue }
    
    public var displayName: String {
        switch self {
        case .atc: return "ATC Fine-Tuned (Recommended)"
        case .turbo: return "Whisper Turbo"
        case .base: return "Whisper Base"
        case .custom: return "Custom Folder"
        }
    }
    
    public var descriptionText: String {
        switch self {
        case .atc: return "Fine-tuned specifically for ATC radio phraseology (haykinson/whisper-large-v3-atc-coreml)."
        case .turbo: return "Standard OpenAI Whisper Turbo model for Apple Neural Engine."
        case .base: return "Fast ~140MB download. Lower resource usage for older Macs."
        case .custom: return "Load local CoreML model directory."
        }
    }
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
        case .uninitialized: return "Whisper Model Offline"
        case .downloading(let p): return String(format: "Downloading ANE Model: %.0f%%", p * 100)
        case .loading: return "Loading Neural Engine..."
        case .ready: return "ATC Transcription Ready"
        case .transcribing: return "Decoding Audio..."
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
private final class WhisperWorker: @unchecked Sendable {
    private var whisperKit: WhisperKit?
    private var currentModelIdentifier: String?
    
    func initializeModel(
        option: TranscriptionModelOption,
        customPath: String,
        onProgress: @Sendable @escaping (Double) -> Void
    ) async throws {
        let identifier = option == .custom ? customPath : option.rawValue
        if whisperKit != nil && currentModelIdentifier == identifier {
            return // already loaded
        }
        
        whisperKit = nil
        currentModelIdentifier = nil
        
        let folderURL: URL
        if option == .custom {
            guard !customPath.isEmpty else {
                throw NSError(domain: "TranscriptionService", code: -1, userInfo: [NSLocalizedDescriptionKey: "Custom model folder path is not set"])
            }
            folderURL = URL(fileURLWithPath: customPath)
            guard FileManager.default.fileExists(atPath: folderURL.path) else {
                throw NSError(domain: "TranscriptionService", code: -2, userInfo: [NSLocalizedDescriptionKey: "Custom model directory does not exist at: \(customPath)"])
            }
        } else if option == .atc {
            // Check local converted directory first for instant zero-download loading
            let home = FileManager.default.homeDirectoryForCurrentUser
            let localSubfolder = home.appendingPathComponent("Models/whisper-large-v3-atc-coreml/jacktol_whisper-large-v3-finetuned-for-ATC")
            let localTopLevel = home.appendingPathComponent("Models/whisper-large-v3-atc-coreml")
            
            if FileManager.default.fileExists(atPath: localSubfolder.appendingPathComponent("TextDecoder.mlmodelc").path) {
                NSLog("[Transcription] Using local converted ATC model at: %@", localSubfolder.path)
                folderURL = localSubfolder
            } else if FileManager.default.fileExists(atPath: localTopLevel.appendingPathComponent("TextDecoder.mlmodelc").path) {
                NSLog("[Transcription] Using local converted ATC model at: %@", localTopLevel.path)
                folderURL = localTopLevel
            } else {
                NSLog("[Transcription] Downloading ATC model from Hugging Face: %@", option.rawValue)
                folderURL = try await WhisperKit.download(
                    variant: "jacktol_whisper-large-v3-finetuned-for-ATC",
                    from: "haykinson/whisper-large-v3-atc-coreml",
                    progressCallback: { progress in
                        onProgress(progress.fractionCompleted)
                    }
                )
            }
        } else {
            NSLog("[Transcription] Ensuring model is available: %@", option.rawValue)
            folderURL = try await WhisperKit.download(
                variant: option.rawValue,
                progressCallback: { progress in
                    onProgress(progress.fractionCompleted)
                }
            )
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
    
    func transcribe(audio: [Float]) async throws -> String? {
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
        
        // 2. Decode options: Use fast greedy decoding with KV-cache prefilling
        // NOTE: We intentionally do NOT set promptTokens here because WhisperKit's
        // promptTokens implementation bypasses the prefill cache and causes premature
        // early-stop at token 0.
        var decodeOptions = DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: "en",
            temperature: 0.0,
            temperatureFallbackCount: 1,
            sampleLength: 224,
            usePrefillPrompt: true,
            usePrefillCache: true,
            skipSpecialTokens: true,
            withoutTimestamps: true,
            suppressBlank: true
        )
        decodeOptions.firstTokenLogProbThreshold = nil // prevent false rejection on airband distortion
        decodeOptions.noSpeechThreshold = 0.75
        
        let startTime = CFAbsoluteTimeGetCurrent()
        let results = try await kit.transcribe(audioArray: normalizedAudio, decodeOptions: decodeOptions)
        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        
        let rawText = results.map { $0.text }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        NSLog("[Transcription] Inference finished in %.2fs. Raw text: '%@'", elapsed, rawText)
        
        let cleaned = sanitizeTranscript(rawText)
        if let cleaned = cleaned {
            NSLog("[Transcription] Accepted transcript: '%@'", cleaned)
        } else if !rawText.isEmpty {
            NSLog("[Transcription] Filtered out candidate: '%@'", rawText)
        }
        
        return cleaned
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
    @Published public var selectedModel: TranscriptionModelOption {
        didSet {
            UserDefaults.standard.set(selectedModel.rawValue, forKey: "liveatc_transcription_model")
            startService()
        }
    }
    
    @Published public var customModelPath: String {
        didSet {
            UserDefaults.standard.set(customModelPath, forKey: "liveatc_transcription_custom_path")
            if selectedModel == .custom {
                startService()
            }
        }
    }
    
    @Published public var downloadProgress: Double = 0.0
    @Published public var isTranscribing: Bool = false
    @Published public var recentEntries: [TranscriptEntry] = []
    @Published public var latestEntryComm1: TranscriptEntry?
    @Published public var latestEntryComm2: TranscriptEntry?
    
    private let worker = WhisperWorker()
    private var segmentQueue: [SpeechSegment] = []
    private var isProcessingQueue: Bool = false
    private var loadTask: Task<Void, Never>?
    
    private let maxHistoryCount = 300
    
    private init() {
        let storedEnabled = UserDefaults.standard.object(forKey: "liveatc_transcription_enabled") as? Bool ?? true
        let storedModelRaw = UserDefaults.standard.string(forKey: "liveatc_transcription_model")
        let storedCustom = UserDefaults.standard.string(forKey: "liveatc_transcription_custom_path") ?? ""
        
        self.isEnabled = storedEnabled
        // Upgrade previous default (.turbo) or fresh launches to .atc
        if let raw = storedModelRaw, let opt = TranscriptionModelOption(rawValue: raw), opt != .turbo {
            self.selectedModel = opt
        } else {
            self.selectedModel = .atc
            UserDefaults.standard.set(TranscriptionModelOption.atc.rawValue, forKey: "liveatc_transcription_model")
        }
        self.customModelPath = storedCustom
        
        if storedEnabled {
            startService()
        } else {
            self.state = .disabled
        }
    }
    
    public func startService() {
        guard isEnabled else {
            state = .disabled
            return
        }
        
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            guard let self = self else { return }
            self.state = .downloading(progress: 0.0)
            self.downloadProgress = 0.0
            
            do {
                try await self.worker.initializeModel(
                    option: self.selectedModel,
                    customPath: self.customModelPath,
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
            // Bound backlog queue to at most 3 segments so transcription stays near real-time
            if TranscriptionService.shared.segmentQueue.count >= 3 {
                let dropped = TranscriptionService.shared.segmentQueue.removeFirst()
                NSLog("[Transcription] Dropping lagged segment: %.2fs", dropped.duration)
            }
            TranscriptionService.shared.segmentQueue.append(segment)
            TranscriptionService.shared.processNextSegmentIfNeeded()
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
                if let text = try await workerRef.transcribe(audio: segment.audio) {
                    await MainActor.run { [weak self] in
                        guard let self = self else { return }
                        let entry = TranscriptEntry(
                            channel: segment.channel,
                            icao: segment.airport?.icao,
                            airportName: segment.airport?.name,
                            feedName: segment.feed.name,
                            frequency: segment.feed.frequency,
                            text: text,
                            duration: segment.duration
                        )
                        
                        self.recentEntries.insert(entry, at: 0)
                        if self.recentEntries.count > self.maxHistoryCount {
                            self.recentEntries.removeLast(self.recentEntries.count - self.maxHistoryCount)
                        }
                        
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
        recentEntries.removeAll()
        latestEntryComm1 = nil
        latestEntryComm2 = nil
    }
    
    public func copyAllTranscripts() -> String {
        return recentEntries.map { entry in
            "[\(entry.formattedTime)] [\(entry.channel.rawValue)] [\(entry.icao ?? "ATC")] \(entry.feedName): \(entry.text)"
        }.reversed().joined(separator: "\n")
    }
}
