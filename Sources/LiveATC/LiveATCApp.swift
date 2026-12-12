import SwiftUI

@main
struct LiveATCApp: App {
    @StateObject private var dualRadio = DualRadioManager()
    @StateObject private var database = AirportDatabase()
    @StateObject private var recorder = StreamRecorder()
    
    init() {
        NSWindow.allowsAutomaticWindowTabbing = false
        if BenchmarkRunner.isRequested {
            BenchmarkRunner.start()
        }
    }
    
    var body: some Scene {
        Window("LiveATC", id: "mainWindow") {
            ContentView(
                dualRadio: dualRadio,
                database: database,
                recorder: recorder
            )
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) { }
            CommandMenu("Radio") {
                Button("Toggle Play / Pause") {
                    dualRadio.toggleActivePlayPause()
                }
                .keyboardShortcut(.space, modifiers: [])
                
                Button("Stop All Radios") {
                    dualRadio.stopAll()
                }
                .keyboardShortcut(".", modifiers: [.command])
                
                Button("Swap COMM 1 / COMM 2") {
                    dualRadio.swapChannels()
                }
                .keyboardShortcut("s", modifiers: [.command])
                
                Divider()
                
                Button(dualRadio.isMasterMuted ? "Unmute Master" : "Mute Master") {
                    dualRadio.isMasterMuted.toggle()
                }
                .keyboardShortcut("m", modifiers: [.command])
                
                Button(recorder.isRecording ? "Stop Recording" : "Start Recording") {
                    if recorder.isRecording {
                        recorder.stopRecording()
                    } else if let feed = dualRadio.activePlayer.currentFeed {
                        recorder.startRecording(feed: feed, airport: dualRadio.activePlayer.currentAirport)
                    }
                }
                .keyboardShortcut("r", modifiers: [.command])
                
                Divider()
                
                // Presets 1 through 9
                ForEach(1...9, id: \.self) { num in
                    Button("Tune Preset \(num)") {
                        if let presetFeed = database.presets[num] {
                            let apt = database.airportForFeed(feed: presetFeed)
                            dualRadio.play(feed: presetFeed, airport: apt)
                            database.recordRecent(feed: presetFeed)
                        }
                    }
                    .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(48 + num)!)), modifiers: [.command])
                }
            }
        }
        
        MenuBarExtra("LiveATC Radio", systemImage: "antenna.radiowaves.left.and.right") {
            MenuBarExtraView(
                dualRadio: dualRadio,
                database: database
            )
        }
        .menuBarExtraStyle(.window)
    }
}
