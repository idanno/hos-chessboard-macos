#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="build/HOS Board.app"
bash tools/prepare-stockfish.sh
stockfish=".build/Stockfish-19/stockfish"
if [[ ! -x build/cbh-reader ]] || [[ -n "$(find Vendor/libcbh tools/cbh-reader.mm tools/build-cbh-reader.sh -type f -newer build/cbh-reader 2>/dev/null)" ]]; then
  bash tools/build-cbh-reader.sh
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .build/ModuleCache
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" \
  -module-cache-path .build/ModuleCache -O -parse-as-library \
  Sources/*.swift \
  -framework SwiftUI -framework AppKit -framework IOKit -framework CoreBluetooth \
  -framework AuthenticationServices -framework Security \
  -o "$app/Contents/MacOS/HOSBoard"
cp build/cbh-reader "$app/Contents/MacOS/cbh-reader"
cp "$stockfish/stockfish-macos-universal" "$app/Contents/MacOS/stockfish"
mkdir -p "$app/Contents/Resources/Stockfish"
cp "$stockfish/Copying.txt" "$stockfish/AUTHORS" "$stockfish/README.md" "$app/Contents/Resources/Stockfish/"
cp -R "$stockfish/src" "$stockfish/scripts" "$stockfish/wiki" "$app/Contents/Resources/Stockfish/"
cp Resources/Stockfish-NOTICE.txt "$app/Contents/Resources/Stockfish/NOTICE.txt"
mkdir -p "$app/Contents/Resources/ChessBaseSource/tools" "$app/Contents/Resources/ChessBaseSource/Vendor"
cp -R Vendor/libcbh "$app/Contents/Resources/ChessBaseSource/Vendor/"
cp tools/cbh-reader.mm tools/build-cbh-reader.sh "$app/Contents/Resources/ChessBaseSource/tools/"
codesign --force --sign - "$app/Contents/MacOS/cbh-reader"
codesign --force --sign - "$app/Contents/MacOS/stockfish"
cp Resources/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
printf 'Built %s\n' "$PWD/$app"
