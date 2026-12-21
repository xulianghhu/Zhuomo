#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ -x /Library/Developer/CommandLineTools/usr/bin/swiftc ]]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
archive=Zhuomo-Native-Mac.zip
target=arm64-apple-macos13.0
if [[ "${OFFLINE:-0}" == 1 ]]; then
  archive=Zhuomo-Offline-Mac.zip
  target=arm64-apple-macos14.0
  output="${1:-$PWD/dist/1.3-offline}"
else
  output="${1:-$PWD/dist}"
fi
mkdir -p "$output"
output=$(cd "$output" && pwd)
work=$(mktemp -d "$output/.stage.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/着墨.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
plutil -lint Info.plist
cp Info.plist "$app/Contents/"
cp Resources/Zhuomo.icns Resources/使用说明.txt Resources/colorize.py "$app/Contents/Resources/"
if [[ "${OFFLINE:-0}" == 1 ]]; then
  bash Tools/Embed.sh "$app" "$work"
fi
args=(-O -whole-module-optimization)
if [[ "${UI_TEST:-0}" == 1 ]]; then
  xcrun swiftc -O Tools/MockACP.swift -o "$output/mock-acp"
  args=(-O -D UI_TEST Tools/Exercise.swift Tools/EngineTest.swift)
fi
xcrun swiftc -swift-version 5 -target "$target" "${args[@]}" Sources/*.swift -o "$app/Contents/MacOS/Zhuomo"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
if [[ "${UI_TEST:-0}" == 1 ]]; then
  mv "$app" "$work/着墨测试.app"
  ditto "$work/着墨测试.app" "$output/着墨测试.app"
else
  ditto -c -k --norsrc --keepParent "$app" "$work/$archive"
  ditto "$app" "$output/着墨.app"
  codesign --verify --deep --strict "$output/着墨.app"
  mv -f "$work/$archive" "$output/$archive"
fi
