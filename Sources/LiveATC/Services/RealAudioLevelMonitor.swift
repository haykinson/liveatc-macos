import Foundation
import AudioToolbox
import os

private struct ConverterUserData {
    var data: UnsafeRawPointer
    var bytes: UInt32
    var packets: UInt32
    var desc: UnsafeMutablePointer<AudioStreamPacketDescription>
    var channels: UInt32
    var done: Bool
}

/// Real-time live audio decoder and RMS power level analyzer for MP3 streams (Mono & Stereo).
final class RealAudioLevelMonitor: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var audioFileStreamID: AudioFileStreamID?
    private var audioConverter: AudioConverterRef?
    private var channels: UInt32 = 1
    private var sampleRate: Double = 22050
    private var framesPerPacket: UInt32 = 1152
    
    private var lock = os_unfair_lock_s()
    private var rmsQueue: [Float] = []
    private var smoothedLevel: Float = 0.0
    private var lastVoiceTime: Date = Date.distantPast
    
    override init() {
        super.init()
    }
    
    func start(url: URL) {
        stop()
        
        let selfPtr = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        AudioFileStreamOpen(selfPtr, { clientData, streamID, propID, flags in
            let mon = Unmanaged<RealAudioLevelMonitor>.fromOpaque(clientData).takeUnretainedValue()
            if propID == kAudioFileStreamProperty_DataFormat {
                var asbd = AudioStreamBasicDescription()
                var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
                AudioFileStreamGetProperty(streamID, kAudioFileStreamProperty_DataFormat, &size, &asbd)
                
                let ch = max(1, asbd.mChannelsPerFrame)
                mon.channels = ch
                mon.sampleRate = asbd.mSampleRate > 0 ? asbd.mSampleRate : 22050
                mon.framesPerPacket = asbd.mFramesPerPacket > 0 ? asbd.mFramesPerPacket : (mon.sampleRate < 32000 ? 576 : 1152)
                
                var dst = AudioStreamBasicDescription()
                dst.mSampleRate = mon.sampleRate
                dst.mFormatID = kAudioFormatLinearPCM
                dst.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
                dst.mBytesPerPacket = 4 * ch
                dst.mFramesPerPacket = 1
                dst.mBytesPerFrame = 4 * ch
                dst.mChannelsPerFrame = ch
                dst.mBitsPerChannel = 32
                
                var srcCopy = asbd
                AudioConverterNew(&srcCopy, &dst, &mon.audioConverter)
            }
        }, { clientData, numberBytes, numberPackets, inputData, packetDescriptions in
            let mon = Unmanaged<RealAudioLevelMonitor>.fromOpaque(clientData).takeUnretainedValue()
            guard let conv = mon.audioConverter, let descriptions = packetDescriptions else { return }
            let ch = Int(mon.channels)
            
            let totalFrames = Int(numberPackets * mon.framesPerPacket)
            var outBuf = [Float](repeating: 0, count: totalFrames * ch)
            var ioPackets = UInt32(totalFrames)
            
            var uData = ConverterUserData(data: inputData, bytes: numberBytes, packets: numberPackets, desc: descriptions, channels: UInt32(ch), done: false)
            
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
                        guard let uPtr = inUserData?.assumingMemoryBound(to: ConverterUserData.self) else { return -1 }
                        if uPtr.pointee.done {
                            ioNumberDataPackets.pointee = 0
                            return 100 // Non-zero status indicates out of data without permanently signaling EOF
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
                // Slice decoded PCM into 50ms time windows (~1102 frames at 22050 Hz)
                let framesPerSlice = max(256, Int(mon.sampleRate * 0.05))
                let samplesPerSlice = framesPerSlice * ch
                let totalSamples = Int(ioPackets) * ch
                
                os_unfair_lock_lock(&mon.lock)
                for start in stride(from: 0, to: totalSamples, by: samplesPerSlice) {
                    let end = min(start + samplesPerSlice, totalSamples)
                    var sum: Float = 0
                    for i in start..<end {
                        let s = outBuf[i]
                        sum += s * s
                    }
                    let sliceRms = sqrt(sum / Float(end - start))
                    mon.rmsQueue.append(sliceRms)
                }
                // Cap queue to 4 seconds of audio (80 slices)
                if mon.rmsQueue.count > 80 {
                    mon.rmsQueue.removeFirst(mon.rmsQueue.count - 80)
                }
                os_unfair_lock_unlock(&mon.lock)
            }
        }, kAudioFileMP3Type, &audioFileStreamID)
        
        var req = URLRequest(url: url)
        req.setValue("LiveATC-macOS/1.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 10.0
        
        let sess = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        self.session = sess
        let t = sess.dataTask(with: req)
        self.task = t
        t.resume()
    }
    
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let s = audioFileStreamID else { return }
        _ = data.withUnsafeBytes { ptr in
            AudioFileStreamParseBytes(s, UInt32(data.count), ptr.baseAddress!, [])
        }
    }
    
    // Polled at 20 Hz (every 50ms) by the player timer
    func currentLevel() -> (level: Float, isTransmitting: Bool) {
        os_unfair_lock_lock(&lock)
        var sample: Float = 0.0
        if !rmsQueue.isEmpty {
            sample = rmsQueue.removeFirst()
        }
        
        // Voice detection threshold: airband silence floor is < 0.003, voice modulation is >= 0.004
        let isVoice = sample > 0.0035
        if isVoice {
            lastVoiceTime = Date()
            // Map sample to 0.35 ... 1.0 (energetic bounce for visualizer)
            let target = min(1.0, max(0.35, 0.35 + (sample - 0.0035) / 0.045 * 0.65))
            smoothedLevel = smoothedLevel * 0.35 + target * 0.65
        } else {
            // Squelch tail hold for 0.75s across brief syllable pauses
            let isHolding = Date().timeIntervalSince(lastVoiceTime) < 0.75
            if isHolding {
                smoothedLevel = max(0.25, smoothedLevel * 0.88)
            } else {
                smoothedLevel = max(0.0, smoothedLevel * 0.65 - 0.03)
            }
        }
        let active = isVoice || Date().timeIntervalSince(lastVoiceTime) < 0.75
        let retLevel = smoothedLevel
        os_unfair_lock_unlock(&lock)
        
        return (retLevel, active)
    }
    
    func stop() {
        task?.cancel()
        task = nil
        session?.invalidateAndCancel()
        session = nil
        
        if let s = audioFileStreamID {
            AudioFileStreamClose(s)
            audioFileStreamID = nil
        }
        if let c = audioConverter {
            AudioConverterDispose(c)
            audioConverter = nil
        }
        os_unfair_lock_lock(&lock)
        rmsQueue.removeAll()
        smoothedLevel = 0.0
        lastVoiceTime = Date.distantPast
        os_unfair_lock_unlock(&lock)
    }
    
    deinit {
        stop()
    }
}
