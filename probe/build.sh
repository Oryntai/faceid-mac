#!/bin/zsh
# Сборка FaceProbe.app без Xcode: swiftc из Command Line Tools + ad-hoc подпись.
# Пересборка меняет подпись → права Camera/Accessibility придётся выдать заново.
set -euo pipefail
cd "$(dirname "$0")"
APP=build/FaceProbe.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
swiftc -O -swift-version 5 -o "$APP/Contents/MacOS/FaceProbe" main.swift \
  -framework Cocoa -framework AVFoundation -framework Vision -framework CoreImage -framework IOKit
codesign --force --sign - --identifier local.faceid-mac.probe "$APP"
echo "собрано: $PWD/$APP"
