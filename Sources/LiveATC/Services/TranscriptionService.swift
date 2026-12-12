import Foundation
import Combine
import WhisperKit
import Speech
import AVFoundation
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
    case apple = "apple_speech_recognizer"
    case atcMedium = "haykinson/whisper-medium.en-atc-coreml"
    case atc = "haykinson/whisper-large-v3-atc-coreml"
    case turbo = "openai_whisper-large-v3-v20240930_turbo_632MB"
    case base = "openai_whisper-base.en"
    case custom = "custom"
    
    public var id: String { rawValue }
    
    public var shortName: String {
        switch self {
        case .apple: return "Apple Real-Time"
        case .atcMedium: return "ATC Medium"
        case .atc: return "ATC Large"
        case .turbo: return "Turbo"
        case .base: return "Base"
        case .custom: return "Custom"
        }
    }
    
    public var displayName: String {
        switch self {
        case .apple: return "Apple Real-Time (On-Device)"
        case .atcMedium: return "ATC Fine-Tuned Whisper Medium (Recommended)"
        case .atc: return "ATC Fine-Tuned Whisper Large v3"
        case .turbo: return "Whisper Turbo"
        case .base: return "Whisper Base"
        case .custom: return "Custom Folder"
        }
    }
    
    /// ATC fine-tunes hosted as WhisperKit CoreML repos: local folder under ~/Models
    /// (checked first) and the variant subfolder inside the Hugging Face repo.
    var hostedATCModel: (localDir: String, variant: String)? {
        switch self {
        case .atcMedium: return ("whisper-medium.en-atc-coreml", "jacktol_whisper-medium.en-fine-tuned-for-ATC")
        case .atc: return ("whisper-large-v3-atc-coreml", "jacktol_whisper-large-v3-finetuned-for-ATC")
        default: return nil
        }
    }

    public var descriptionText: String {
        switch self {
        case .apple: return "Apple Neural Engine streaming recognizer. Word-by-word real-time transcription with sub-100ms latency."
        case .atcMedium: return "Fine-tuned for ATC radio phraseology. Most accurate and ~3x faster than Large in our benchmark (~1.4 GB, haykinson/whisper-medium.en-atc-coreml)."
        case .atc: return "Fine-tuned for ATC radio phraseology. Larger and slower than Medium (~2.9 GB, haykinson/whisper-large-v3-atc-coreml)."
        case .turbo: return "Standard OpenAI Whisper Turbo model for Apple Neural Engine."
        case .base: return "Fast ~140MB download. Lower resource usage for older Macs."
        case .custom: return "Load local CoreML model directory."
        }
    }
}

public enum TranscriptionServiceState: Equatable, Sendable {
    case disabled
    case uninitialized
    case requestingPermission
    case downloading(progress: Double)
    case loading
    case ready
    case transcribing
    case error(String)
    
