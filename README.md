# LiveATC Radio for macOS 🛫📻

A modern, high-performance native macOS application built with **SwiftUI**, **AVFoundation**, and **WebKit** for listening to live air traffic control (ATC) radio feeds around the world via LiveATC.

![Platform](https://img.shields.io/badge/Platform-macOS%2014.0%2B-blue)
![Swift](https://img.shields.io/badge/Swift-6.0-orange)
![License](https://img.shields.io/badge/License-MIT-green)

---

## ✨ Features

- **Avionics Glass Cockpit Player**:
  - Digital radio frequency LCD display (e.g. `119.100 MHz`) with LED indicators (`RX` active carrier vs `STANDBY`).
  - Real-time animated **Audio Visualizer / VU Spectrum Analyzer** with squelch voice detection.
  - Airband audio streaming directly from high-reliability Icecast / Shoutcast streams.

- **Dual-Radio Monitoring (COMM 1 & COMM 2)**:
  - Monitor **two airport frequencies simultaneously** (e.g. JFK Tower on COMM 1 and JFK Ground on COMM 2).
  - Stereo panning controls (Pan Left / Pan Right / Center) so you can separate tower and ground communications between your left and right ears, just like real pilots and controllers!
  - Audio Panel monitor mode selector: `COM 1`, `COM 2`, or `BOTH (1 & 2)`.
  - Quick **Swap (⇄)** button to alternate active control between radios.

- **Comprehensive Airport & Feed Directory**:
  - Over **160+ curated airports** and hundreds of frequencies pre-loaded (KJFK, KLAX, KSFO, KATL, KLGA, KEWR, CYVR, EINN, and many more).
  - Categorized by Facility: **Tower (TWR)**, **Ground (GND)**, **Approach (APP)**, **Departure (DEP)**, **Clearance Delivery (DEL)**, **Center (ARTCC)**, and **ATIS**.
  - Fast instant search by **ICAO code** (e.g. `KJFK`), airport name, or city.
  - Country & region filter pills (USA, Canada, International).

- **LiveATC Web Explorer & Stream Sniffer**:
  - Integrated Safari WebKit browser preloaded with `liveatc.net`.
  - Automatic **Stream Sniffer**: browse any airport page on LiveATC; when you click or navigate to a feed, a floating action card detects the mount point and lets you:
    - `[▶ Play in COMM 1]`
    - `[▶ Play in COMM 2]`
    - `[★ Save to Library]`

- **Live ATC Transcription (on-device)**:
  - Each transmission is transcribed on your Mac by a Whisper model fine-tuned for air traffic control ([jacktol/whisper-medium.en-fine-tuned-for-ATC](https://huggingface.co/jacktol/whisper-medium.en-fine-tuned-for-ATC), converted to CoreML for [WhisperKit](https://github.com/argmaxinc/WhisperKit)).
  - The model loads from `~/Models/whisper-medium.en-atc-coreml` if present, otherwise it downloads once (~1.4 GB) from [haykinson/whisper-medium.en-atc-coreml](https://huggingface.co/haykinson/whisper-medium.en-atc-coreml).
  - The model was chosen with the benchmark in [`bench/`](bench/README.md).

- **One-Click Live Stream Recording**:
  - Capture radio communications to clean, lossless `.mp3` audio files.
  - Saved to `~/Library/Application Support/LiveATC/Recordings` (or `~/Music/LiveATC_Recordings`).
  - Built-in **Recordings Manager** to listen back, delete, or reveal files in Finder.

- **macOS Menu Bar Companion**:
  - Persistent menu bar icon with real-time status and active frequency.
  - Mini-player transport controls (Play/Pause, Stop, Volume) and 1-click Favorite switcher while the main window is hidden.

- **System Media Keys & Keyboard Shortcuts**:
  - Full `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter` integration.
  - Control playback using macOS media keys, Apple keyboard Play/Pause, Touch Bar, and Control Center.
  - Keyboard shortcuts:
    - `Space`: Toggle Play / Pause
    - `⌘ .`: Stop all radios
    - `⌘ S`: Swap COMM 1 / COMM 2
    - `⌘ M`: Mute Master
    - `⌘ R`: Start / Stop Recording
    - `⌘ 1` .. `⌘ 9`: Quick-tune preset feeds

---

## 🚀 Getting Started

### Launching the Pre-built App
The standalone application bundle is built and ready in the project root:
```bash
open LiveATC.app
```
You can also drag `LiveATC.app` into your `/Applications` folder.

### Building from Source

To compile the app in Release mode and assemble the `.app` bundle:
```bash
./build_app.sh
```

Or run directly with SwiftPM:
```bash
swift run
```

---

## 🛠 Project Structure

```
liveatc-macos/
├── LiveATC.app/                  # Self-contained native macOS app bundle
│   └── Contents/
│       ├── MacOS/LiveATC         # Universal arm64 binary
│       ├── Info.plist            # App metadata & ATS network configuration
│       └── Resources/
│           ├── AppIcon.icns      # Custom high-res retina aviation icon
│           └── LiveATC_LiveATC.bundle/
│               └── airports_database.json
├── Sources/
│   └── LiveATC/
│       ├── LiveATCApp.swift      # App entry point, menu commands, MenuBarExtra
│       ├── Models/
│       │   └── Models.swift      # ATCFeed, Airport, StreamStatus, RecordingItem
│       ├── Services/
│       │   ├── AudioStreamPlayer.swift   # AVPlayer streaming engine & squelch meter
│       │   ├── DualRadioManager.swift    # COMM 1 & COMM 2 coordinator & stereo pan
│       │   ├── AirportDatabase.swift     # Database, favorites, recents, presets
│       │   ├── StreamRecorder.swift      # Live MP3 stream writer & recorder
│       │   └── SystemMediaManager.swift  # Now Playing & Remote Command Center
│       ├── Views/
│       │   ├── ContentView.swift         # Main navigation split view & sidebar
│       │   ├── PlayerHeaderView.swift    # Top avionics LCD & transport header
│       │   ├── DualCommPanelView.swift   # Dual radio cockpit panel
│       │   ├── AirportDetailView.swift   # Airport details & feed filter
│       │   ├── WebExplorerView.swift     # WKWebView with stream sniffer
│       │   ├── RecordingsListView.swift  # Saved audio recordings manager
│       │   ├── MenuBarExtraView.swift    # Menu bar dropdown mini-player
│       │   └── Components/
│       │       ├── AudioVisualizerView.swift  # Live animated VU spectrum
│       │       ├── FrequencyDisplayView.swift # Aviation LCD frequency readout
│       │       ├── FeedRowView.swift          # Feed card with COM1/COM2 buttons
│       │       └── AirportRowView.swift       # Airport list row
│       └── Resources/
│           ├── airports_database.json    # Bundled database of 160+ airports & feeds
│           └── AppIcon.icns              # Retina radar cockpit icon
├── Package.swift                 # Swift Package Manager manifest
└── build_app.sh                  # Release build & packaging script
```

---

## 📡 LiveATC Stream Format

LiveATC serves audio via an Icecast load-balancer at:
```
https://d.liveatc.net/<mount_point>
```
Which automatically redirects (HTTP 302) to the lowest-latency regional streaming node (e.g., `s1-bos.liveatc.net`, `s1-fmt2.liveatc.net`). The app follows these redirects seamlessly using `AVPlayer` and records clean MP3 chunks.

---

## 📄 License
MIT License.
Audio content provided via LiveATC.net volunteer network feeds.
