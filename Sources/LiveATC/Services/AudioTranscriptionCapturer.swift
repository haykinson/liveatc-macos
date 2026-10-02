import Foundation
import os

/// Thread-safe audio capture and voice-activity segmentation that downmixes and resamples
/// raw audio streams to 16,000 Hz mono Float32 arrays for Whisper inference.
public final class AudioTranscriptionCapturer: @unchecked Sendable {
    public let channel: RadioChannel
    public var onSegmentReady: ((SpeechSegment) -> Void)?
    public var onSpeechStarted: ((ATCFeed, Airport?) -> Void)?
    public var onAudioChunk: (([Float]) -> Void)?
    public var onSpeechEnded: (() -> Void)?
    
    private var lock = os_unfair_lock()
    
    // Resampling state
    private var resampleFraction: Double = 0.0
    private var lastSample: Float = 0.0
    
    // VAD & Buffering state (at 16kHz)
    private let targetSampleRate: Double = 16000.0
    private let preRollCapacity: Int = 8000 // ~500ms at 16kHz
    private var preRollBuffer: [Float] = []
    
    private var currentSegment: [Float] = []
    private var isCapturingSegment: Bool = false
    private var lastSpeechTime: Date = Date.distantPast
    private var segmentStartTime: Date = Date.distantPast
    
    // Squelch & Adaptive Noise Floor Tracking
    private var noiseFloorRms: Float = 0.008
    
    // Configurable thresholds for Airband ATC
    private let hangTime: TimeInterval = 0.65 // seconds of silence before segment completes
    private let minSegmentDuration: TimeInterval = 0.70 // ignore clicks/squelch bursts < 700ms
    private let maxSegmentDuration: TimeInterval = 9.5 // cut long transmissions into chunks
    
    private var activeFeed: ATCFeed?
    private var activeAirport: Airport?
    
    public init(channel: RadioChannel) {
        self.channel = channel
        self.preRollBuffer.reserveCapacity(preRollCapacity)
    }
    
    public func setStation(feed: ATCFeed, airport: Airport?) {
        os_unfair_lock_lock(&lock)
        self.activeFeed = feed
        self.activeAirport = airport
        os_unfair_lock_unlock(&lock)
    }
    
    public func clearStation() {
        os_unfair_lock_lock(&lock)
        self.activeFeed = nil
        self.activeAirport = nil
        os_unfair_lock_unlock(&lock)
    }
    
