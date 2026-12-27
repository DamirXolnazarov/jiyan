#!/bin/bash
# Builds Jiyan.app (ad-hoc signed) into ./build
set -e
cd "$(dirname "$0")"
APP=build/Jiyan.app
rm -rf build && mkdir -p $APP/Contents/MacOS
swiftc -O -enable-bare-slash-regex main.swift Clap.swift Tracker.swift Core.swift Executor.swift Router.swift Agent.swift Capabilities.swift STT.swift LocalTTS.swift Setup.swift Bridge.swift Voice.swift Chess.swift Research.swift KelpieDriver.swift ExactCommands.swift SmartFind.swift Outreach.swift Update.swift Evening.swift Cloud.swift -o $APP/Contents/MacOS/Jiyan
mkdir -p $APP/Contents/Resources/bin && cp -R ../ui $APP/Contents/Resources/ui
cp ../design/Jiyan.icns $APP/Contents/Resources/Jiyan.icns
# Kelpie driver (Apache-2.0): built from vendor/compare/Kelpie/native/driver-macos
KD=../vendor/compare/Kelpie/native/driver-macos/.build/release/KelpieDriver; [ -x "$KD" ] && cp "$KD" $APP/Contents/Resources/bin/KelpieDriver
cat > $APP/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Jiyan</string>
<key>CFBundleIdentifier</key><string>uz.jiyan.app</string>
<key>CFBundleExecutable</key><string>Jiyan</string>
<key>CFBundleIconFile</key><string>Jiyan</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>0.2.1</string>
<key>CFBundleShortVersionString</key><string>0.2.1</string>
<key>LSUIElement</key><true/>
<key>NSSupportsAutomaticTermination</key><false/>
<key>NSSupportsSuddenTermination</key><false/>
<key>NSAppleEventsUsageDescription</key><string>Jiyan reads chess boards and fills forms in your browser when you ask.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Jiyan transcribes what you say.</string>
<key>NSMicrophoneUsageDescription</key><string>Jiyan listens for a double clap to open.</string>
</dict></plist>
P
# A stable local identity keeps macOS permissions (Accessibility, Screen Recording) across rebuilds; ad-hoc signing resets them every build.
# codesign only finds identities in the keychain search list, so it is added for the duration of the signing and restored afterwards.
KC="$(cd .. && pwd)/.signing/jiyan-dev.keychain-db"
if [ -f "$KC" ]; then
  security unlock-keychain -p jiyan "$KC" 2>/dev/null
  OLD=$(security list-keychains -d user | tr -d '"' | tr '\n' ' ')
  security list-keychains -d user -s $OLD "$KC"
  [ -f "$APP/Contents/Resources/bin/KelpieDriver" ] && (codesign --force --sign "Jiyan Local Dev" "$APP/Contents/Resources/bin/KelpieDriver" 2>/dev/null || codesign --force --sign - "$APP/Contents/Resources/bin/KelpieDriver")
  codesign --force --sign "Jiyan Local Dev" "$APP" 2>/dev/null || codesign --force --sign - "$APP"
  security list-keychains -d user -s $OLD
else codesign --force --sign - "$APP"; fi
echo "built $APP"
