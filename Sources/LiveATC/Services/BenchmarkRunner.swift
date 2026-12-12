import Foundation
import AVFoundation
import Speech

/// Headless benchmark mode: runs the app's own recognizers over a manifest of
/// 16 kHz WAV clips (written by bench/prepare_data.py) and writes one JSON line
/// per clip, so Apple Speech and WhisperKit are measured with exactly the
/// settings the app uses live.
///
///   LiveATC.app/Contents/MacOS/LiveATC --benchmark --engine apple \
///       --manifest bench/data/atcasr.jsonl --out bench/hyps/atcasr/apple.jsonl
///
/// Engines:
///   apple             SFSpeechRecognizer + ATC contextualStrings (the app's live path)
///   apple-nocontext   same, without contextualStrings
///   apple-ondevice    same as apple, but requiresOnDeviceRecognition = true
///   speechtranscriber macOS 26 SpeechAnalyzer/SpeechTranscriber (no vocabulary support)
///   dictation         macOS 26 SpeechAnalyzer/DictationTranscriber + ATC contextualStrings
///   whisperkit        WhisperKit with the app's decode options; --model medium (default, the app's model) | <CoreML folder>
enum BenchmarkRunner {
    static var isRequested: Bool { CommandLine.arguments.contains("--benchmark") }

    static func start() {
        Task.detached(priority: .userInitiated) {
            let code = await run(arguments: CommandLine.arguments)
            exit(code)
        }
    }

    struct Clip: Decodable {
        let id: String
        let audio: String
        let airport: String?
    }

    struct Output: Encodable {
        let id: String
        let hyp: String
        let seconds: Double
    }

    private static func arg(_ name: String, _ args: [String]) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    private static func log(_ s: String) {
        FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
    }

    static func run(arguments args: [String]) async -> Int32 {
        if let replayPath = arg("--replay", args) {
            return await replay(path: replayPath, args: args)
        }
        guard let engine = arg("--engine", args),
              let manifestPath = arg("--manifest", args),
              let outPath = arg("--out", args) else {
            log("usage: LiveATC --benchmark --engine <apple|apple-nocontext|apple-ondevice|speechtranscriber|dictation|whisperkit> --manifest m.jsonl --out o.jsonl [--model medium|/path/to/coreml-folder] [--no-speech-threshold <v|off>] [--window-clip-time <s>] [--context on|prompt|correct|off] [--limit N]")
            return 2
        }
        let limit = Int(arg("--limit", args) ?? "0") ?? 0

        do {
            var clips = try String(contentsOfFile: manifestPath, encoding: .utf8)
                .split(separator: "\n")
                .compactMap { try? JSONDecoder().decode(Clip.self, from: Data($0.utf8)) }
            if limit > 0 { clips = Array(clips.prefix(limit)) }

            // Resume support: skip clips already in the output file.
            let outURL = URL(fileURLWithPath: outPath)
            try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            var done = Set<String>()
            if let existing = try? String(contentsOf: outURL, encoding: .utf8) {
                for line in existing.split(separator: "\n") {
                    if let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], let id = o["id"] as? String {
                        done.insert(id)
                    }
                }
            } else {
                FileManager.default.createFile(atPath: outPath, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: outURL)
            handle.seekToEndOfFile()

            let transcribe = try await makeEngine(engine, args: args)
            log("[bench] engine \(engine) ready, \(clips.count) clips (\(done.count) already done)")

            for (k, clip) in clips.enumerated() where !done.contains(clip.id) {
                let samples = try loadWav16k(clip.audio)
                let t0 = CFAbsoluteTimeGetCurrent()
                var text = ""
                do {
                    text = try await transcribe(samples, URL(fileURLWithPath: clip.audio), clip.airport)
                } catch {
                    log("[bench] \(clip.id): error \(error.localizedDescription)")
                }
                let dt = CFAbsoluteTimeGetCurrent() - t0
                let line = try JSONEncoder().encode(Output(id: clip.id, hyp: text, seconds: dt))
                handle.write(line)
                handle.write("\n".data(using: .utf8)!)
                if k % 25 == 0 { log("[bench] [\(k + 1)/\(clips.count)] \(String(format: "%.2f", dt))s \(text.prefix(80))") }
            }
            try handle.close()
            log("[bench] done -> \(outPath)")
            return 0
        } catch {
            log("[bench] failed: \(error)")
            return 1
        }
    }

    nonisolated(unsafe) private static var loggedContexts = Set<String>()