    /// Process incoming decoded audio PCM samples from the stream player.
    public func processAudio(
        samples: [Float],
        sampleRate: Double,
        channels: Int
    ) {
        guard !samples.isEmpty, sampleRate > 0 else { return }
        
        // 1. Convert to mono
        let mono: [Float]
        if channels <= 1 {
            mono = samples
        } else {
            var m = [Float](repeating: 0, count: samples.count / channels)
            for i in 0..<m.count {
                var sum: Float = 0
                for c in 0..<channels {
                    sum += samples[i * channels + c]
                }
                m[i] = sum / Float(channels)
            }
            mono = m
        }
        
        // 2. Resample to 16,000 Hz
        let resampled = resample(mono: mono, from: sampleRate)
        guard !resampled.isEmpty else { return }
        
        // 3. Compute slice energy metrics
        var sumSq: Float = 0
        var peak: Float = 0
        for s in resampled {
            let a = abs(s)
            if a > peak { peak = a }
            sumSq += s * s
        }
        let rms = sqrt(sumSq / Float(resampled.count))
        let now = Date()
        
        var segmentToEmit: SpeechSegment?
        var speechStartedFeed: ATCFeed?
        var speechStartedAirport: Airport?
        var audioChunkToEmit: [Float]?
        var speechEnded: Bool = false
        
        os_unfair_lock_lock(&lock)
        guard let feed = self.activeFeed else {
            os_unfair_lock_unlock(&lock)
            return
        }
        let airport = self.activeAirport
        
        // Adaptive noise floor tracking when idle
        if !isCapturingSegment {
            if rms < 0.05 {
                noiseFloorRms = noiseFloorRms * 0.96 + rms * 0.04
            }
        }
        
        // Speech detection logic:
        // Speech requires both RMS and Peak significantly above the ambient noise floor
        let voiceRmsTrigger = max(0.016, noiseFloorRms * 2.0)
        let voicePeakTrigger = max(0.045, noiseFloorRms * 3.5)
        let isVoice = (rms >= voiceRmsTrigger && peak >= voicePeakTrigger)
        
        // Hysteresis threshold to sustain an active transmission across brief pauses
        let isVoiceSustained = isCapturingSegment && (rms >= max(0.011, noiseFloorRms * 1.35) || peak >= max(0.035, noiseFloorRms * 2.2))
        
        if isVoice || isVoiceSustained {
            lastSpeechTime = now
            if !isCapturingSegment {
                isCapturingSegment = true
                segmentStartTime = now
                currentSegment.removeAll(keepingCapacity: true)
                currentSegment.append(contentsOf: preRollBuffer)
                
                speechStartedFeed = feed
                speechStartedAirport = airport
                
                var initialAudio = preRollBuffer
                initialAudio.append(contentsOf: resampled)
                audioChunkToEmit = initialAudio
            } else {
                audioChunkToEmit = resampled
            }
            currentSegment.append(contentsOf: resampled)
            
            // Check if current segment exceeded max chunk duration for Whisper batching
            let currentDuration = Double(currentSegment.count) / targetSampleRate
            if currentDuration >= maxSegmentDuration {
                let audio = currentSegment
                currentSegment.removeAll(keepingCapacity: true)
                isCapturingSegment = true
                segmentStartTime = now
                
                if hasSpeechContent(audio) {
                    segmentToEmit = SpeechSegment(
                        audio: audio,
                        channel: channel,
                        feed: feed,
                        airport: airport,
                        timestamp: segmentStartTime,
                        duration: currentDuration
                    )
                }
            }
        } else {
            if isCapturingSegment {
                currentSegment.append(contentsOf: resampled)
                audioChunkToEmit = resampled
                let silenceDuration = now.timeIntervalSince(lastSpeechTime)
                if silenceDuration >= hangTime {
                    // Segment ended
                    let totalDuration = Double(currentSegment.count) / targetSampleRate
                    if totalDuration >= minSegmentDuration && hasSpeechContent(currentSegment) {
                        let audio = currentSegment
                        segmentToEmit = SpeechSegment(
                            audio: audio,
                            channel: channel,
                            feed: feed,
                            airport: airport,
                            timestamp: segmentStartTime,
                            duration: totalDuration
                        )
                    }
                    speechEnded = true
                    isCapturingSegment = false
                    currentSegment.removeAll(keepingCapacity: true)
                }
            } else {
                // Update pre-roll circular buffer
                preRollBuffer.append(contentsOf: resampled)
                if preRollBuffer.count > preRollCapacity {
                    preRollBuffer.removeFirst(preRollBuffer.count - preRollCapacity)
                }
            }
        }
        
        os_unfair_lock_unlock(&lock)
        
        if let feed = speechStartedFeed {
            onSpeechStarted?(feed, speechStartedAirport)
        }
        if let chunk = audioChunkToEmit {
            onAudioChunk?(chunk)
        }
        if speechEnded {
            onSpeechEnded?()
        }
        if let segment = segmentToEmit {
            onSegmentReady?(segment)
        }
    }
    
    private func hasSpeechContent(_ audio: [Float]) -> Bool {
        guard !audio.isEmpty else { return false }
        var sumSq: Float = 0
        var peak: Float = 0
        for s in audio {
            let a = abs(s)
            if a > peak { peak = a }
            sumSq += s * s
        }
        let rms = sqrt(sumSq / Float(audio.count))
        return peak >= 0.040 && rms >= max(0.010, noiseFloorRms * 1.3)
    }
    
    /// Reset internal state when stream stops or tunes
    public func reset() {
        var wasCapturing = false
        os_unfair_lock_lock(&lock)
        wasCapturing = isCapturingSegment
        isCapturingSegment = false
        currentSegment.removeAll(keepingCapacity: true)
        preRollBuffer.removeAll(keepingCapacity: true)
        resampleFraction = 0.0
        lastSample = 0.0
        lastSpeechTime = Date.distantPast
        noiseFloorRms = 0.008
        os_unfair_lock_unlock(&lock)
        
        if wasCapturing {
            onSpeechEnded?()
        }
    }
    
    // MARK: - Linear Resampler to 16,000 Hz
    private func resample(mono: [Float], from srcRate: Double) -> [Float] {
        if abs(srcRate - targetSampleRate) < 1.0 {
            return mono
        }
        
        let ratio = srcRate / targetSampleRate
        var output = [Float]()
        let estimatedCount = Int(Double(mono.count) / ratio) + 2
        output.reserveCapacity(estimatedCount)
        
        var pos = resampleFraction
        let monoCount = mono.count
        
        while pos < Double(monoCount) {
            let idx = Int(pos)
            let frac = Float(pos - Double(idx))
            let s0 = mono[idx]
            let s1 = (idx + 1 < monoCount) ? mono[idx + 1] : s0
            let val = s0 + frac * (s1 - s0)
            output.append(val)
            pos += ratio
        }
        
        resampleFraction = pos - Double(monoCount)
        if let last = mono.last {
            lastSample = last
        }
        
        return output
    }
}
