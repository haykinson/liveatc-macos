import Foundation
import AudioToolbox
import Combine
import os

private struct AudioConverterUserData {
    var data: UnsafeRawPointer
    var bytes: UInt32
    var packets: UInt32
    var desc: UnsafeMutablePointer<AudioStreamPacketDescription>
    var channels: UInt32
    var done: Bool
}

/// Low-latency CoreAudio AudioQueue streaming engine for LiveATC MP3 streams (mono & stereo).
/// Directly decodes MP3 to PCM and plays via AudioQueue with zero-lag hardware VU level metering.
final class LiveAudioQueuePlayer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var audioFileStreamID: AudioFileStreamID?
    private var audioConverter: AudioConverterRef?
    private var audioQueue: AudioQueueRef?
    private var channels: UInt32 = 1
    private var sampleRate: Double = 22050
    private var framesPerPacket: UInt32 = 576
    
    private var session: URLSession?
    private var task: URLSessionDataTask?
    
    private var lock = os_unfair_lock_s()
    private var lastVoiceTime = Date.distantPast
    private var smoothedLevel: Float = 0.0
    private var isPlaying = false
    private var hasStarted = false
    private var bufferedPackets: UInt32 = 0
    private var currentVolume: Float = 0.85
    private var currentPan: Float = 0.0
    
    var onStreamReady: (@Sendable () -> Void)?
    var onError: (@Sendable (String) -> Void)?
    var onMetadata: (@Sendable (String) -> Void)?
    var onAudioSamples: (@Sendable ([Float], Double, Int) -> Void)?
    
    func start(url: URL, volume: Float, pan: Float) {
        stop()
        
        self.currentVolume = volume
        self.currentPan = pan
        self.isPlaying = false
        self.hasStarted = false
        self.bufferedPackets = 0
        
        let selfPtr = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        AudioFileStreamOpen(selfPtr, { clientData, streamID, propID, flags in
            let engine = Unmanaged<LiveAudioQueuePlayer>.fromOpaque(clientData).takeUnretainedValue()
            if propID == kAudioFileStreamProperty_DataFormat {
                var asbd = AudioStreamBasicDescription()
                var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
                AudioFileStreamGetProperty(streamID, kAudioFileStreamProperty_DataFormat, &size, &asbd)
                
                let ch = max(1, asbd.mChannelsPerFrame)
                engine.channels = ch
                engine.sampleRate = asbd.mSampleRate > 0 ? asbd.mSampleRate : 22050
                engine.framesPerPacket = asbd.mFramesPerPacket > 0 ? asbd.mFramesPerPacket : (engine.sampleRate < 32000 ? 576 : 1152)
                
                guard engine.audioQueue == nil else { return }
                
                var dst = AudioStreamBasicDescription()
                dst.mSampleRate = engine.sampleRate
                dst.mFormatID = kAudioFormatLinearPCM
                dst.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
                dst.mBytesPerPacket = 4 * ch
                dst.mFramesPerPacket = 1
                dst.mBytesPerFrame = 4 * ch
                dst.mChannelsPerFrame = ch
                dst.mBitsPerChannel = 32
                
                var srcCopy = asbd
                AudioConverterNew(&srcCopy, &dst, &engine.audioConverter)
                
                var queueDesc = dst
                let qErr = AudioQueueNewOutput(&queueDesc, { clientData, queue, bufferRef in
                    AudioQueueFreeBuffer(queue, bufferRef)
                }, nil, nil, nil, 0, &engine.audioQueue)
                
                if qErr == noErr, let q = engine.audioQueue {
                    var enableMetering: UInt32 = 1
                    AudioQueueSetProperty(q, kAudioQueueProperty_EnableLevelMetering, &enableMetering, UInt32(MemoryLayout<UInt32>.size))
                    AudioQueueSetParameter(q, kAudioQueueParam_Volume, engine.currentVolume)
                    // Note: AudioQueue kAudioQueueParam_Pan is inverted on macOS playback output,
                    // so negate pan so negative (-1.0) maps to Left speaker and positive (+1.0) maps to Right speaker.
                    AudioQueueSetParameter(q, kAudioQueueParam_Pan, -engine.currentPan)
                }
            }
        }, { clientData, numberBytes, numberPackets, inputData, packetDescriptions in
            let engine = Unmanaged<LiveAudioQueuePlayer>.fromOpaque(clientData).takeUnretainedValue()
            guard let conv = engine.audioConverter, let descriptions = packetDescriptions, let q = engine.audioQueue else { return }
            let ch = Int(engine.channels)
            let totalFrames = Int(numberPackets * engine.framesPerPacket)
            var outBuf = [Float](repeating: 0, count: totalFrames * ch)
            var ioPackets = UInt32(totalFrames)
            
            var uData = AudioConverterUserData(
                data: inputData,
                bytes: numberBytes,
                packets: numberPackets,
                desc: descriptions,
                channels: UInt32(ch),
                done: false
            )
            
            let status = outBuf.withUnsafeMutableBytes { rawBuf -> OSStatus in
                var bl = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(ch),
                        mDataByteSize: UInt32(rawBuf.count),
                        mData: rawBuf.baseAddress
                    )
                )
                return AudioConverterFillComplexBuffer(
                    conv,
                    { _, ioNumberDataPackets, ioData, outDesc, inUserData in
                        guard let uPtr = inUserData?.assumingMemoryBound(to: AudioConverterUserData.self) else { return -1 }
                        if uPtr.pointee.done {
                            ioNumberDataPackets.pointee = 0
                            return 100 // Out of data indicator
                        }
                        ioNumberDataPackets.pointee = uPtr.pointee.packets
                        ioData.pointee.mNumberBuffers = 1
                        ioData.pointee.mBuffers.mData = UnsafeMutableRawPointer(mutating: uPtr.pointee.data)
                        ioData.pointee.mBuffers.mDataByteSize = uPtr.pointee.bytes
                        ioData.pointee.mBuffers.mNumberChannels = uPtr.pointee.channels
                        if let od = outDesc { od.pointee = uPtr.pointee.desc }
                        uPtr.pointee.done = true
                        return noErr
                    },
                    &uData,
                    &ioPackets,
                    &bl,
                    nil
                )
            }
            
            if (status == noErr || status == 100) && ioPackets > 0 {
                let byteCount = UInt32(ioPackets * UInt32(ch) * 4)
                var bufferRef: AudioQueueBufferRef?
                let allocErr = AudioQueueAllocateBuffer(q, byteCount, &bufferRef)
                if allocErr == noErr, let buf = bufferRef {
                    buf.pointee.mAudioDataByteSize = byteCount
                    outBuf.withUnsafeBytes { raw in
                        _ = memcpy(buf.pointee.mAudioData, raw.baseAddress!, Int(byteCount))
                    }
                    AudioQueueEnqueueBuffer(q, buf, 0, nil)
                    
                    let sampleCount = Int(ioPackets) * ch
                    if sampleCount > 0 && sampleCount <= outBuf.count {
                        let samplesSlice = Array(outBuf[0..<sampleCount])
                        engine.onAudioSamples?(samplesSlice, engine.sampleRate, ch)
                    }
                    
                    // Jitter Buffer: buffer at least ~300ms (12 packets) before starting playback
                    engine.bufferedPackets += numberPackets
                    if !engine.hasStarted && engine.bufferedPackets >= 12 {
                        engine.hasStarted = true
                        AudioQueueStart(q, nil)
                        os_unfair_lock_lock(&engine.lock)
                        engine.isPlaying = true
                        os_unfair_lock_unlock(&engine.lock)
                        engine.onStreamReady?()
                    } else if engine.hasStarted {
                        // Starvation recovery: restart queue if buffer underrun halted it
                        var isRunning: UInt32 = 0
                        var size = UInt32(MemoryLayout<UInt32>.size)
                        AudioQueueGetProperty(q, kAudioQueueProperty_IsRunning, &isRunning, &size)
                        if isRunning == 0 {
                            AudioQueueStart(q, nil)
                        }
                    }
                }
            }
        }, kAudioFileMP3Type, &audioFileStreamID)
        
        var req = URLRequest(url: url)
        req.setValue("LiveATC-macOS/1.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 60.0
        
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60.0
        config.timeoutIntervalForResource = 86400 * 30
        config.waitsForConnectivity = true
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        
        let sess = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = sess
        let t = sess.dataTask(with: req)
        self.task = t
        t.resume()
    }
    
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
        if let http = response as? HTTPURLResponse {
            if http.statusCode != 200 {
                onError?("Server returned HTTP \(http.statusCode)")
                completionHandler(.cancel)
                return
            }
            if let icyName = http.allHeaderFields["icy-name"] as? String ?? http.allHeaderFields["Icy-Name"] as? String {
                onMetadata?(icyName)
            }
        }
        completionHandler(.allow)
    }
    
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let s = audioFileStreamID else { return }
        _ = data.withUnsafeBytes { ptr in
            AudioFileStreamParseBytes(s, UInt32(data.count), ptr.baseAddress!, [])
        }
    }
    
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let err = error as? URLError, err.code == .cancelled {
            return
        }
        if let error = error {
            onError?(error.localizedDescription)
        } else {
            // Clean connection close by server -> trigger reconnect
            onError?("Stream connection closed by server")
        }
    }
    
    func setVolume(_ vol: Float) {
        currentVolume = vol
        if let q = audioQueue {
            AudioQueueSetParameter(q, kAudioQueueParam_Volume, vol)
        }
    }
    
    func setPan(_ p: Float) {
        currentPan = p
        if let q = audioQueue {
            // Note: AudioQueue kAudioQueueParam_Pan is inverted on macOS playback output,
            // so negate pan so negative (-1.0) maps to Left speaker and positive (+1.0) maps to Right speaker.
            AudioQueueSetParameter(q, kAudioQueueParam_Pan, -p)
        }
    }
    
    func currentLevel() -> (level: Float, isTransmitting: Bool) {
        os_unfair_lock_lock(&lock)
        guard let q = audioQueue, isPlaying else {
            os_unfair_lock_unlock(&lock)
            return (0.0, false)
        }
        
        var meterState = [AudioQueueLevelMeterState](repeating: AudioQueueLevelMeterState(), count: Int(channels))
        var size = UInt32(MemoryLayout<AudioQueueLevelMeterState>.size * Int(channels))
        let st = AudioQueueGetProperty(q, kAudioQueueProperty_CurrentLevelMeterDB, &meterState, &size)
        
        if st == noErr {
            var maxPeak: Float = -160.0
            for chState in meterState {
                if chState.mPeakPower > maxPeak { maxPeak = chState.mPeakPower }
            }
            
            // Airband audio: Digital carrier silence / squelch floor is < -55 dB
            // Active speech transmissions range from -38 dB to -3 dB
            let isVoice = maxPeak > -48.0
            if isVoice {
                lastVoiceTime = Date()
                let target = max(0.35, min(1.0, 0.35 + (maxPeak + 48.0) / 40.0 * 0.65))
                smoothedLevel = smoothedLevel * 0.35 + target * 0.65
            } else {
                let isHolding = Date().timeIntervalSince(lastVoiceTime) < 0.45
                if isHolding {
                    smoothedLevel = max(0.25, smoothedLevel * 0.90)
                } else {
                    smoothedLevel = max(0.0, smoothedLevel * 0.65 - 0.05)
                }
            }
            let active = isVoice || Date().timeIntervalSince(lastVoiceTime) < 0.45
            let retLevel = smoothedLevel
            os_unfair_lock_unlock(&lock)
            return (retLevel, active)
        }
        
        os_unfair_lock_unlock(&lock)
        return (0.0, false)
    }
    
    func stop() {
        task?.cancel()
        task = nil
        session?.invalidateAndCancel()
        session = nil
        
        hasStarted = false
        bufferedPackets = 0
        
        os_unfair_lock_lock(&lock)
        isPlaying = false
        smoothedLevel = 0.0
        lastVoiceTime = Date.distantPast
        os_unfair_lock_unlock(&lock)
        
        if let q = audioQueue {
            AudioQueueStop(q, true)
            AudioQueueDispose(q, true)
            audioQueue = nil
        }
        if let c = audioConverter {
            AudioConverterDispose(c)
            audioConverter = nil
        }
        if let s = audioFileStreamID {
            AudioFileStreamClose(s)
            audioFileStreamID = nil
        }
    }
    
    deinit {
        stop()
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
    
    private let engine = LiveAudioQueuePlayer()
    private let transcriptionCapturer: AudioTranscriptionCapturer
    private var visualizerTimer: Timer?
    private var elapsedTimer: Timer?
    private var reconnectWorkItem: DispatchWorkItem?
    
    public init(channel: RadioChannel) {
        self.channel = channel
        self.transcriptionCapturer = AudioTranscriptionCapturer(channel: channel)
        
        self.transcriptionCapturer.onSegmentReady = { segment in
            TranscriptionService.shared.enqueueSpeechSegment(segment)
        }
        self.transcriptionCapturer.onSpeechStarted = { [weak self] feed, airport in
            guard let self = self else { return }
            TranscriptionService.shared.handleSpeechStarted(channel: self.channel, feed: feed, airport: airport)
        }
        self.transcriptionCapturer.onAudioChunk = { [weak self] samples in
            guard let self = self else { return }
            TranscriptionService.shared.handleAudioChunk(channel: self.channel, samples: samples)
        }
        self.transcriptionCapturer.onSpeechEnded = { [weak self] in
            guard let self = self else { return }
            TranscriptionService.shared.handleSpeechEnded(channel: self.channel)
        }
        
        let capturer = self.transcriptionCapturer
        engine.onAudioSamples = { [weak capturer] samples, sampleRate, channels in
            capturer?.processAudio(samples: samples, sampleRate: sampleRate, channels: channels)
        }
        
        engine.onStreamReady = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.connectionRetries = 0
                self.status = .playing
                self.startVisualizerTimer()
                self.startElapsedTimer()
            }
        }
        
        engine.onError = { [weak self] errMsg in
            Task { @MainActor [weak self] in
                self?.handleStreamFailure(errorMsg: errMsg)
            }
        }
        
        engine.onMetadata = { [weak self] meta in
            Task { @MainActor [weak self] in
                self?.streamMetadata = meta
            }
        }
    }
    
    public func play(feed: ATCFeed, airport: Airport? = nil) {
        stop()
        
        self.currentFeed = feed
        self.currentAirport = airport
        self.status = .connecting
        self.connectionRetries = 0
        self.elapsedPlaybackTime = 0
        self.streamMetadata = nil
        self.transcriptionCapturer.setStation(feed: feed, airport: airport)
        
        guard let url = URL(string: feed.streamUrl) else {
            self.status = .error("Invalid stream URL")
            return
        }
        
        startStream(url: url)
    }
    
    private func startStream(url: URL) {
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
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        
        transcriptionCapturer.reset()
        engine.stop()
        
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
    
    private func handleStreamFailure(errorMsg: String) {
        if connectionRetries < 10, let feed = currentFeed, let url = URL(string: feed.streamUrl) {
            connectionRetries += 1
            status = .connecting
            // Quick 1st retry (0.5s), then gentle exponential backoff up to 8s
            let delay = connectionRetries == 1 ? 0.5 : min(8.0, pow(1.4, Double(connectionRetries - 1)))
            
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self = self, self.status == .connecting else { return }
                    self.startStream(url: url)
                }
            }
            reconnectWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        } else {
            status = .error(errorMsg)
            stopVisualizerTimer()
            stopElapsedTimer()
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
