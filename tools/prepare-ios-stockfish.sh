#!/bin/bash
# Reuse the pinned official release already used by the macOS build. Export its
# matching NNUE resource locally; no separately downloaded network is trusted.
set -euo pipefail
cd "$(dirname "$0")/.."
cache=".build/iOSStockfish"
network="$cache/nn-1a298aa575a0.nnue"
network_sha="1a298aa575a085434d29027978dc36867fe9c5bcea9376654b7a8eba1e52dfc2"
mkdir -p "$cache"
export_dir=""
source_archive=""
cleanup() {
  if [[ -n "$export_dir" ]]; then rm -rf "$export_dir"; fi
  if [[ -n "$source_archive" ]]; then rm -f "$source_archive"; fi
}
trap cleanup EXIT
if [[ ! -f "$network" ]]; then
  bash tools/prepare-stockfish.sh
  export_dir="$(mktemp -d "$cache/export.XXXXXX")"
  # The release executable is unsigned. Sign a private copy for local execution
  # without changing the verified upstream archive or its extracted sources.
  cp .build/Stockfish-19/stockfish/stockfish-macos-universal "$export_dir/stockfish"
  chmod +x "$export_dir/stockfish"
  codesign --force --sign - "$export_dir/stockfish"
  printf 'export_net %s\nquit\n' "$export_dir/network.nnue" | "$export_dir/stockfish"
  printf '%s  %s\n' "$network_sha" "$export_dir/network.nnue" | shasum -a 256 --check
  mv "$export_dir/network.nnue" "$network"
fi
printf '%s  %s\n' "$network_sha" "$network" | shasum -a 256 --check

# Ship the app's complete source and build instructions alongside the GPL engine.
# Build products and the large network are reproducible from the pinned release.
# COPYFILE_DISABLE avoids macOS metadata entries in the source archive.
source_archive="$(mktemp "$cache/source.XXXXXX")"
COPYFILE_DISABLE=1 tar --exclude='.DS_Store' --exclude='xcuserdata' --exclude='Signing.local.xcconfig' \
  -czf "$source_archive" \
  Sources Drivers Vendor/Stockfish Resources tools HOSBoard.xcodeproj iOS Tests Makefile README.md docs examples
mv "$source_archive" "$cache/HOSBoard-iPad-source.tar.gz"
