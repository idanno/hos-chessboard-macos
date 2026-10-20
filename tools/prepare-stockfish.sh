#!/bin/bash
# Cache the unmodified official macOS release, including its matching source.
set -euo pipefail
cd "$(dirname "$0")/.."
cache=".build/Stockfish-19"
archive="$cache/stockfish-macos-universal.tar.gz"
url="https://github.com/official-stockfish/Stockfish/releases/download/sf_19/stockfish-macos-universal.tar.gz"
sha256="a1f0e3bcc5a6927a11fe6fc8e54a779754645f3c2bae2cf13420fd1957adaa77"
mkdir -p "$cache"
if [[ ! -f "$archive" ]]; then
  curl --fail --location --retry 2 "$url" --output "$archive.download"
  printf '%s  %s\n' "$sha256" "$archive.download" | shasum -a 256 --check
  mv "$archive.download" "$archive"
fi
printf '%s  %s\n' "$sha256" "$archive" | shasum -a 256 --check
tar -xzf "$archive" -C "$cache"
test -x "$cache/stockfish/stockfish-macos-universal"
test -f "$cache/stockfish/Copying.txt"
test -f "$cache/stockfish/src/Makefile"
