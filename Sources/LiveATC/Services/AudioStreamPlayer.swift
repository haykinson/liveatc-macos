import Foundation
import AudioToolbox
import AppKit
import Combine
import Network
import os

private let streamLog = Logger(subsystem: "com.liveatc.macos", category: "stream")

private struct AudioConverterUserData {
    var data: UnsafeRawPointer
    var bytes: UInt32
    var packets: UInt32
    var desc: UnsafeMutablePointer<AudioStreamPacketDescription>
    var channels: UInt32
    var done: Bool
}

/// Why a stream connection ended. The engine never retries by itself; it reports
/// the failure and the owner decides when to call `reconnect()`.
enum StreamFailure: Sendable, Equatable {
    case http(Int)
    case stalled
    case closedByServer
    case network(String)

    var message: String {
        switch self {
        case .http(404): return "Feed offline"
        case .http(let code): return "Server returned HTTP \(code)"
        case .stalled: return "Stream stalled"
        case .closedByServer: return "Connection closed by server"
        case .network(let msg): return msg
        }
    }
}

enum StreamEngineEvent: Sendable {
    /// The HTTP connection is delivering audio bytes.
    case connected
    /// Audio is coming out of the speakers.
    case audible
    /// The output queue ran dry (network gap or reconnect) and is refilling.
    case silent
}