    typealias Transcribe = @Sendable ([Float], URL, String?) async throws -> String

    private static func makeEngine(_ name: String, args: [String]) async throws -> Transcribe {
        switch name {
        case "apple", "apple-nocontext", "apple-ondevice":
            try await ensureSpeechAuthorization()
            let useContext = name != "apple-nocontext"
            let onDevice = name == "apple-ondevice"
            return { samples, _, icao in
                try await AppleFileRecognizer.transcribe(samples: samples, icao: icao, useContext: useContext, onDevice: onDevice)
            }
        case "apple-url":
            // Control for the buffer-fed path: hand the whole file to the recognizer.
            try await ensureSpeechAuthorization()
            return { _, url, icao in
                try await AppleFileRecognizer.transcribeURL(url: url, icao: icao)
            }
        case "speechtranscriber", "dictation":
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                let dictation = name == "dictation"
                try await AnalyzerRecognizer.prepare(dictation: dictation)
                return { _, url, icao in
                    try await AnalyzerRecognizer.transcribe(url: url, icao: icao, dictation: dictation)
                }
            }
            #endif
            throw NSError(domain: "Benchmark", code: 3, userInfo: [NSLocalizedDescriptionKey: "\(name) needs macOS 26 and Xcode 26"])
        case "whisperkit":
            // default: the app's ATC model; or any WhisperKit CoreML model folder to compare
            let model = arg("--model", args) ?? "medium"
            let folder: String? = (model == "medium") ? nil : model
            let worker = WhisperWorker()
            // --no-speech-threshold <value|off>: benchmark-only decode override
            if let v = arg("--no-speech-threshold", args) {
                worker.noSpeechThresholdOverride = (v == "off" || v == "none") ? .some(nil) : .some(Float(v))
                log("[bench] noSpeechThreshold override: \(v)")
            }
            if let v = arg("--window-clip-time", args), let f = Float(v) {
                worker.windowClipTimeOverride = f
                log("[bench] windowClipTime override: \(f)")
            }
            // --context <on|prompt|correct|off>: airport context from the manifest's "airport" ICAO
            // (default on = prompt + facility-name correction, as in the app)
            let ctxMode = arg("--context", args) ?? "on"
            worker.contextPromptEnabled = ctxMode == "on" || ctxMode == "prompt"
            worker.facilityCorrectionEnabled = ctxMode == "on" || ctxMode == "correct"
            log("[bench] context: \(ctxMode)")
            try await worker.initializeModel(modelFolder: folder, onProgress: { _ in })
            // warm-up so the first clip's timing is not dominated by model compilation
            _ = try? await worker.transcribe(audio: [Float](repeating: 0.01, count: 16000))
            return { samples, _, icao in
                let context = icao.flatMap { AirportCatalog.byIcao[$0.uppercased()] }.flatMap { ATCContext.make(for: $0) }
                if let icao, let context, !loggedContexts.contains(icao) {
                    loggedContexts.insert(icao)
                    log("[bench] \(icao) context: \(context.facilityNames) | prompt: \(context.prompt)")
                }
                return try await worker.transcribe(audio: samples, context: context) ?? ""
            }
        default:
            throw NSError(domain: "Benchmark", code: 2, userInfo: [NSLocalizedDescriptionKey: "unknown engine \(name)"])
        }
    }

    /// Replays a recorded feed (16 kHz WAV) through the live path: the app's capturer, in
    /// 1.5 s bursts like the network delivers them, then Whisper and the speaker labeler.
    /// Writes one line per transmission so segmentation and labels can be checked by ear.
    ///
    ///   LiveATC --benchmark --replay feed.wav --airport KJFK --out conversation.txt
    private static func replay(path: String, args: [String]) async -> Int32 {
        guard let outPath = arg("--out", args) else {
            log("usage: LiveATC --benchmark --replay feed.wav --out out.txt [--airport ICAO] [--no-asr] [--save-audio DIR]")
            return 2
        }
        do {
            // Fed at the file's own rate, as the player would (LiveATC feeds are 8-22 kHz).
            let (samples, rate) = try loadWav(path)
            let icao = arg("--airport", args)?.uppercased()
            let airport = icao.flatMap { AirportCatalog.byIcao[$0] }
            let feed = ATCFeed(name: "replay", mount: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)
            let capturer = AudioTranscriptionCapturer(channel: .comm1)
            capturer.setStation(feed: feed, airport: airport)
            let base = Date(timeIntervalSince1970: 0)
            nonisolated(unsafe) var fed = 0
            capturer.clock = { base.addingTimeInterval(Double(fed) / rate) }
            nonisolated(unsafe) var segments: [SpeechSegment] = []
            capturer.onSegmentReady = { segments.append($0) }
            let burst = 24000
            var pos = 0
            while pos < samples.count {
                let end = min(samples.count, pos + burst)
                fed = end
                capturer.processAudio(samples: Array(samples[pos..<end]), sampleRate: rate, channels: 1)
                pos = end
            }
            capturer.flushAndReset()
            log("[replay] \(segments.count) transmissions from \(String(format: "%.0f", Double(samples.count) / rate)) s of audio")
            // --save-audio <dir>: write each transmission's replay audio, as the scrollback keeps it.
            if let dir = arg("--save-audio", args) {
                try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                for seg in segments {
                    let name = String(format: "%07.2f.wav", seg.timestamp.timeIntervalSince(base))
                    let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: seg.playbackRate, channels: 1, interleaved: false)!
                    let file = try AVAudioFile(forWriting: URL(fileURLWithPath: dir).appendingPathComponent(name), settings: fmt.settings)
                    let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(seg.playbackAudio.count))!
                    buf.frameLength = buf.frameCapacity
                    for (i, s) in seg.playbackAudio.enumerated() { buf.floatChannelData![0][i] = s }
                    try file.write(from: buf)
                    if #available(macOS 15, *) { file.close() } // flush the last partial block now
                }
            }

            // --reuse <earlier replay output>: take the text from there (tuning the labeler
            // without running Whisper again); matched by start time.
            var reused: [String: String] = [:]
            if let prev = arg("--reuse", args) {
                for line in try String(contentsOfFile: prev, encoding: .utf8).split(separator: "\n") {
                    let start = line.prefix(7).trimmingCharacters(in: .whitespaces)
                    guard let bar = line.range(of: " | ") else { continue }
                    var text = String(line[bar.upperBound...])
                    if let paren = text.range(of: "  (", options: .backwards) { text = String(text[..<paren.lowerBound]) }
                    reused[start] = text
                }
            }
            let worker = WhisperWorker()
            let asr = !args.contains("--no-asr") && reused.isEmpty
            if asr { try await worker.initializeModel(onProgress: { _ in }) }
            let context = ATCContext.make(for: airport)
            let labeler = SpeakerLabeler()
            var lines: [String] = []
            for seg in segments {
                let t0 = CFAbsoluteTimeGetCurrent()
                let startKey = String(format: "%.2f", seg.timestamp.timeIntervalSince(base))
                let text = asr ? (try await worker.transcribe(audio: seg.audio, context: context) ?? "") : (reused[startKey] ?? "")
                let dt = CFAbsoluteTimeGetCurrent() - t0
                let label = labeler.label(text: text, levelDb: seg.levelDb, feedKey: feed.id)
                let who = label.role?.rawValue ?? "?"
                let line = String(format: "%7.2f %5.2fs %6.1fdB %-12@ %-10@ text%+.1f audio%+.1f %-18@ | %@  (%.2fs)",
                                  seg.timestamp.timeIntervalSince(base), seg.duration, seg.levelDb,
                                  seg.boundary.rawValue as NSString, who as NSString, label.textScore, label.audioScore,
                                  (label.callsign ?? "-") as NSString, text as NSString, dt)
                log(line)
                lines.append(line)
            }
            try (lines.joined(separator: "\n") + "\n").write(toFile: outPath, atomically: true, encoding: .utf8)
            return 0
        } catch {
            log("[replay] failed: \(error)")
            return 1
        }
    }

    private static func ensureSpeechAuthorization() async throws {
        let status: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
        }
        guard status == .authorized else {
            throw NSError(domain: "Benchmark", code: 4, userInfo: [NSLocalizedDescriptionKey: "Speech recognition not authorized (\(status.rawValue))"])
        }
    }

    static func loadWav(_ path: String) throws -> ([Float], Double) {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let format = file.processingFormat
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else { return ([], format.sampleRate) }
        try file.read(into: buf)
        guard let ch = buf.floatChannelData else { return ([], format.sampleRate) }
        return (Array(UnsafeBufferPointer(start: ch[0], count: Int(buf.frameLength))), format.sampleRate)
    }

    static func loadWav16k(_ path: String) throws -> [Float] {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let format = file.processingFormat
        guard format.sampleRate == 16000 else {
            throw NSError(domain: "Benchmark", code: 5, userInfo: [NSLocalizedDescriptionKey: "\(path): expected 16 kHz, got \(format.sampleRate)"])
        }
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else { return [] }
        try file.read(into: buf)
        guard let ch = buf.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: ch[0], count: Int(buf.frameLength)))
    }
}