    public var displayText: String {
        switch self {
        case .disabled: return "Transcription Disabled"
        case .uninitialized: return "Transcription Offline"
        case .requestingPermission: return "Requesting Speech Permission..."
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
        } else if let hosted = option.hostedATCModel {
            // Check local converted directory first for instant zero-download loading
            let home = FileManager.default.homeDirectoryForCurrentUser
            let localSubfolder = home.appendingPathComponent("Models/\(hosted.localDir)/\(hosted.variant)")
            let localTopLevel = home.appendingPathComponent("Models/\(hosted.localDir)")
            
            if FileManager.default.fileExists(atPath: localSubfolder.appendingPathComponent("TextDecoder.mlmodelc").path) {
                NSLog("[Transcription] Using local converted ATC model at: %@", localSubfolder.path)
                folderURL = localSubfolder
            } else if FileManager.default.fileExists(atPath: localTopLevel.appendingPathComponent("TextDecoder.mlmodelc").path) {
                NSLog("[Transcription] Using local converted ATC model at: %@", localTopLevel.path)
                folderURL = localTopLevel
            } else {
                NSLog("[Transcription] Downloading ATC model from Hugging Face: %@", option.rawValue)
                folderURL = try await WhisperKit.download(
                    variant: hosted.variant,
                    from: option.rawValue,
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
        // WhisperKit's default windowClipTime (1 s) silently skips any segment shorter
        // than 1 s, which drops short transmissions like "roger" or "three four zero".
        decodeOptions.windowClipTime = 0
        if let override = noSpeechThresholdOverride { decodeOptions.noSpeechThreshold = override }
        if let override = windowClipTimeOverride { decodeOptions.windowClipTime = override }
        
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

// MARK: - Apple On-Device Speech Recognizer Session
@MainActor
private final class AppleSpeechChannelWorker {
    let channel: RadioChannel
    private let recognizer: SFSpeechRecognizer?
    private var activeRequest: SFSpeechAudioBufferRecognitionRequest?
    private var activeTask: SFSpeechRecognitionTask?
    
    private var activeFeed: ATCFeed?
    private var activeAirport: Airport?
    private var transmissionStart: Date?
    private var lastRecognizedText: String = ""
    private var endAudioTimer: Task<Void, Never>?
    
    private let audioFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)
    
    var onPartialTranscript: ((TranscriptEntry) -> Void)?
    var onFinalTranscript: ((TranscriptEntry) -> Void)?
    
    init(channel: RadioChannel) {
        self.channel = channel
        self.recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }
    
    var isAvailable: Bool {
        guard let rec = recognizer else { return false }
        return rec.isAvailable
    }
    
    func startSpeech(feed: ATCFeed, airport: Airport?) {
        endAudioTimer?.cancel()
        endAudioTimer = nil
        
        // If an existing transmission wasn't finalized yet, commit it now
        if !lastRecognizedText.isEmpty {
            commitFinal()
        } else {
            cleanupSession()
        }
        
        guard let rec = recognizer, rec.isAvailable else {
            NSLog("[AppleSpeech] SFSpeechRecognizer is unavailable for %@", channel.rawValue)
            return
        }
        
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // Note: Do not force requiresOnDeviceRecognition = true because macOS rejects it
        // with kLSRErrorDomain Code=201 if Dictation is disabled in System Settings.
        // SFSpeechRecognizer will automatically use on-device if available and fall back gracefully.
        if #available(macOS 13, *) {
            request.addsPunctuation = false
        }
        request.contextualStrings = ATCPhraseology.contextualStrings(for: feed, airport: airport)
        
        self.activeRequest = request
        self.activeFeed = feed
        self.activeAirport = airport
        self.transmissionStart = Date()
        self.lastRecognizedText = ""
        
        self.activeTask = Self.startRecognitionTask(recognizer: rec, request: request) { [weak self] result, error in
            if let error = error {
                let desc = error.localizedDescription
                // Ignore normal cancellation errors
                if !desc.contains("cancelled") && !desc.contains("canceled") {
                    NSLog("[AppleSpeech] Task error (%@): %@", self?.channel.rawValue ?? "", desc)
                }
            }
            
            let formatted = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isFinal = result?.isFinal ?? false
            guard !formatted.isEmpty else { return }
            
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.lastRecognizedText = formatted
                if let activeFeed = self.activeFeed {
                    let duration = Date().timeIntervalSince(self.transmissionStart ?? Date())
                    let entry = TranscriptEntry(
                        channel: self.channel,
                        icao: self.activeAirport?.icao,
                        airportName: self.activeAirport?.name,
                        feedName: activeFeed.name,
                        frequency: activeFeed.frequency,
                        text: formatted.uppercased(),
                        duration: duration,
                        isStreaming: !isFinal
                    )
                    if isFinal {
                        self.onFinalTranscript?(entry)
                        self.cleanupSession()
                    } else {
                        self.onPartialTranscript?(entry)
                        
                        // Rollover long-running transmissions (e.g. continuous ATIS) every 35s
                        // to avoid Apple's 60s hard task limit
                        if duration >= 35.0 {
                            self.commitFinal()
                            self.startSpeech(feed: activeFeed, airport: self.activeAirport)
                        }
                    }
                }
            }
        }
    }
    
    nonisolated private static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        handler: @Sendable @escaping (SFSpeechRecognitionResult?, Error?) -> Void
    ) -> SFSpeechRecognitionTask {
        return recognizer.recognitionTask(with: request) { result, error in
            handler(result, error)
        }
    }
    
    func appendAudioChunk(_ samples: [Float]) {
        guard let request = activeRequest, let format = audioFormat, !samples.isEmpty else { return }
        
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        pcmBuffer.frameLength = AVAudioFrameCount(samples.count)
        
        if let channelData = pcmBuffer.floatChannelData {
            samples.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return }
                memcpy(channelData[0], base, samples.count * MemoryLayout<Float>.size)
            }
        }
        
