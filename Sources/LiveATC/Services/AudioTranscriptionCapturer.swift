import Foundation
import os

/// Thread-safe audio capture and transmission segmentation: downmixes and resamples the
/// decoded stream to 16 kHz mono Float32 and cuts it into one `SpeechSegment` per radio
/// transmission for Whisper.
///
/// How a transmission ends (first match wins):
///  1. **Squelch break.** LiveATC scanners gate their audio, so between two transmissions
///     the stream drops to digital silence, often for only 50-500 ms (measured on KJFK
///     tower, 2026-12-12). A pause inside a transmission keeps the carrier hiss, about
///     -35 to -50 dBFS, so a short run of near-zero frames is a reliable boundary even
///     when a pilot answers the controller within a tenth of a second.
///  2. **Hang time.** For feeds that never gate, `hangTime` of non-speech ends it.
///  3. **Max length.** Very long transmissions are cut so they still reach Whisper.
///
/// All timing is counted in samples, not wall-clock time: the player decodes network
/// chunks in bursts (1-2 s of audio at once), so wall-clock gaps say nothing about the audio.
public final class AudioTranscriptionCapturer: @unchecked Sendable {
    public let channel: RadioChannel
    public var onSegmentReady: ((SpeechSegment) -> Void)?
    /// Time source for segment timestamps; the replay benchmark sets it to audio time.
    public var clock: () -> Date = Date.init

    private var lock = os_unfair_lock()

    // Resampling state
    private var resampleFraction: Double = 0.0

    // Framing (16 kHz, 20 ms frames)
    private static let sampleRate = 16000.0
    private static let frameSize = 320
    private static let frameSeconds = Double(frameSize) / sampleRate
    private var pending: [Float] = []

    // Configurable thresholds for airband ATC
    private let hangTime: TimeInterval = 0.65 // silence that ends a segment on feeds that don't gate
    /// On a gated feed an open squelch means the transmission is still going (a pilot
    /// pausing mid-readback), so only a long quiet stretch ends it there.
    private let gatedHangTime: TimeInterval = 2.5
    private let squelchBreakFrames = 2 // 40 ms of digital silence ends a segment
    private let minSegmentDuration: TimeInterval = 0.5 // ignore clicks/squelch bursts
    private let maxSegmentDuration: TimeInterval = 14.0 // cut very long transmissions
    private let preRollFrames = 15 // 300 ms kept before speech onset

    /// A frame quieter than this is digital silence (squelch closed), about -70 dBFS.
    private let closedRms: Float = 0.0003
    private let closedPeak: Float = 0.002

    // Segment state
    private var preRoll: [[Float]] = []
    private var segment: [Float] = []
    private var segmentFrameDb: [Float] = []
    private var isCapturing = false
    private var silentFrames = 0 // consecutive non-speech frames while capturing
    private var closedFrames = 0 // consecutive digital-silence frames while capturing
    private var segmentStartTime = Date.distantPast

    /// Set once the feed has shown squelch closures (digital silence between transmissions).
    private var feedGates = false
    private var idleClosedFrames = 0

    // Adaptive noise floor for feeds that don't gate
    private var noiseFloorRms: Float = 0.008

    private var activeFeed: ATCFeed?
    private var activeAirport: Airport?

    // Source-rate copy of the audio, so each transmission can be saved for replay at the
    // stream's own quality (usually 22.05 kHz) rather than the 16 kHz Whisper copy.
    // The linear resampler keeps its phase across chunks, so 16 kHz sample n lines up with
    // source sample n * srcRate / 16000 (both counted since the last reset).
    private var srcRate: Double = 0
    private var srcHistory: [Float] = []
    private var srcHistoryStart = 0 // absolute source index of srcHistory[0]
    private var srcTotal = 0 // source samples received
    private var outTotal = 0 // 16 kHz samples produced (including `pending`)
    private var segmentStartOut = 0 // absolute 16 kHz index of segment[0]
    private static let srcHistoryKeep: TimeInterval = 20 // longer than any segment plus its pre-roll and hang

