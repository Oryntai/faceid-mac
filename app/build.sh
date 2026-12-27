#!/bin/zsh
# Сборка «FaceID Mac.app». `build.sh install` — ещё и в ~/Applications с перезапуском.
# Подпись постоянным сертификатом (cert.sh), чтобы права и доступ к Keychain переживали пересборку.
set -euo pipefail
cd "$(dirname "$0")"
MODEL=Models/FaceEmbedder.mlmodelc
[[ -d $MODEL ]] || { echo "нет $MODEL — собери: lab/README.md"; exit 1; }
security find-certificate -c "FaceID Mac Dev" >/dev/null 2>&1 || { echo "нет сертификата — запусти ./cert.sh"; exit 1; }
APP="build/FaceID Mac.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/"; cp -R $MODEL "$APP/Contents/Resources/"
swiftc -O -swift-version 5 -o "$APP/Contents/MacOS/FaceIDMac" Sources/Core/*.swift Sources/Agent/*.swift
codesign --force --options runtime --entitlements entitlements.plist --sign "FaceID Mac Dev" "$APP"
codesign --verify --strict "$APP"
echo "собрано: $PWD/$APP"
if [[ "${1:-}" == install ]]; then
  pkill -x FaceIDMac || true
  mkdir -p ~/Applications; rm -rf ~/Applications/"FaceID Mac.app"; cp -R "$APP" ~/Applications/
  open ~/Applications/"FaceID Mac.app"
  echo "установлено и запущено"
fi