        request.append(pcmBuffer)
    }
    
    func endSpeech() {
        guard let request = activeRequest else { return }
        request.endAudio()
        
        // Wait up to 500ms for final result before forcing commit
        endAudioTimer?.cancel()
        endAudioTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let self = self, self.activeTask != nil else { return }
            self.commitFinal()
        }
    }
    
    func cancel() {
        endAudioTimer?.cancel()
        endAudioTimer = nil
        activeTask?.cancel()
        cleanupSession()
    }
    
    private func commitFinal() {
        if let feed = activeFeed, !lastRecognizedText.isEmpty {
            let duration = Date().timeIntervalSince(transmissionStart ?? Date())
            let entry = TranscriptEntry(
                channel: self.channel,
                icao: self.activeAirport?.icao,
                airportName: self.activeAirport?.name,
                feedName: feed.name,
                frequency: feed.frequency,
                text: self.lastRecognizedText.uppercased(),
                duration: duration,
                isStreaming: false
            )
            onFinalTranscript?(entry)
        }
        cleanupSession()
    }
    
    private func cleanupSession() {
        activeRequest = nil
        activeTask?.finish()
        activeTask = nil
        activeFeed = nil
        activeAirport = nil
        lastRecognizedText = ""
        transmissionStart = nil
    }
}

// MARK: - MainActor Transcription Manager
@MainActor
public class TranscriptionService: ObservableObject {
    public static let shared = TranscriptionService()
    
    public static var atcContextualStrings: [String] {
        return ATCPhraseology.allTerms
    }
    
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
    private let comm1Worker = AppleSpeechChannelWorker(channel: .comm1)
    private let comm2Worker = AppleSpeechChannelWorker(channel: .comm2)
    
    private var segmentQueue: [SpeechSegment] = []
    private var isProcessingQueue: Bool = false
    private var loadTask: Task<Void, Never>?
    
    private let maxHistoryCount = 300
    
