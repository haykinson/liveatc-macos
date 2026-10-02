import Foundation
import AVFoundation
import AppKit

private final class RecorderSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    var onData: ((Data) -> Void)?
    var onComplete: ((Error?) -> Void)?
    
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        onData?(data)
    }
    
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        onComplete?(error)
    }
}

@MainActor
public class StreamRecorder: ObservableObject {
    @Published public private(set) var isRecording: Bool = false
    @Published public private(set) var currentFeed: ATCFeed?
    @Published public private(set) var currentAirport: Airport?
    @Published public private(set) var currentDuration: TimeInterval = 0
    @Published public private(set) var currentBytesWritten: Int64 = 0
    @Published public private(set) var recordings: [RecordingItem] = []
    
    // Playback of recordings
    @Published public private(set) var currentlyPlayingRecordingId: UUID?
    private var localAudioPlayer: AVAudioPlayer?
    private var playbackTimer: Timer?
    
    private var session: URLSession?
    private var dataTask: URLSessionDataTask?
    private var sessionDelegate: RecorderSessionDelegate?
    private var fileHandle: FileHandle?
    private var currentOutputURL: URL?
    private var recordingStartTime: Date?
    private var durationTimer: Timer?
    
    private let recordingsFolder: URL
    private let indexFileURL: URL
    
    public init() {
        let fileManager = FileManager.default
        var targetFolder: URL?
        
        // 1. Try Application Support / LiveATC / Recordings
        if let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let appDir = appSupport.appendingPathComponent("LiveATC/Recordings", isDirectory: true)
            if (try? fileManager.createDirectory(at: appDir, withIntermediateDirectories: true)) != nil {
                targetFolder = appDir
            }
        }
        
        // 2. Try Music / LiveATC_Recordings
        if targetFolder == nil, let music = fileManager.urls(for: .musicDirectory, in: .userDomainMask).first {
            let mDir = music.appendingPathComponent("LiveATC_Recordings", isDirectory: true)
            if (try? fileManager.createDirectory(at: mDir, withIntermediateDirectories: true)) != nil {
                targetFolder = mDir
            }
        }
        
        // 3. Try Documents / LiveATC_Recordings
        if targetFolder == nil, let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first {
            let dDir = docs.appendingPathComponent("LiveATC_Recordings", isDirectory: true)
            if (try? fileManager.createDirectory(at: dDir, withIntermediateDirectories: true)) != nil {
                targetFolder = dDir
            }
        }
        
        // 4. Fallback to Temporary Directory
        let folder = targetFolder ?? fileManager.temporaryDirectory.appendingPathComponent("LiveATC_Recordings", isDirectory: true)
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        
        self.recordingsFolder = folder
        self.indexFileURL = folder.appendingPathComponent("recordings_index.json")
        
