#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
xcrun clang++ -mmacosx-version-min=13.0 -std=c++20 -O2 -include sys/types.h -I Vendor/libcbh/include -I Vendor/libcbh \
  Vendor/libcbh/src/*.cpp tools/cbh-reader.mm -framework Foundation -o build/cbh-reader
