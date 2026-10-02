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
    case turbo = "openai_whisper-large-v3-v20240930_turbo_632MB"
    case base = "openai_whisper-base.en"
    case custom = "custom"
    
    public var id: String { rawValue }
    
    public var displayName: String {
        switch self {
        case .turbo: return "Whisper Large v3 Turbo (High Accuracy)"
        case .base: return "Whisper Base EN (Fast & Light)"
        case .custom: return "Custom ATC Model (CoreML Folder)"
        }
    }
    
    public var descriptionText: String {
        switch self {
        case .turbo: return "Optimal for aviation ATC. Runs directly on Apple Neural Engine (ANE)."
        case .base: return "Fast ~140MB download. Lower resource usage for older Macs."
        case .custom: return "Load local CoreML model folder (e.g. converted jacktol/whisper-large-v3-finetuned-for-ATC)."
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
    private var cachedPromptTokens: [Int]?
    
    private let defaultAtcPrompt = "Air traffic control radio: runway, taxiway, flight level, climb and maintain, descend, squawk, altimeter, knots, wind, heavies, Delta, American, United, Southwest, SkyWest, JetBlue, Cessna, Boeing, Airbus, cleared to land, cleared for takeoff, contact tower, contact departure."
    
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
        cachedPromptTokens = nil
        
        let folderURL: URL
        if option == .custom {
            guard !customPath.isEmpty else {
                throw NSError(domain: "TranscriptionService", code: -1, userInfo: [NSLocalizedDescriptionKey: "Custom model folder path is not set"])
            }
            folderURL = URL(fileURLWithPath: customPath)
            guard FileManager.default.fileExists(atPath: folderURL.path) else {
                throw NSError(domain: "TranscriptionService", code: -2, userInfo: [NSLocalizedDescriptionKey: "Custom model directory does not exist at: \(customPath)"])
            }
        } else {
            // Download remote model package if not already cached
            folderURL = try await WhisperKit.download(
                variant: option.rawValue,
                progressCallback: { progress in
                    onProgress(progress.fractionCompleted)
                }
            )
        }
        
        let kit = try await WhisperKit(
            modelFolder: folderURL.path,
            verbose: false,
            logLevel: .none,
            prewarm: true,
            load: true
        )
        
        self.whisperKit = kit
        self.currentModelIdentifier = identifier
        
        // Cache ATC vocabulary conditioning tokens
        if let tokenizer = kit.tokenizer {
            self.cachedPromptTokens = tokenizer.encode(text: defaultAtcPrompt)
        }
    }
    
    func transcribe(audio: [Float]) async throws -> String? {
        guard let kit = whisperKit else {
            throw NSError(domain: "TranscriptionService", code: -3, userInfo: [NSLocalizedDescriptionKey: "WhisperKit is not initialized"])
        }
        
        var decodeOptions = DecodingOptions(
            task: .transcribe,
            language: "en",
            temperature: 0.0,
            skipSpecialTokens: true,
            suppressBlank: true
        )
        decodeOptions.promptTokens = cachedPromptTokens
        
        let results = try await kit.transcribe(audioArray: audio, decodeOptions: decodeOptions)
        let rawText = results.map { $0.text }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        
        return sanitizeTranscript(rawText)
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
            "you", "watching", "the end", "silence", "applause"
        ]
        
        if hallucinations.contains(lower) || lower == "thank you." || lower == "thank you very much." {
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
        let storedModelRaw = UserDefaults.standard.string(forKey: "liveatc_transcription_model") ?? TranscriptionModelOption.turbo.rawValue
        let storedCustom = UserDefaults.standard.string(forKey: "liveatc_transcription_custom_path") ?? ""
        
        self.isEnabled = storedEnabled
        self.selectedModel = TranscriptionModelOption(rawValue: storedModelRaw) ?? .turbo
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
                    self.state = .error(error.localizedDescription)
                }
            }
        }
    }
    
    nonisolated public func enqueueSpeechSegment(_ segment: SpeechSegment) {
        Task { @MainActor in
            guard TranscriptionService.shared.isEnabled else { return }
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
        
        Task { [weak self] in
            guard let self = self else { return }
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
                if let text = try await self.worker.transcribe(audio: segment.audio) {
                    await MainActor.run {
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
                // Silently skip corrupted or undecodable chunk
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