    private init() {
        let storedEnabled = UserDefaults.standard.object(forKey: "liveatc_transcription_enabled") as? Bool ?? true
        let storedModelRaw = UserDefaults.standard.string(forKey: "liveatc_transcription_model")
        let storedCustom = UserDefaults.standard.string(forKey: "liveatc_transcription_custom_path") ?? ""
        
        self.isEnabled = storedEnabled
        // Earlier builds forced every launch back to .apple (and saved that), so a
        // stored "apple" from before this migration was not a real choice: move it
        // to the default once. After that, the stored selection is respected.
        let migrationKey = "liveatc_transcription_model_migrated_v2"
        let migrated = UserDefaults.standard.bool(forKey: migrationKey)
        if let raw = storedModelRaw, let opt = TranscriptionModelOption(rawValue: raw), migrated || opt != .apple {
            self.selectedModel = opt
        } else {
            self.selectedModel = .atcMedium
            UserDefaults.standard.set(TranscriptionModelOption.atcMedium.rawValue, forKey: "liveatc_transcription_model")
        }
        UserDefaults.standard.set(true, forKey: migrationKey)
        self.customModelPath = storedCustom
        
        // Wire up Apple Speech real-time worker callbacks
        comm1Worker.onPartialTranscript = { [weak self] entry in
            guard let self = self else { return }
            self.latestEntryComm1 = entry
            self.isTranscribing = true
        }
        comm1Worker.onFinalTranscript = { [weak self] entry in
            guard let self = self else { return }
            self.latestEntryComm1 = entry
            self.isTranscribing = false
            self.addFinalEntry(entry)
        }
        
        comm2Worker.onPartialTranscript = { [weak self] entry in
            guard let self = self else { return }
            self.latestEntryComm2 = entry
            self.isTranscribing = true
        }
        comm2Worker.onFinalTranscript = { [weak self] entry in
            guard let self = self else { return }
            self.latestEntryComm2 = entry
            self.isTranscribing = false
            self.addFinalEntry(entry)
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
        
        if selectedModel == .apple {
            requestAppleSpeechAuthorization()
        } else {
            comm1Worker.cancel()
            comm2Worker.cancel()
            loadWhisperModel()
        }
    }
    
    private func requestAppleSpeechAuthorization() {
        let status = SFSpeechRecognizer.authorizationStatus()
        switch status {
        case .authorized:
            self.state = .ready
        case .notDetermined:
            self.state = .requestingPermission
            Self.promptAuthorization { newStatus in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    if newStatus == .authorized {
                        self.state = .ready
                    } else if newStatus == .denied {
                        self.state = .error("Speech recognition access denied. Enable in System Settings > Privacy & Security.")
                    } else {
                        self.state = .error("Speech recognition unavailable (Status: \(newStatus.rawValue))")
                    }
                }
            }
        case .denied:
            self.state = .error("Speech recognition access denied. Enable in System Settings > Privacy & Security.")
        case .restricted:
            self.state = .error("Speech recognition is restricted on this Mac.")
        @unknown default:
            self.state = .error("Unknown speech recognition status.")
        }
    }
    
    nonisolated private static func promptAuthorization(completion: @Sendable @escaping (SFSpeechRecognizerAuthorizationStatus) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            completion(status)
        }
    }
    
    private func loadWhisperModel() {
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
    
    nonisolated public func handleSpeechStarted(channel: RadioChannel, feed: ATCFeed, airport: Airport?) {
        Task { @MainActor in
            guard TranscriptionService.shared.isEnabled,
                  TranscriptionService.shared.selectedModel == .apple else { return }
            switch channel {
            case .comm1:
                TranscriptionService.shared.comm1Worker.startSpeech(feed: feed, airport: airport)
            case .comm2:
                TranscriptionService.shared.comm2Worker.startSpeech(feed: feed, airport: airport)
            }
        }
    }
    
    nonisolated public func handleAudioChunk(channel: RadioChannel, samples: [Float]) {
        Task { @MainActor in
            guard TranscriptionService.shared.isEnabled,
                  TranscriptionService.shared.selectedModel == .apple else { return }
            switch channel {
            case .comm1:
                TranscriptionService.shared.comm1Worker.appendAudioChunk(samples)
            case .comm2:
                TranscriptionService.shared.comm2Worker.appendAudioChunk(samples)
            }
        }
    }
    
    nonisolated public func handleSpeechEnded(channel: RadioChannel) {
        Task { @MainActor in
            guard TranscriptionService.shared.isEnabled,
                  TranscriptionService.shared.selectedModel == .apple else { return }
            switch channel {
            case .comm1:
                TranscriptionService.shared.comm1Worker.endSpeech()
            case .comm2:
                TranscriptionService.shared.comm2Worker.endSpeech()
            }
        }
    }
    
    nonisolated public func enqueueSpeechSegment(_ segment: SpeechSegment) {
        Task { @MainActor in
            guard TranscriptionService.shared.isEnabled,
                  TranscriptionService.shared.selectedModel != .apple else { return }
            // Bound backlog queue to at most 3 segments so transcription stays near real-time
            if TranscriptionService.shared.segmentQueue.count >= 3 {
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
            recentEntries.removeLast(recentEntries.count - maxHistoryCount)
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
                            duration: segment.duration,
                            isStreaming: false
                        )
                        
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