/// Mirrors AppleSpeechChannelWorker's request configuration, fed from a clip
/// in 100 ms chunks the way the live capturer feeds it.
private enum AppleFileRecognizer {
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        func fire() -> Bool { lock.lock(); defer { lock.unlock() }; if fired { return false }; fired = true; return true }
    }

    static func transcribe(samples: [Float], icao: String?, useContext: Bool, onDevice: Bool) async throws -> String {
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), rec.isAvailable else {
            throw NSError(domain: "Benchmark", code: 6, userInfo: [NSLocalizedDescriptionKey: "SFSpeechRecognizer unavailable"])
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = false
        request.addsPunctuation = false
        if onDevice { request.requiresOnDeviceRecognition = true }
        if useContext {
            let airport = icao.map { Airport(icao: $0, name: "", city: "", country: "") }
            request.contextualStrings = ATCPhraseology.contextualStrings(for: nil, airport: airport)
        }
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        let chunk = 1600
        var i = 0
        while i < samples.count {
            let n = min(chunk, samples.count - i)
            let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
            buf.frameLength = AVAudioFrameCount(n)
            _ = samples.withUnsafeBufferPointer { p in
                memcpy(buf.floatChannelData![0], p.baseAddress! + i, n * MemoryLayout<Float>.size)
            }
            request.append(buf)
            i += n
        }
        request.endAudio()

        return try await run(rec, request)
    }

    static func transcribeURL(url: URL, icao: String?) async throws -> String {
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), rec.isAvailable else {
            throw NSError(domain: "Benchmark", code: 6, userInfo: [NSLocalizedDescriptionKey: "SFSpeechRecognizer unavailable"])
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        request.addsPunctuation = false
        let airport = icao.map { Airport(icao: $0, name: "", city: "", country: "") }
        request.contextualStrings = ATCPhraseology.contextualStrings(for: nil, airport: airport)
        return try await run(rec, request)
    }

    private static func run(_ rec: SFSpeechRecognizer, _ request: SFSpeechRecognitionRequest) async throws -> String {
        let once = Once()
        return try await withCheckedThrowingContinuation { cont in
            _ = rec.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    if once.fire() { cont.resume(returning: result.bestTranscription.formattedString) }
                } else if let error {
                    // "No speech detected" (1110) is a valid empty result, not a failure
                    if once.fire() {
                        let ns = error as NSError
                        if ns.code == 1110 || ns.code == 203 { cont.resume(returning: "") } else { cont.resume(throwing: error) }
                    }
                }
            }
        }
    }
}