/// Low-latency CoreAudio streaming engine for LiveATC MP3 streams (mono & stereo):
/// URLSession -> AudioFileStream -> AudioConverter (MP3 -> Float32) -> AudioQueue.
///
/// Built so that a dropped connection is not an audible event: the AudioQueue and
/// whatever audio it has queued outlive the HTTP connection. `reconnect()` only
/// replaces the connection and the MP3 parser, and the replayed burst Icecast sends
/// on connect is trimmed against the bytes already played, so audio continues where
/// it left off. If the queue does run dry it pauses and refills a cushion before
/// resuming, instead of stuttering on every late network chunk.
///
/// All state is owned by `workQueue`; URLSession delegate callbacks run on it too.
final class LiveAudioQueuePlayer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    // Seconds of audio queued before playback first starts, and before it resumes
    // after the queue ran dry. LiveATC sends ~1.4 s chunks every 1-2 s.
    private static let startThreshold: Double = 0.8
    private static let rebufferThreshold: Double = 2.0
    // Drop incoming audio above this much queued, so latency can't grow without bound.
    private static let maxQueuedSeconds: Double = 12.0
    // No bytes for this long means the connection is dead even if TCP hasn't noticed.
    private static let stallTimeout: TimeInterval = 6.0
    private static let connectTimeout: TimeInterval = 15.0
    // Raw stream bytes remembered to detect replayed audio after a reconnect.
    private static let historyLimit = 32 * 1024

    private let tag: String
    private let workQueue: DispatchQueue
    private var session: URLSession?

    /// A new ephemeral session per connection, so every connection uses HTTP/2.
    /// LiveATC's servers advertise HTTP/3 (alt-svc), and a session that has seen that
    /// header (or a shared/default one, which persists it across launches) switches to
    /// QUIC, where the server stops sending audio after ~30 s. A fresh ephemeral
    /// session has no alt-svc memory and stays on HTTP/2, which streams indefinitely.
    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 86400 * 30
        config.waitsForConnectivity = false // fail fast; the owner retries and watches the network
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        let ops = OperationQueue()
        ops.maxConcurrentOperationCount = 1
        ops.underlyingQueue = workQueue
        return URLSession(configuration: config, delegate: self, delegateQueue: ops)
    }

    // workQueue state
    private var url: URL?
    private var task: URLSessionDataTask?
    private var audioFileStreamID: AudioFileStreamID?
    private var audioConverter: AudioConverterRef?
    private var channels: UInt32 = 1
    private var sampleRate: Double = 22050
    private var framesPerPacket: UInt32 = 576
    private var queueRunning = false
    private var everStarted = false
    private var connectionStart = Date.distantPast
    private var lastByteTime = Date.distantPast
    private var gotBytes = false
    private var watchdog: DispatchSourceTimer?
    private var history = Data()
    private var pendingOverlap: Data?
    private var currentVolume: Float = 0.85
    private var currentPan: Float = 0.0

    // Shared with the main thread (meter) and the AudioQueue thread (buffer callback).
    private var lock = os_unfair_lock_s()
    private var audioQueue: AudioQueueRef?
    private var queuedFrames: Int = 0
    private var isPlaying = false
    private var lastVoiceTime = Date.distantPast
    private var smoothedLevel: Float = 0.0

    var onEvent: (@Sendable (StreamEngineEvent) -> Void)?
    var onError: (@Sendable (StreamFailure) -> Void)?
    var onMetadata: (@Sendable (String) -> Void)?
    var onAudioSamples: (@Sendable ([Float], Double, Int) -> Void)?

    init(tag: String) {
        self.tag = tag
        self.workQueue = DispatchQueue(label: "com.liveatc.stream.\(tag)", qos: .userInteractive)
        super.init()
    }

    // MARK: - Public API (any thread)

    /// Start from scratch: drops any queued audio.
    func start(url: URL, volume: Float, pan: Float) {
        workQueue.async {
            self.teardown()
            self.currentVolume = volume
            self.currentPan = pan
            self.url = url
            streamLog.notice("[\(self.tag, privacy: .public)] start \(url.absoluteString, privacy: .public)")
            self.openConnection(trimReplay: false)
            self.startWatchdog()
        }
    }

    /// Replace the HTTP connection, keeping queued audio playing.
    func reconnect() {
        workQueue.async {
            guard self.url != nil else { return }
            self.openConnection(trimReplay: true)
        }
    }

    /// Stop and release everything. Synchronous, so the caller can rely on no more samples arriving.
    func stop() {
        workQueue.sync { self.teardown() }
    }

    func setVolume(_ vol: Float) {
        workQueue.async {
            self.currentVolume = vol
            if let q = self.audioQueue { AudioQueueSetParameter(q, kAudioQueueParam_Volume, vol) }
        }
    }

    func setPan(_ p: Float) {
        workQueue.async {
            self.currentPan = p
            // kAudioQueueParam_Pan is inverted on macOS output: negate so -1 is left, +1 is right.
            if let q = self.audioQueue { AudioQueueSetParameter(q, kAudioQueueParam_Pan, -p) }
        }
    }

    // MARK: - Connection

    private func openConnection(trimReplay: Bool) {
        guard let url = url else { return }
        closeConnection()
        openParser()
        if let c = audioConverter { AudioConverterReset(c) }
        pendingOverlap = (trimReplay && history.count >= 256) ? Data() : nil
        if !trimReplay { history.removeAll(keepingCapacity: true) }

        var req = URLRequest(url: url)
        req.setValue("LiveATC-macOS/1.0", forHTTPHeaderField: "User-Agent")
        connectionStart = Date()
        lastByteTime = connectionStart
        gotBytes = false
        let sess = makeSession()
        session = sess
        let t = sess.dataTask(with: req)
        task = t
        t.resume()
    }

    private func closeConnection() {
        task?.cancel()
        task = nil
        session?.invalidateAndCancel()
        session = nil
        pendingOverlap = nil
        if let s = audioFileStreamID {
            AudioFileStreamClose(s)
            audioFileStreamID = nil
        }
    }

    private func fail(_ failure: StreamFailure) {
        streamLog.notice("[\(self.tag, privacy: .public)] connection lost: \(failure.message, privacy: .public) after \(Int(Date().timeIntervalSince(self.connectionStart)))s, \(String(format: "%.1f", self.queuedSeconds()), privacy: .public)s audio queued")
        closeConnection()
        onError?(failure)
    }

    private func startWatchdog() {
        watchdog?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: workQueue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.checkStall() }
        timer.resume()
        watchdog = timer
    }

    private func checkStall() {
        guard task != nil else { return }
        let idle = Date().timeIntervalSince(lastByteTime)
        if idle > (gotBytes ? Self.stallTimeout : Self.connectTimeout) {
            fail(.stalled)
        }
    }

    private func teardown() {
        watchdog?.cancel()
        watchdog = nil
        closeConnection()
        url = nil
        history.removeAll()
        teardownAudio()
        everStarted = false
    }

    private func teardownAudio() {
        os_unfair_lock_lock(&lock)
        let q = audioQueue
        audioQueue = nil
        isPlaying = false
        smoothedLevel = 0
        lastVoiceTime = .distantPast
        os_unfair_lock_unlock(&lock)
        if let q = q {
            AudioQueueStop(q, true)
            AudioQueueDispose(q, true)
        }
        os_unfair_lock_lock(&lock)
        queuedFrames = 0
        os_unfair_lock_unlock(&lock)
        queueRunning = false
        if let c = audioConverter {
            AudioConverterDispose(c)
            audioConverter = nil
        }
    }

    // MARK: - URLSessionDataDelegate (on workQueue)

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var redirectedRequest = request
        redirectedRequest.setValue("LiveATC-macOS/1.0", forHTTPHeaderField: "User-Agent")
        completionHandler(redirectedRequest)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard dataTask === task else { completionHandler(.cancel); return }
        if let http = response as? HTTPURLResponse {
            if http.statusCode != 200 {
                completionHandler(.cancel)
                fail(.http(http.statusCode))
                return
            }
            if let icyName = http.value(forHTTPHeaderField: "icy-name") {
                onMetadata?(icyName)
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard dataTask === task, !data.isEmpty else { return }
        lastByteTime = Date()
        if !gotBytes {
            gotBytes = true
            streamLog.notice("[\(self.tag, privacy: .public)] connected in \(String(format: "%.2f", Date().timeIntervalSince(self.connectionStart)), privacy: .public)s")
            onEvent?(.connected)
            if pendingOverlap != nil {
                // The replayed burst arrives at once; stop looking for overlap shortly after.
                workQueue.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    guard let self = self, self.task === dataTask else { return }
                    self.resolveOverlap(final: true)
                }
            }
        }
        if pendingOverlap != nil {
            pendingOverlap?.append(data)
            resolveOverlap(final: false)
        } else {
            feed(data)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        let protos = metrics.transactionMetrics.map { "\($0.request.url?.host ?? "?")=\($0.networkProtocolName ?? "?")" }
        streamLog.notice("[\(self.tag, privacy: .public)] connection protocols: \(protos.joined(separator: " "), privacy: .public)")
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === self.task else { return }
        if let err = error as? URLError, err.code == .cancelled { return }
        if let error = error {
            fail(.network(error.localizedDescription))
        } else {
            fail(.closedByServer)
        }
    }

    // MARK: - Replay trimming

    /// On connect Icecast replays a few seconds of recent audio. Find where the bytes we
    /// already played end inside that burst and skip up to there.
    private func resolveOverlap(final: Bool) {
        guard let pending = pendingOverlap else { return }
        if let skip = Self.overlapEnd(history: history, incoming: pending) {
            pendingOverlap = nil
            streamLog.notice("[\(self.tag, privacy: .public)] reconnect: skipped \(skip) replayed bytes of \(pending.count)")
            if skip < pending.count { feed(pending.subdata(in: skip..<pending.count)) }
        } else if final || pending.count > 64 * 1024 {
            pendingOverlap = nil
            streamLog.notice("[\(self.tag, privacy: .public)] reconnect: no overlap with played audio (\(pending.count) bytes)")
            feed(pending)
        }
    }

    /// Returns the offset in `incoming` just past the end of the bytes it shares with the
    /// tail of `history`, or nil if no convincing overlap is found.
    static func overlapEnd(history: Data, incoming: Data) -> Int? {
        let h = [UInt8](history), p = [UInt8](incoming)
        let k = 64
        guard h.count >= k, p.count >= k else { return nil }
        let tail = Array(h[(h.count - k)...])
        var bestEnd = -1, bestLen = 0
        var end = k
        while end <= p.count {
            if p[end - 1] == tail[k - 1] && Array(p[(end - k)..<end]) == tail {
                // How far back does this candidate keep matching? The true position matches
                // all the way to the start of `incoming` (or the start of history); repeated
                // silence frames can match a little but not that far.
                var m = k
                while m < end && m < h.count && p[end - 1 - m] == h[h.count - 1 - m] { m += 1 }
                if m > bestLen { bestLen = m; bestEnd = end }
            }
            end += 1
        }
        guard bestEnd >= 0 else { return nil }
        let reachesStart = bestLen == bestEnd || bestLen == h.count
        return (reachesStart || bestLen >= 1024) ? bestEnd : nil
    }

    // MARK: - Decoding & playback (on workQueue)

    private func feed(_ data: Data) {
        history.append(data)
        if history.count > Self.historyLimit + 16 * 1024 {
            history.removeFirst(history.count - Self.historyLimit)
        }
        guard let s = audioFileStreamID else { return }
        _ = data.withUnsafeBytes { ptr in
            AudioFileStreamParseBytes(s, UInt32(data.count), ptr.baseAddress!, [])
        }
    }

    private func queuedSeconds() -> Double {
        os_unfair_lock_lock(&lock)
        let f = queuedFrames
        os_unfair_lock_unlock(&lock)
        return Double(f) / sampleRate
    }

    private func openParser() {
        let selfPtr = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        AudioFileStreamOpen(selfPtr, { clientData, streamID, propID, _ in
            guard propID == kAudioFileStreamProperty_DataFormat else { return }
            let engine = Unmanaged<LiveAudioQueuePlayer>.fromOpaque(clientData).takeUnretainedValue()
            var asbd = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            AudioFileStreamGetProperty(streamID, kAudioFileStreamProperty_DataFormat, &size, &asbd)
            engine.configureOutput(for: asbd)
        }, { clientData, numberBytes, numberPackets, inputData, packetDescriptions in
            let engine = Unmanaged<LiveAudioQueuePlayer>.fromOpaque(clientData).takeUnretainedValue()
            guard let descriptions = packetDescriptions else { return }
            engine.decodeAndEnqueue(bytes: numberBytes, packets: numberPackets, data: inputData, descriptions: descriptions)
        }, kAudioFileMP3Type, &audioFileStreamID)
    }

    private func configureOutput(for asbd: AudioStreamBasicDescription) {
        let ch = max(1, asbd.mChannelsPerFrame)
        let rate = asbd.mSampleRate > 0 ? asbd.mSampleRate : 22050
        let fpp = asbd.mFramesPerPacket > 0 ? asbd.mFramesPerPacket : (rate < 32000 ? 576 : 1152)

        if audioQueue != nil {
            if ch == channels && rate == sampleRate { return } // same format: keep queue and its audio
            streamLog.notice("[\(self.tag, privacy: .public)] stream format changed, rebuilding output")
            teardownAudio()
        }
        channels = ch
        sampleRate = rate
        framesPerPacket = fpp

        var dst = AudioStreamBasicDescription()
        dst.mSampleRate = rate
        dst.mFormatID = kAudioFormatLinearPCM
        dst.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
        dst.mBytesPerPacket = 4 * ch
        dst.mFramesPerPacket = 1
        dst.mBytesPerFrame = 4 * ch
        dst.mChannelsPerFrame = ch
        dst.mBitsPerChannel = 32

        var srcCopy = asbd
        AudioConverterNew(&srcCopy, &dst, &audioConverter)

        let selfPtr = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        var q: AudioQueueRef?
        let err = AudioQueueNewOutput(&dst, { clientData, queue, buffer in
            let frames = Int(bitPattern: buffer.pointee.mUserData)
            AudioQueueFreeBuffer(queue, buffer)
            guard let clientData = clientData else { return }
            let engine = Unmanaged<LiveAudioQueuePlayer>.fromOpaque(clientData).takeUnretainedValue()
            engine.bufferPlayed(frames: frames, queue: queue)
        }, selfPtr, nil, nil, 0, &q)

        guard err == noErr, let queue = q else {
            streamLog.error("[\(self.tag, privacy: .public)] AudioQueueNewOutput failed: \(err)")
            return
        }
        var enableMetering: UInt32 = 1
        AudioQueueSetProperty(queue, kAudioQueueProperty_EnableLevelMetering, &enableMetering, UInt32(MemoryLayout<UInt32>.size))
        AudioQueueSetParameter(queue, kAudioQueueParam_Volume, currentVolume)
        AudioQueueSetParameter(queue, kAudioQueueParam_Pan, -currentPan)
        os_unfair_lock_lock(&lock)
        audioQueue = queue
        queuedFrames = 0
        os_unfair_lock_unlock(&lock)
        queueRunning = false
    }

    private func decodeAndEnqueue(bytes: UInt32, packets: UInt32, data: UnsafeRawPointer, descriptions: UnsafeMutablePointer<AudioStreamPacketDescription>) {
        guard let conv = audioConverter, let q = audioQueue else { return }

        if queuedSeconds() > Self.maxQueuedSeconds {
            streamLog.notice("[\(self.tag, privacy: .public)] over \(Int(Self.maxQueuedSeconds))s queued, dropping \(packets) packets")
            return
        }

        let ch = Int(channels)
        let totalFrames = Int(packets * framesPerPacket)
        var outBuf = [Float](repeating: 0, count: totalFrames * ch)
        var ioPackets = UInt32(totalFrames)
        var uData = AudioConverterUserData(data: data, bytes: bytes, packets: packets, desc: descriptions, channels: UInt32(ch), done: false)

        let status = outBuf.withUnsafeMutableBytes { rawBuf -> OSStatus in
            var bl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: UInt32(ch), mDataByteSize: UInt32(rawBuf.count), mData: rawBuf.baseAddress)
            )
            return AudioConverterFillComplexBuffer(conv, { _, ioNumberDataPackets, ioData, outDesc, inUserData in
                guard let uPtr = inUserData?.assumingMemoryBound(to: AudioConverterUserData.self) else { return -1 }
                if uPtr.pointee.done {
                    ioNumberDataPackets.pointee = 0
                    return 100 // out of data for this call
                }
                ioNumberDataPackets.pointee = uPtr.pointee.packets
                ioData.pointee.mNumberBuffers = 1
                ioData.pointee.mBuffers.mData = UnsafeMutableRawPointer(mutating: uPtr.pointee.data)
                ioData.pointee.mBuffers.mDataByteSize = uPtr.pointee.bytes
                ioData.pointee.mBuffers.mNumberChannels = uPtr.pointee.channels
                if let od = outDesc { od.pointee = uPtr.pointee.desc }
                uPtr.pointee.done = true
                return noErr
            }, &uData, &ioPackets, &bl, nil)
        }
        guard (status == noErr || status == 100) && ioPackets > 0 else { return }

        let frames = Int(ioPackets)
        let byteCount = UInt32(frames * ch * 4)
        var bufferRef: AudioQueueBufferRef?
        guard AudioQueueAllocateBuffer(q, byteCount, &bufferRef) == noErr, let buf = bufferRef else { return }
        buf.pointee.mAudioDataByteSize = byteCount
        buf.pointee.mUserData = UnsafeMutableRawPointer(bitPattern: frames)
        outBuf.withUnsafeBytes { raw in
            _ = memcpy(buf.pointee.mAudioData, raw.baseAddress!, Int(byteCount))
        }
        os_unfair_lock_lock(&lock)
        queuedFrames += frames
        let queued = Double(queuedFrames) / sampleRate
        os_unfair_lock_unlock(&lock)
        AudioQueueEnqueueBuffer(q, buf, 0, nil)

        onAudioSamples?(Array(outBuf[0..<(frames * ch)]), sampleRate, ch)

        if !queueRunning {
            let threshold = everStarted ? Self.rebufferThreshold : Self.startThreshold
            if queued >= threshold {
                AudioQueueStart(q, nil)
                queueRunning = true
                if everStarted {
                    streamLog.notice("[\(self.tag, privacy: .public)] resumed with \(String(format: "%.1f", queued), privacy: .public)s queued")
                }
                everStarted = true
                os_unfair_lock_lock(&lock)
                isPlaying = true
                os_unfair_lock_unlock(&lock)
                onEvent?(.audible)
            }
        }
    }

    /// AudioQueue thread: a buffer finished playing.
    private func bufferPlayed(frames: Int, queue: AudioQueueRef) {
        os_unfair_lock_lock(&lock)
        queuedFrames = max(0, queuedFrames - frames)
        let dry = queuedFrames == 0 && audioQueue == queue
        os_unfair_lock_unlock(&lock)
        if dry {
            workQueue.async { [weak self] in self?.handleUnderrun(queue: queue) }
        }
    }

    private func handleUnderrun(queue: AudioQueueRef) {
        os_unfair_lock_lock(&lock)
        let stillDry = queuedFrames == 0 && audioQueue == queue
        if stillDry { isPlaying = false }
        os_unfair_lock_unlock(&lock)
        guard stillDry, queueRunning else { return }
        // Pause rather than run dry: an empty running queue plays late chunks the moment
        // they land, leaving no cushion, so every later network hiccup is another gap.
        AudioQueuePause(queue)
        queueRunning = false
        streamLog.notice("[\(self.tag, privacy: .public)] output ran dry (\(self.task == nil ? "reconnecting" : "network gap", privacy: .public)), refilling")
        onEvent?(.silent)
    }

    // MARK: - Metering (main thread)

    func currentLevel() -> (level: Float, isTransmitting: Bool) {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard let q = audioQueue, isPlaying else { return (0.0, false) }

        let n = Int(channels)
        var meterState = [AudioQueueLevelMeterState](repeating: AudioQueueLevelMeterState(), count: n)
        var size = UInt32(MemoryLayout<AudioQueueLevelMeterState>.size * n)
        guard AudioQueueGetProperty(q, kAudioQueueProperty_CurrentLevelMeterDB, &meterState, &size) == noErr else {
            return (0.0, false)
        }
        let maxPeak = meterState.map(\.mPeakPower).max() ?? -160.0

        // Airband audio: digital silence / squelch floor is < -55 dB,
        // speech transmissions range from -38 dB to -3 dB.
        let isVoice = maxPeak > -48.0
        if isVoice {
            lastVoiceTime = Date()
            let target = max(0.35, min(1.0, 0.35 + (maxPeak + 48.0) / 40.0 * 0.65))
            smoothedLevel = smoothedLevel * 0.35 + target * 0.65
        } else if Date().timeIntervalSince(lastVoiceTime) < 0.45 {
            smoothedLevel = max(0.25, smoothedLevel * 0.90)
        } else {
            smoothedLevel = max(0.0, smoothedLevel * 0.65 - 0.05)
        }
        let active = isVoice || Date().timeIntervalSince(lastVoiceTime) < 0.45
        return (smoothedLevel, active)
    }
}