    public init(channel: RadioChannel) {
        self.channel = channel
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
    public func processAudio(samples: [Float], sampleRate: Double, channels: Int) {
        guard !samples.isEmpty, sampleRate > 0 else { return }

        // 1. Convert to mono
        let mono: [Float]
        if channels <= 1 {
            mono = samples
        } else {
            var m = [Float](repeating: 0, count: samples.count / channels)
            for i in 0..<m.count {
                var sum: Float = 0
                for c in 0..<channels { sum += samples[i * channels + c] }
                m[i] = sum / Float(channels)
            }
            mono = m
        }

        var emitted: [SpeechSegment] = []
        let now = clock()

        os_unfair_lock_lock(&lock)
        guard let feed = activeFeed else {
            os_unfair_lock_unlock(&lock)
            return
        }
        let airport = activeAirport

        // A new stream format restarts the sample bookkeeping (and drops a half-captured
        // transmission, which can't be lined up across the change).
        if sampleRate != srcRate {
            if srcRate != 0 { resetLocked() }
            srcRate = sampleRate
        }

        // 2. Keep the source-rate audio, resample to 16 kHz and cut into 20 ms frames
        srcHistory.append(contentsOf: mono)
        srcTotal += mono.count
        let resampled = resample(mono: mono, from: sampleRate)
        outTotal += resampled.count
        pending.append(contentsOf: resampled)
        let pendingStart = outTotal - pending.count
        let frameCount = pending.count / Self.frameSize
        for k in 0..<frameCount {
            let frame = Array(pending[(k * Self.frameSize)..<((k + 1) * Self.frameSize)])
            // Wall-clock time of this frame, assuming the chunk ends "now".
            let frameTime = now.addingTimeInterval(-Double(frameCount - k) * Self.frameSeconds)
            if let seg = processFrame(frame, at: frameTime, index: pendingStart + k * Self.frameSize, feed: feed, airport: airport) {
                emitted.append(seg)
            }
        }
        pending.removeFirst(frameCount * Self.frameSize)

        let keep = Int(Self.srcHistoryKeep * sampleRate)
        if srcHistory.count > keep + keep / 2 {
            let drop = srcHistory.count - keep
            srcHistory.removeFirst(drop)
            srcHistoryStart += drop
        }
        os_unfair_lock_unlock(&lock)

        for seg in emitted { onSegmentReady?(seg) }
    }

    /// Runs one 20 ms frame through the segmenter. Caller holds the lock.
    /// `index` is the frame's first sample, counted in 16 kHz samples since the last reset.
    private func processFrame(_ frame: [Float], at time: Date, index: Int, feed: ATCFeed, airport: Airport?) -> SpeechSegment? {
        var sumSq: Float = 0
        var peak: Float = 0
        for s in frame {
            let a = abs(s)
            if a > peak { peak = a }
            sumSq += s * s
        }
        let rms = sqrt(sumSq / Float(frame.count))
        let isClosed = rms < closedRms && peak < closedPeak

        if !isCapturing && rms < 0.05 && !isClosed {
            noiseFloorRms = noiseFloorRms * 0.96 + rms * 0.04
        }

        // Speech requires both RMS and peak well above the noise floor; once capturing,
        // a lower (hysteresis) threshold keeps the segment open through short pauses.
        let isVoice = rms >= max(0.016, noiseFloorRms * 2.0) && peak >= max(0.045, noiseFloorRms * 3.5)
        let isSustained = isCapturing && (rms >= max(0.011, noiseFloorRms * 1.35) || peak >= max(0.035, noiseFloorRms * 2.2))

        guard isCapturing else {
            if isVoice {
                isCapturing = true
                segmentStartTime = time.addingTimeInterval(-Double(preRoll.count) * Self.frameSeconds)
                segmentStartOut = index - preRoll.count * Self.frameSize
                segment.removeAll(keepingCapacity: true)
                segmentFrameDb.removeAll(keepingCapacity: true)
                for f in preRoll { append(f) }
                preRoll.removeAll(keepingCapacity: true)
                append(frame, rms: rms)
                silentFrames = 0
                closedFrames = 0
            } else if isClosed {
                // Squelch closed: whatever came before belongs to the previous transmission.
                preRoll.removeAll(keepingCapacity: true)
                idleClosedFrames += 1
                if idleClosedFrames >= 25 { feedGates = true }
            } else {
                preRoll.append(frame)
                if preRoll.count > preRollFrames { preRoll.removeFirst() }
            }
            return nil
        }

        append(frame, rms: rms)
        if isClosed { closedFrames += 1 } else { closedFrames = 0 }
        if isVoice || isSustained { silentFrames = 0 } else { silentFrames += 1 }

        let duration = Double(segment.count) / Self.sampleRate
        if closedFrames >= squelchBreakFrames {
            return finishSegment(trimFrames: closedFrames, endedBy: .squelchBreak, feed: feed, airport: airport)
        }
        if Double(silentFrames) * Self.frameSeconds >= (feedGates ? gatedHangTime : hangTime) {
            return finishSegment(trimFrames: silentFrames, endedBy: .silence, feed: feed, airport: airport)
        }
        if duration >= maxSegmentDuration {
            let seg = finishSegment(trimFrames: 0, endedBy: .maxLength, feed: feed, airport: airport)
            // The transmission continues: keep capturing into a new segment.
            isCapturing = true
            segmentStartTime = time
            segmentStartOut = index + Self.frameSize
            return seg
        }
        return nil
    }

    private func append(_ frame: [Float], rms: Float? = nil) {
        segment.append(contentsOf: frame)
        let r = rms ?? sqrt(frame.reduce(0) { $0 + $1 * $1 } / Float(frame.count))
        segmentFrameDb.append(20 * log10(max(r, 1e-6)))
    }

    /// Ends the current segment, dropping `trimFrames` trailing silent frames (keeping a
    /// little tail for Whisper), and returns it if it is long and loud enough.
    private func finishSegment(trimFrames: Int, endedBy: SpeechSegment.Boundary, feed: ATCFeed, airport: Airport?) -> SpeechSegment? {
        defer {
            isCapturing = false
            segment.removeAll(keepingCapacity: true)
            segmentFrameDb.removeAll(keepingCapacity: true)
            preRoll.removeAll(keepingCapacity: true)
            silentFrames = 0
            closedFrames = 0
        }
        let drop = max(0, trimFrames - 5) // keep up to 100 ms of tail
        let keepFrames = max(0, segmentFrameDb.count - drop)
        let audio = Array(segment.prefix(keepFrames * Self.frameSize))
        let duration = Double(audio.count) / Self.sampleRate
        guard duration >= minSegmentDuration, hasSpeechContent(audio) else { return nil }

        // Transmission level: median over frames with the squelch open (the radio path and
        // distance make each station's level fairly stable; SpeakerLabeler uses it).
        let open = segmentFrameDb.prefix(keepFrames).filter { $0 > -65 }.sorted()
        let level = open.isEmpty ? -90 : open[open.count / 2]
        let source = sourceAudio(from: segmentStartOut, count: audio.count)
        return SpeechSegment(
            audio: audio,
            playbackAudio: source ?? audio,
            playbackRate: source == nil ? Self.sampleRate : srcRate,
            channel: channel,
            feed: feed,
            airport: airport,
            timestamp: segmentStartTime,
            duration: duration,
            levelDb: level,
            boundary: endedBy
        )
    }

    /// The source-rate samples behind 16 kHz samples [start, start + count), or nil if
    /// they're no longer (or not fully) in the history.
    private func sourceAudio(from start: Int, count: Int) -> [Float]? {
        guard srcRate > 0, count > 0 else { return nil }
        let ratio = srcRate / Self.sampleRate
        let lo = Int((Double(start) * ratio).rounded()) - srcHistoryStart
        let hi = min(Int((Double(start + count) * ratio).rounded()), srcTotal) - srcHistoryStart
        guard lo >= 0, hi > lo, hi <= srcHistory.count else { return nil }
        return Array(srcHistory[lo..<hi])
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

    /// Send any transmission still being captured to the recognizer, then reset.
    /// Used when playback stops: without this a transmission cut off by Stop is never transcribed.
    public func flushAndReset() {
        var seg: SpeechSegment?
        os_unfair_lock_lock(&lock)
        if isCapturing, let feed = activeFeed {
            seg = finishSegment(trimFrames: silentFrames, endedBy: .flush, feed: feed, airport: activeAirport)
        }
        os_unfair_lock_unlock(&lock)
        reset()
        if let seg { onSegmentReady?(seg) }
    }

    /// Reset internal state when stream stops or tunes
    public func reset() {
        os_unfair_lock_lock(&lock)
        resetLocked()
        srcRate = 0
        os_unfair_lock_unlock(&lock)
    }

    private func resetLocked() {
        isCapturing = false
        segment.removeAll(keepingCapacity: true)
        segmentFrameDb.removeAll(keepingCapacity: true)
        preRoll.removeAll(keepingCapacity: true)
        pending.removeAll(keepingCapacity: true)
        silentFrames = 0
        closedFrames = 0
        feedGates = false
        idleClosedFrames = 0
        resampleFraction = 0.0
        noiseFloorRms = 0.008
        srcHistory.removeAll(keepingCapacity: true)
        srcHistoryStart = 0
        srcTotal = 0
        outTotal = 0
        segmentStartOut = 0
    }

    // MARK: - Linear Resampler to 16,000 Hz
    private func resample(mono: [Float], from srcRate: Double) -> [Float] {
        if abs(srcRate - Self.sampleRate) < 1.0 { return mono }

        let ratio = srcRate / Self.sampleRate
        var output = [Float]()
        output.reserveCapacity(Int(Double(mono.count) / ratio) + 2)

        var pos = resampleFraction
        let monoCount = mono.count
        while pos < Double(monoCount) {
            let idx = Int(pos)
            let frac = Float(pos - Double(idx))
            let s0 = mono[idx]
            let s1 = (idx + 1 < monoCount) ? mono[idx + 1] : s0
            output.append(s0 + frac * (s1 - s0))
            pos += ratio
        }
        resampleFraction = pos - Double(monoCount)
        return output
    }
}
