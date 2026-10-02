import SwiftUI
import AppKit

public struct TranscriptionInspectorView: View {
    @ObservedObject private var transcription = TranscriptionService.shared
    @Environment(\.dismiss) private var dismiss
    
    @State private var selectedFilter: TranscriptFilter = .all
    @State private var searchText: String = ""
    @State private var showSettings: Bool = false
    @State private var copiedAll: Bool = false
    @State private var copiedEntryId: UUID?
    
    public enum TranscriptFilter: String, CaseIterable, Identifiable {
        case all = "All Feeds"
        case comm1 = "COM 1"
        case comm2 = "COM 2"
        
        public var id: String { rawValue }
    }
    
    public init() {}
    
    private var filteredEntries: [TranscriptEntry] {
        transcription.recentEntries.filter { entry in
            switch selectedFilter {
            case .all:
                break
            case .comm1:
                guard entry.channel == .comm1 else { return false }
            case .comm2:
                guard entry.channel == .comm2 else { return false }
            }
            
            if !searchText.isEmpty {
                let q = searchText.lowercased()
                let matchesText = entry.text.lowercased().contains(q)
                let matchesIcao = entry.icao?.lowercased().contains(q) ?? false
                let matchesFeed = entry.feedName.lowercased().contains(q)
                return matchesText || matchesIcao || matchesFeed
            }
            return true
        }
    }
    
    public var body: some View {
        VStack(spacing: 0) {
            // Top Bar
            headerBar
            
            Divider()
            
            // Optional Model / Settings Drawer
            if showSettings {
                settingsDrawer
                Divider()
            }
            
            // Filter and Search Toolbar
            filterToolbar
            
            Divider()
            
            // Scrollback List
            if filteredEntries.isEmpty {
                emptyStateView
            } else {
                transcriptListView
            }
        }
        .frame(minWidth: 540, minHeight: 480)
        .background(Color(nsColor: .windowBackgroundColor))
    }
    
    // MARK: - Header Bar
    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform.badge.magnifyingglass")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Color.accentColor)
            
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("ATC Live Transcription Scrollback")
                        .font(.system(size: 14, weight: .bold))
                    
                    // State Pill
                    HStack(spacing: 4) {
                        Circle()
                            .fill(stateColor)
                            .frame(width: 6, height: 6)
                        Text(transcription.state.displayText)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(stateColor)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(Capsule())
                }
                
                Text("Real-time speech-to-text decoded from active COM 1 & COM 2 airband streams")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            
            Spacer()
            