@MainActor
public class AudioStreamPlayer: ObservableObject {
    public let channel: RadioChannel
    
    @Published public private(set) var status: StreamStatus = .stopped
    @Published public private(set) var currentFeed: ATCFeed?
    @Published public private(set) var currentAirport: Airport?
    
    @Published public var volume: Float = 0.85 {
        didSet {
            engine.setVolume(isMuted ? 0 : volume)
        }
    }
    
    @Published public var isMuted: Bool = false {
        didSet {
            engine.setVolume(isMuted ? 0 : volume)
        }
    }
    
    @Published public var pan: Float = 0.0 { // -1.0 (Left) to +1.0 (Right)
        didSet {
            engine.setPan(pan)
        }
    }
    
    @Published public private(set) var streamMetadata: String?
    @Published public private(set) var audioLevel: Float = 0.0
    @Published public private(set) var isTransmitting: Bool = false
    @Published public private(set) var elapsedPlaybackTime: TimeInterval = 0
    @Published public private(set) var connectionRetries: Int = 0
    
    private let engine: LiveAudioQueuePlayer
    private let transcriptionCapturer: AudioTranscriptionCapturer
    private var visualizerTimer: Timer?
    private var elapsedTimer: Timer?
    private var reconnectWorkItem: DispatchWorkItem?
    
