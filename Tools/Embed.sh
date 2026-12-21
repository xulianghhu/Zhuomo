#!/bin/bash
set -euo pipefail
contents="$1/Contents"
work="$2"
model="${MODEL_FILE:?Set MODEL_FILE to your local manga.onnx}"
ort="${ORT_DIR:?Set ORT_DIR to the arm64 onnxruntime 1.32.0 package directory}"
verify() {
  [[ "$(shasum -a 256 "$1" | cut -d' ' -f1)" == "$2" ]] || { echo "Checksum mismatch: $1" >&2; exit 1; }
}
verify "$model" 39660d0047ea6f1a0ddee6aa89054997f95ea566f4d56ff762f66dbcf1a1a7ef
verify "$ort/capi/libonnxruntime.1.32.0.dylib" fa585fabbea65b823b9a8f7e27d46aee3989d1be7e36b528203d3a1fd613aae7
verify "$ort/LICENSE" 2f07c72751aed99790b8a4869cf2311df85a860b22ded05fa22803587a48922c
verify "$ort/ThirdPartyNotices.txt" d8696258afcf9df7827a5e01d6b6d55ee9b461b4e82020f5f48242deb9cc2270
if [[ -n "${ORT_HEADER:-}" ]]; then
  cp "$ORT_HEADER" "$work/onnxruntime_c_api.h"
else
  curl -fsSL https://raw.githubusercontent.com/microsoft/onnxruntime/v1.21.0/include/onnxruntime/core/session/onnxruntime_c_api.h -o "$work/onnxruntime_c_api.h"
fi
verify "$work/onnxruntime_c_api.h" 7783e9664bdb0b1b36145b5c8587dd1bc9a399aa000edf2e3dd03003cafc6882
plutil -insert ZhuomoEmbedded -bool YES "$contents/Info.plist"
plutil -replace LSMinimumSystemVersion -string 14.0 "$contents/Info.plist"
notices="$contents/Resources/Licenses"
lib="$contents/Frameworks/libonnxruntime.1.dylib"
mkdir -p "$contents/Frameworks" "$notices"
cp -X "$model" "$contents/Resources/manga.onnx"
cp -X "$ort/capi/libonnxruntime.1.32.0.dylib" "$lib"
cp -X "$ort/LICENSE" "$ort/ThirdPartyNotices.txt" "$ort/Privacy.md" Resources/Model-Notice.txt "$notices/"
xcrun clang++ -std=c++17 -O2 -target arm64-apple-macos14.0 -I"$work" Tools/Offline.cpp "$lib" \
  -framework CoreGraphics -framework CoreFoundation -framework ImageIO \
  -Wl,-rpath,@executable_path/../Frameworks -o "$contents/MacOS/ZhuomoOffline"
codesign --force --sign - --timestamp=none "$lib"
codesign --force --sign - --timestamp=none "$contents/MacOS/ZhuomoOffline"