            // Settings Toggle Button
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showSettings.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "gearshape")
                    Text("Model")
                }
                .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.bordered)
            
            // Done Button (if presented in a sheet)
            Button("Done") {
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }
    
    // MARK: - Settings Drawer
    private var settingsDrawer: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("TRANSCRIPTION ENGINE SETTINGS")
                    .font(.system(size: 10, weight: .black, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle("Enabled", isOn: $transcription.isEnabled)
                    .toggleStyle(.switch)
            }
            
            // Model Picker
            VStack(alignment: .leading, spacing: 6) {
                Text("Transcription Engine & Model:")
                    .font(.system(size: 11, weight: .semibold))
                
                Picker("", selection: $transcription.selectedModel) {
                    ForEach(TranscriptionModelOption.allCases) { opt in
                        Text(opt.shortName).tag(opt)
                    }
                }
                .pickerStyle(.segmented)
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(transcription.selectedModel.displayName)
                        .font(.system(size: 11, weight: .bold))
                    Text(transcription.selectedModel.descriptionText)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            
            // Custom Model Folder Path Picker (for jacktol/whisper-large-v3-finetuned-for-ATC)
            if transcription.selectedModel == .custom {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Custom CoreML Model Directory:")
                        .font(.system(size: 11, weight: .semibold))
                    
                    HStack {
                        TextField("/path/to/whisper-large-v3-atc-coreml", text: $transcription.customModelPath)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))
                        
                        Button("Browse...") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.allowsMultipleSelection = false
                            panel.prompt = "Select Model Folder"
                            if panel.runModal() == .OK, let url = panel.url {
                                transcription.customModelPath = url.path
                            }
                        }
                    }
                    
                    Text("Supports fine-tuned ATC models (such as jacktol/whisper-large-v3-finetuned-for-ATC) converted to CoreML packages.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            
            // Download Progress (if actively downloading)
            if case .downloading(let p) = transcription.state {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: p)
                    Text(String(format: "Downloading Whisper CoreML Weights: %.1f%%", p * 100))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))
    }
    
    // MARK: - Filter Toolbar
    private var filterToolbar: some View {
        HStack(spacing: 12) {
            // Filter Picker
            Picker("", selection: $selectedFilter) {
                ForEach(TranscriptFilter.allCases) { f in
                    Text(f.rawValue).tag(f)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 220)
            
            // Search Input
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("Search callsigns, runways, clearances...", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            
            Spacer()
            
            // Copy All Button
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(transcription.copyAllTranscripts(), forType: .string)
                copiedAll = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    copiedAll = false
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: copiedAll ? "checkmark" : "doc.on.doc")
                    Text(copiedAll ? "Copied" : "Copy All")
                }
                .font(.system(size: 11))
            }
            .buttonStyle(.bordered)
            .disabled(transcription.recentEntries.isEmpty)
            
            // Clear History Button
            Button(role: .destructive) {
                transcription.clearHistory()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
            }
            .buttonStyle(.bordered)
            .disabled(transcription.recentEntries.isEmpty)
            .help("Clear transcription history")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
    
    // MARK: - List View
    private var transcriptListView: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(filteredEntries) { entry in
                    transcriptRow(entry)
                }
            }
            .padding(16)
        }
    }
    
    @ViewBuilder
    private func transcriptRow(_ entry: TranscriptEntry) -> some View {
        let isComm1 = entry.channel == .comm1
        let accentColor = isComm1 ? Color.green : Color.cyan
        
        VStack(alignment: .leading, spacing: 6) {
            // Header of card
            HStack(spacing: 8) {
                // Channel Badge
                Text(entry.channel.rawValue)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(accentColor.opacity(0.18))
                    .foregroundStyle(accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                
                // ICAO & Feed Name
                if let icao = entry.icao {
                    Text(icao)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                }
                
                Text(entry.feedName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                
                if let freq = entry.frequency {
                    Text(freq)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                
                Spacer()
                
                // Duration Pill
                Text(entry.formattedDuration)
                    .font(.system(size: 9, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(Capsule())
                    .foregroundStyle(.secondary)
                
                // Time
                Text(entry.formattedTime)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                
                // Copy Button
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entry.text, forType: .string)
                    copiedEntryId = entry.id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        if copiedEntryId == entry.id {
                            copiedEntryId = nil
                        }
                    }
                } label: {
                    Image(systemName: copiedEntryId == entry.id ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10))
                        .foregroundStyle(copiedEntryId == entry.id ? .green : .secondary)
                }
                .buttonStyle(.plain)
                .help("Copy transmission text")
            }
            
            // Decoded Text
            Text(entry.text)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(accentColor.opacity(0.2), lineWidth: 1)
        )
    }
    
    // MARK: - Empty State
    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 36))
                .foregroundStyle(.secondary.opacity(0.6))
            
            Text("No Transcripts Yet")
                .font(.system(size: 14, weight: .bold))
            
            Text("Speech-to-text transmissions from active audio feeds will appear here automatically when controllers or aircraft transmit.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            
            Spacer()
        }
        .padding()
    }
    
    private var stateColor: Color {
        switch transcription.state {
        case .ready: return .green
        case .transcribing: return .orange
        case .downloading, .requestingPermission: return .yellow
        case .loading: return .blue
        case .disabled, .uninitialized: return .gray
        case .error: return .red
        }
    }
}