    // Playback session state. `wantsPlayback` is the user's intent: while it is set the
    // player keeps reconnecting, however long the feed or the network is down.
    private var wantsPlayback = false
    private var audible = false
    private var everAudible = false
    private var linkFailure: StreamFailure?
    private var connectedAt: Date?
    private let pathMonitor = NWPathMonitor()
    private var lastPathSatisfied = true
    private var wakeObserver: NSObjectProtocol?
    
    public init(channel: RadioChannel) {
        self.channel = channel
        self.engine = LiveAudioQueuePlayer(tag: channel.rawValue)
        self.transcriptionCapturer = AudioTranscriptionCapturer(channel: channel)
        
        self.transcriptionCapturer.onSegmentReady = { segment in
            TranscriptionService.shared.enqueueSpeechSegment(segment)
        }
        
        let capturer = self.transcriptionCapturer
        engine.onAudioSamples = { [weak capturer] samples, sampleRate, channels in
            capturer?.processAudio(samples: samples, sampleRate: sampleRate, channels: channels)
        }
        
        engine.onEvent = { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleEngineEvent(event)
            }
        }
        
        engine.onError = { [weak self] failure in
            Task { @MainActor [weak self] in
                self?.handleStreamFailure(failure)
            }
        }
        
        engine.onMetadata = { [weak self] meta in
            Task { @MainActor [weak self] in
                self?.streamMetadata = meta
            }
        }
        
