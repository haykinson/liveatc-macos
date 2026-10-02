import SwiftUI

public struct RecordingsListView: View {
    @ObservedObject public var recorder: StreamRecorder
    
    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recorded ATC Audio")
                        .font(.headline)
                    Text("\(recorder.recordings.count) saved radio recordings")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding()
            
            Divider()
            
            if recorder.recordings.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "recordingtape")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text("No Recordings Yet")
                        .font(.title3.weight(.medium))
                    Text("Click the red 'REC' button on any active stream to capture live air traffic radio communications.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 300)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(recorder.recordings) { item in
                        recordingRow(item)
                    }
                }
            }
        }
    }
    
    @ViewBuilder
    private func recordingRow(_ item: RecordingItem) -> some View {
        let isPlaying = recorder.currentlyPlayingRecordingId == item.id
        
        HStack(spacing: 12) {
            // Play / Pause button
            Button {
                recorder.playRecording(item: item)
            } label: {
                Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(isPlaying ? Color.green : Color.accentColor)
            }
            .buttonStyle(.plain)
            
            // ICAO Badge
            Text(item.icao)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.secondary.opacity(0.15))
                .clipShape(RoundedRectangle(cornerRadius: 4))
            
            // Title & Details
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 13, weight: .medium))
                
                HStack(spacing: 8) {
                    Text(item.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    
                    Text("•")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    
                    Text(item.formattedDuration)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    
                    Text("•")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    
                    Text(item.formattedFileSize)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            
            Spacer()
            
            // Reveal in Finder
            Button {
                recorder.revealInFinder(item: item)
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 14))
            }
            .buttonStyle(.borderless)
            .help("Reveal in Finder")
            
            // Delete
            Button(role: .destructive) {
                recorder.deleteRecording(item: item)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 14))
            }
            .buttonStyle(.borderless)
            .help("Delete Recording")
        }
        .padding(.vertical, 4)
    }
}
