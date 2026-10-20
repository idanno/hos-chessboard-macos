# Native app validation — October 14, 2026

Built `build/HOS Board.app` using Apple Swift 6.4 in Swift 5 language mode, targeting macOS 13 for the local arm64 architecture. The app is locally ad-hoc signed; `codesign --verify --strict --verbose=2` passes. It is not a notarized distribution build.

## Observed results

- The native SwiftUI window opened and connected directly to the USB board, without a kernel extension or extra driver installation.
- Live positions and square changes appeared. The activity list included a white pawn being moved and returned to e2, and the black knight returning from f6 to g8. The board subsequently showed the complete starting position, with 16 pieces of each color.
- The Flip board control reversed both coordinate labels and piece display. The e4 button still identified native square e4 from Black's perspective. White's perspective was restored after testing.
- Clicking e4 showed the four-second indication, then returned to the normal prompt. No IOKit read/write error was reported. Physical LED placement and clearing were independently confirmed by the user during the preceding calibration; this app check did not obtain a second human confirmation.
- Reconnect closed and reopened the board, then received a valid starting position again.
- Copy position displayed its Copied feedback. The copied value is deliberately the FEN placement field, not a fabricated full-game FEN.
- The default-size window was visually inspected. A full recent-change list exposed a footer-clipping issue in the initial build. The final build scrolls the information area while keeping Copy position and Reconnect visible below it; its revised layout was inspected.
- Normal app quit and relaunch completed successfully. Shutdown allows 150 ms for the transport's paced, best-effort LED clear.

## Automated checks

`make test` passes with the five original calibration frames, all piece identities, native indexing, lift/placement changes, counts, FEN compression/orientation, and malformed/unknown reports. These tests require no board.

The app can optionally write diagnostic connection and placement state when launched with `--diagnostics /tmp/hos-board-app-state.json`. Normal Finder launches do not produce this file.

## Scope

The app displays sensor positions; it does not infer legal moves or game history. Physical unplug/replug, multiple attached boards, other firmware, Intel builds, and older macOS versions have not been exercised. Hotplug and multi-device handling are implemented but those paths still need hardware validation. The build script targets the architecture of the Mac where it runs.