        // A connection that survives sleep is dead anyway, and one opened while the
        // network was down needs a retry as soon as it is back: don't wait for backoff.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reconnectNow(reason: "system woke")
            }
        }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let cameBack = satisfied && !self.lastPathSatisfied
                self.lastPathSatisfied = satisfied
                if cameBack { self.reconnectNow(reason: "network back") }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "com.liveatc.path.\(channel.rawValue)"))
    }
    
    public func play(feed: ATCFeed, airport: Airport? = nil) {
        stop()
        
        self.currentFeed = feed
        self.currentAirport = airport
        self.connectionRetries = 0
        self.elapsedPlaybackTime = 0
        self.streamMetadata = nil
        self.transcriptionCapturer.setStation(feed: feed, airport: airport)
        
        guard let url = URL(string: feed.streamUrl) else {
            self.status = .error("Invalid stream URL")
            return
        }
        
        wantsPlayback = true
        audible = false
        everAudible = false
        linkFailure = nil
        connectedAt = nil
        updateStatus()
        let effVol = isMuted ? 0.0 : volume
        engine.start(url: url, volume: effVol, pan: pan)
    }
    
    public func tune(feed: ATCFeed, airport: Airport? = nil) {
        stop()
        self.currentFeed = feed
        self.currentAirport = airport
        self.status = .stopped
        self.connectionRetries = 0
        self.elapsedPlaybackTime = 0
        self.streamMetadata = nil
        self.transcriptionCapturer.setStation(feed: feed, airport: airport)
    }
    
    public func pause() {
        stop()
    }
    
    public func resume() {
        guard let feed = currentFeed else { return }
        play(feed: feed, airport: currentAirport)
    }
    
    public func stop() {
        wantsPlayback = false
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        
        engine.stop()
        // after the engine stops, so its last samples are included
        transcriptionCapturer.flushAndReset()
        
        audible = false
        linkFailure = nil
        status = .stopped
        stopVisualizerTimer()
        stopElapsedTimer()
        audioLevel = 0.0
        isTransmitting = false
    }
    
    public func clear() {
        stop()
        transcriptionCapturer.clearStation()
        transcriptionCapturer.reset()
        self.currentFeed = nil
        self.currentAirport = nil
        self.streamMetadata = nil
        self.elapsedPlaybackTime = 0
    }
    
    public func togglePlayPause() {
        if status.isStreaming {
            pause()
        } else if currentFeed != nil {
            resume()
        }
    }
    
    // MARK: - Connection lifecycle
    
    private func handleEngineEvent(_ event: StreamEngineEvent) {
        guard wantsPlayback else { return }
        switch event {
        case .connected:
            linkFailure = nil
            connectedAt = Date()
        case .audible:
            audible = true
            if !everAudible {
                everAudible = true
                startElapsedTimer()
            }
            startVisualizerTimer()
        case .silent:
            audible = false
        }
        updateStatus()
    }
    
    private func handleStreamFailure(_ failure: StreamFailure) {
        guard wantsPlayback, currentFeed != nil else { return }
        // A connection that delivered audio for a while was healthy: start backoff over.
        if let since = connectedAt, Date().timeIntervalSince(since) > 30 {
            connectionRetries = 0
        }
        connectedAt = nil
        linkFailure = failure
        connectionRetries += 1
        
        // First retry is immediate, so a dropped connection is usually replaced before the
        // queued audio runs out. Then back off: 1, 2, 4, 8, 15 s (an offline feed up to 30 s).
        let n = connectionRetries
        let cap: Double = failure == .http(404) ? 30 : 15
        let delay = n == 1 ? 0 : min(cap, pow(2.0, Double(n - 2)))
        scheduleReconnect(after: delay)
        updateStatus()
    }
    
    private func scheduleReconnect(after delay: TimeInterval) {
        reconnectWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self = self, self.wantsPlayback else { return }
                self.reconnectWorkItem = nil
                self.engine.reconnect()
            }
        }
        reconnectWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    
    /// Reconnect right away, skipping any backoff wait (wake from sleep, network change).
    private func reconnectNow(reason: String) {
        guard wantsPlayback else { return }
        connectionRetries = 0
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        engine.reconnect()
    }
    
    private func updateStatus() {
        guard wantsPlayback else { return }
        if audible {
            status = .playing
        } else if let failure = linkFailure {
            status = .reconnecting(failure == .http(404) ? "Feed offline" : "Reconnecting")
        } else if everAudible {
            status = .buffering
        } else {
            status = .connecting
        }
    }
    
    // MARK: - Visualizer & Elapsed Timers
    private func startVisualizerTimer() {
        visualizerTimer?.invalidate()
        visualizerTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateAudioMeter()
            }
        }
    }
    
    private func stopVisualizerTimer() {
        visualizerTimer?.invalidate()
        visualizerTimer = nil
        audioLevel = 0.0
        isTransmitting = false
    }
    
    private func startElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.elapsedPlaybackTime += 1
            }
        }
    }
    
    private func stopElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
    }
    
    private func updateAudioMeter() {
        guard status == .playing else {
            audioLevel = 0.0
            isTransmitting = false
            return
        }
        
        let (level, isTx) = engine.currentLevel()
        self.audioLevel = level
        self.isTransmitting = isTx
    }
}