#if compiler(>=6.2)
@available(macOS 26.0, *)
private enum AnalyzerRecognizer {
    static let locale = Locale(identifier: "en-US")

    static func prepare(dictation: Bool) async throws {
        let module: any SpeechModule = dictation
            ? DictationTranscriber(locale: locale, preset: .shortDictation)
            : SpeechTranscriber(locale: locale, preset: .transcription)
        if let req = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await req.downloadAndInstall()
        }
    }

    static func transcribe(url: URL, icao: String?, dictation: Bool) async throws -> String {
        let file = try AVAudioFile(forReading: url)
        if dictation {
            let t = DictationTranscriber(locale: locale, preset: .shortDictation)
            let analyzer = SpeechAnalyzer(modules: [t])
            let ctx = AnalysisContext()
            let airport = icao.map { Airport(icao: $0, name: "", city: "", country: "") }
            ctx.contextualStrings[AnalysisContext.ContextualStringsTag("atc")] =
                ATCPhraseology.contextualStrings(for: nil, airport: airport)
            try await analyzer.setContext(ctx)
            async let text = t.results.reduce(into: "") { acc, r in acc += String(r.text.characters) }
            if let last = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return try await text
        } else {
            let t = SpeechTranscriber(locale: locale, preset: .transcription)
            let analyzer = SpeechAnalyzer(modules: [t])
            async let text = t.results.reduce(into: "") { acc, r in acc += String(r.text.characters) }
            if let last = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return try await text
        }
    }
}
#endif