        loadRecordingsIndex()
    }
    
    public func startRecording(feed: ATCFeed, airport: Airport? = nil) {
        guard !isRecording else { return }
        
        guard let url = URL(string: feed.streamUrl) else { return }
        
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyyMMdd_HHmmss"
        let timestamp = dateFormatter.string(from: Date())
        
        let icao = airport?.icao ?? "ATC"
        let cleanMount = feed.mount.replacingOccurrences(of: "/", with: "_")
        let fileName = "\(icao)_\(cleanMount)_\(timestamp).mp3"
        let fileURL = recordingsFolder.appendingPathComponent(fileName)
        
        FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        
        guard let handle = try? FileHandle(forWritingTo: fileURL) else {
            print("Failed to open file for writing: \(fileURL)")
            return
        }
        
        self.fileHandle = handle
        self.currentOutputURL = fileURL
        self.currentFeed = feed
        self.currentAirport = airport
        self.currentDuration = 0
        self.currentBytesWritten = 0
        self.recordingStartTime = Date()
        self.isRecording = true
        
        let delegate = RecorderSessionDelegate()
        delegate.onData = { [weak self] data in
            guard let self = self else { return }
            Task { @MainActor in
                guard self.isRecording, let handle = self.fileHandle else { return }
                try? handle.write(contentsOf: data)
                self.currentBytesWritten += Int64(data.count)
            }
        }
        delegate.onComplete = { [weak self] error in
            guard let self = self else { return }
            Task { @MainActor in
                if let err = error, (err as NSError).code != NSURLErrorCancelled {
                    print("Recording stream completed with error: \(err)")
                    self.stopRecording()
                }
            }
        }
        self.sessionDelegate = delegate
        
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.httpAdditionalHeaders = [
            "User-Agent": "LiveATC-macOS/1.0",
            "Icy-MetaData": "0"
        ]
        
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        self.session = session
        
        let task = session.dataTask(with: url)
        self.dataTask = task
        task.resume()
        
        durationTimer?.invalidate()
        durationTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, let start = self.recordingStartTime else { return }
                self.currentDuration = Date().timeIntervalSince(start)
            }
        }
    }
    
    public func stopRecording() {
        guard isRecording else { return }
        
        durationTimer?.invalidate()
        durationTimer = nil
        
        dataTask?.cancel()
        dataTask = nil
        session?.invalidateAndCancel()
        session = nil
        sessionDelegate = nil
        
        try? fileHandle?.close()
        fileHandle = nil
        
        isRecording = false
        
        guard let fileURL = currentOutputURL, let feed = currentFeed else { return }
        
        let icao = currentAirport?.icao ?? "ATC"
        let finalDuration = currentDuration
        let finalSize = currentBytesWritten
        
        if finalSize > 1024 { // Save if at least 1 KB
            let item = RecordingItem(
                title: "\(icao) - \(feed.name)",
                icao: icao,
                date: recordingStartTime ?? Date(),
                duration: max(1.0, finalDuration),
                fileURL: fileURL,
                fileSize: finalSize
            )
            recordings.insert(item, at: 0)
            saveRecordingsIndex()
        } else {
            try? FileManager.default.removeItem(at: fileURL)
        }
        
        currentOutputURL = nil
        currentFeed = nil
        currentAirport = nil
    }
    
    public func deleteRecording(item: RecordingItem) {
        if currentlyPlayingRecordingId == item.id {
            stopPlayback()
        }
        try? FileManager.default.removeItem(at: item.fileURL)
        recordings.removeAll { $0.id == item.id }
        saveRecordingsIndex()
    }
    
    public func revealInFinder(item: RecordingItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
    }
    
    // MARK: - Playback
    public func playRecording(item: RecordingItem) {
        if currentlyPlayingRecordingId == item.id {
            stopPlayback()
            return
        }
        
        stopPlayback()
        
        do {
            localAudioPlayer = try AVAudioPlayer(contentsOf: item.fileURL)
            localAudioPlayer?.play()
            currentlyPlayingRecordingId = item.id
            
            playbackTimer?.invalidate()
            playbackTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self = self, let player = self.localAudioPlayer else { return }
                    if !player.isPlaying {
                        self.stopPlayback()
                    }
                }
            }
        } catch {
            print("Failed to play recording: \(error)")
        }
    }
    
    public func stopPlayback() {
        playbackTimer?.invalidate()
        playbackTimer = nil
        localAudioPlayer?.stop()
        localAudioPlayer = nil
        currentlyPlayingRecordingId = nil
    }
    
    // MARK: - Persistence
    private func saveRecordingsIndex() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        if let data = try? encoder.encode(recordings) {
            try? data.write(to: indexFileURL)
        }
    }
    
    private func loadRecordingsIndex() {
        guard let data = try? Data(contentsOf: indexFileURL) else { return }
        let decoder = JSONDecoder()
        if let items = try? decoder.decode([RecordingItem].self, from: data) {
            self.recordings = items.filter { FileManager.default.fileExists(atPath: $0.fileURL.path) }
        }
    }
}
