#!/usr/bin/env bash
set -e

echo "=== Building LiveATC macOS App ==="

# 1. Compile in Release mode
echo "1. Compiling executable..."
swift build -c release

BIN_PATH=$(swift build -c release --show-bin-path)
APP_BUNDLE="LiveATC.app"

# 2. Prepare .app Bundle Structure
echo "2. Creating bundle structure..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

# 3. Copy Executable
cp "$BIN_PATH/LiveATC" "$APP_BUNDLE/Contents/MacOS/LiveATC"
chmod +x "$APP_BUNDLE/Contents/MacOS/LiveATC"

# 4. Copy Resources Bundle
if [ -d "$BIN_PATH/LiveATC_LiveATC.bundle" ]; then
    cp -R "$BIN_PATH/LiveATC_LiveATC.bundle" "$APP_BUNDLE/Contents/Resources/"
fi

# 5. Copy AppIcon
echo "3. Copying AppIcon..."
if [ -f "Sources/LiveATC/Resources/AppIcon.icns" ]; then
    cp "Sources/LiveATC/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

# 6. Create Info.plist
echo "4. Generating Info.plist..."
cat << 'EOF' > "$APP_BUNDLE/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>LiveATC</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.liveatc.macos</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>LiveATC</string>
    <key>CFBundleDisplayName</key>
    <string>LiveATC Radio</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
    </dict>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>LiveATC uses on-device speech recognition to transcribe air traffic communications in real time.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>LiveATC processes audio streams for real-time speech transcription.</string>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026. All rights reserved.</string>
</dict>
</plist>
EOF

echo "=== LiveATC.app successfully built! ==="
echo "Location: $(pwd)/$APP_BUNDLE"
