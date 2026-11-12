# Stockfish 19 for HOS Board on iPad

Source: the official `sf_19` release, from the same macOS universal archive used
by this repository's desktop app:

https://github.com/official-stockfish/Stockfish/releases/tag/sf_19

Archive URL and SHA-256 are pinned in `tools/prepare-stockfish.sh`. The source in
this directory was copied from that verified release. `Copying.txt` contains the
GPL version 3 license and `AUTHORS` contains the upstream authors.

The iPad build compiles Stockfish into the app and calls `Engine` directly through
`Sources/StockfishBridge.mm`. It does not launch another executable on iPad.
`tools/prepare-ios-stockfish.sh` exports the exact network from a locally signed
copy of the official macOS binary, verifies SHA-256
`1a298aa575a085434d29027978dc36867fe9c5bcea9376654b7a8eba1e52dfc2`, and packages it
with the app. The network remains a generated build resource.

Local source changes:

- `engine.h` / `engine.cpp` add `network_loaded()` so an app can report a missing
  or incompatible network before the command-line verifier would exit the host.
- `shm.h` selects upstream's local-memory fallback on iOS, which cannot use the
  desktop engine's system-wide shared-memory allocation.

The app bundles `HOSBoard-iPad-source.tar.gz` containing this engine, its license,
the application source, and the scripts/project needed to reproduce the build.
The network comes from the pinned, checksum-verified upstream release. Preserve
the corresponding source and GPL license when redistributing the app, and follow
the redistribution terms in `Copying.txt`.
