# HOS Board on iPad

The native iPad app uses the same Swift chess rules, recorder, PGN parser, SQLite game library, study playback, and ChessUp Bluetooth protocol as the Mac app. Its touch interface adapts to landscape, portrait, and narrow multitasking windows. It runs on iPadOS 17 or later.

## Build and run

Open `HOSBoard.xcodeproj` in Xcode 16 or later and select the **HOSBoard-iPad** scheme. Pick an iPad simulator and run. No Apple account is needed for a simulator.

```sh
make ios
make ios-open
```

`make ios` builds `build/iOS/Build/Products/Debug-iphonesimulator/HOSBoard.app`. Existing `make app`, `make run`, and `make test` continue to build and test the Mac app.

To install on a physical iPad:

1. Connect and unlock the iPad, and accept **Trust This Computer** if prompted.
2. Enable **Developer Mode** in the iPad's **Settings → Privacy & Security**, then complete the requested restart and confirmation.
3. In Xcode's **Settings → Accounts**, sign in with your Apple Account. In the **HOSBoard-iPad** target's **Signing & Capabilities**, keep automatic signing enabled and select your development team.
4. Select the connected iPad as the run destination and press Run. Follow any device trust prompts presented by Xcode or the iPad.

The app target uses the development team selected in Xcode. Signing certificates, private keys, and provisioning profiles are managed by Xcode and are not stored in source control. Command-line device builds can override the selected team:

```sh
DEVELOPMENT_TEAM=YOUR_TEAM_ID make ios-device
```

The device product is `build/iOS/Build/Products/Debug-iphoneos/HOSBoard.app`. Provisioning requires a valid Apple signing identity; an unsigned simulator build cannot be installed on an iPad. Personal-team provisioning may need renewal through Xcode.

## iPad controls

- Tap a piece and its destination, or drag it. Display mode records observed transfers; Analysis validates legal moves, matching the Mac app.
- Switch between **Display**, **Analysis**, and **Performance** above the board. Undo/Redo are below it. The plus button archives the current game before starting another.
- In **Analysis**, the **Engine evaluation** pane above the move list shows Stockfish's score, search status, two candidate lines, and search depth. Variations wrap for reading and can be selected to copy. Positive scores favor White, negative scores favor Black, and `M` indicates mate. The pane updates for the current recorded position or the selected position in a loaded PGN.
- Open **Game library** to import PGN from Files, edit metadata, analyze saved games, or merge with Dropbox. The current recording autosaves in the app's private storage; **Save to library** adds a reusable snapshot.
- Export PGN to Files or open a `.pgn` file with HOS Board from Files or another app. The Mac and iPad libraries are separate until you import/export or merge with Dropbox.
- In Analysis or Performance, use board annotations to switch from moving pieces to drawing arrows, then drag between squares. Annotations clear when the position changes.
- Open **ChessUp connection** to enable Bluetooth. Start a local game on ChessUp itself and allow Bluetooth access when iPadOS asks. The app follows the board's game; it does not reset or reconfigure ChessUp. Returning from the background reconnects when Bluetooth is enabled.

## Platform differences

The ordinary **HOSBoard-iPad** scheme supports ChessUp Bluetooth and on-screen play. An optional **HOSBoard-iPad-USB** scheme adds a direct HOS USB driver for M-series iPads; it requires Apple Developer Program provisioning and cannot be signed with the current Personal Team. See [direct HOS USB setup](ios-usb.md) for build commands, the signing requirement, and hardware validation status. Physical LED guidance is unavailable for ChessUp.

Analysis runs Stockfish 19 inside the iPad app, with its neural network bundled for offline use. It stops searching when the app enters the background. The build includes the engine's GPL license and corresponding app/engine source archive in the app bundle. `tools/prepare-ios-stockfish.sh` prepares the verified network and archive before compilation; it can reuse the existing Mac Stockfish download.

Classic ChessBase CBH import currently uses a Mac helper executable and remains Mac-only. Import that database on the Mac and transfer or merge its PGN games to the iPad.

Dropbox uses the same app key and `hosboard-dropbox` OAuth callback scheme as the Mac app. Each installation signs in separately; tokens remain in that device's Keychain.

## Validation

List installed simulators and run the iPad tests on an available one:

```sh
xcrun simctl list devices available
make test-ios IOS_DESTINATION='platform=iOS Simulator,id=YOUR_SIMULATOR_UDID'
```

UI tests run in the simulator's app sandbox. They start a game, record `e2–e4` using taps, check Undo/Redo, save to the library, relaunch, verify autosaved state, and rotate between portrait and landscape. Screenshots are attached to the Xcode test result. Use a disposable simulator for these tests; they intentionally modify that simulator's recording and library. The existing Mac test suites continue to check shared chess behavior.

Validated on October 30, 2026 with Xcode 27.2: simulator and iPad hardware builds succeeded; six hosted tests and one UI workflow passed on an iPad Pro 11-inch (M5) simulator running iOS 26.2. Hosted tests exercised real Stockfish principal variations, cancellation, missing-network handling, background suspension, atomic PGN imports, and export snapshots. Portrait and landscape layouts were visually inspected. The Mac app builds successfully and the full `make test` suite passes. Selecting the existing Personal Team in Xcode resolved signing. After enabling Developer Mode, the signed app was installed and launched successfully on Dan's iPad Pro 13-inch (M5), running iPadOS 27.2; its live process and rendered opening board were verified. ChessUp Bluetooth and live Dropbox sign-in/merge still need device validation.

The Xcode project uses a filesystem-synchronized `Sources` group, so new shared Swift files are included automatically. macOS HID and mouse/keyboard input files are excluded from the iPad target. Platform-specific Swift files use conditional compilation so the command-line Mac build continues to work. Build products stay under the ignored `build/` directory; Xcode per-user state and local signing settings are ignored.

The expanded evaluation pane was verified in landscape and portrait, with current-game analysis, loaded-game navigation, and no-position status. The update was installed and launched on Dan's iPad; its screen showed the evaluation, two distinct candidate lines, and depth 20. A mixed-depth Stockfish update could previously duplicate the two candidate rows; fresh output batches now prevent this. All 62 Mac engine checks and three embedded iPad engine tests passed, and both app builds succeeded.
