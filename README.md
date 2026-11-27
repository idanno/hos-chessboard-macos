# HOS Chessboard for macOS and iPad

A native SwiftUI app for the House of Staunton / Zmartfun sensory chessboard with LEDs, with an additional ChessUp Bluetooth connection. It has three modes: **Display** for an unassisted live board view, **Analysis** for reviewing games in memory, and **Performance** for playing through a loaded game. On macOS, HOS USB communication uses Apple's user-space IOKit HID APIs; ChessUp uses CoreBluetooth.

The native **iPad app** shares the chess rules, recorder, game library, and ChessUp Bluetooth connection, with a touch interface, Files import/export, and Dropbox library merging. Open `HOSBoard.xcodeproj` and select **HOSBoard-iPad**, or run `make ios`. See [iPad setup and controls](docs/ios.md) for device signing, installation, and platform differences. The optional **HOSBoard-iPad-USB** scheme adds a USBDriverKit connection for M-series iPads; it requires an eligible Apple Developer Program team and still needs hardware validation. See [direct HOS USB setup](docs/ios-usb.md). Direct ChessBase imports remain available on the Mac.

## Build and open the app

Requires macOS 13 or later and the Xcode command-line tools. From this project folder:

```sh
make app
make run
```

`make app` builds `build/HOS Board.app`. `make run` builds and opens it; you can also double-click **HOS Board.app** in Finder. Build products stay in the ignored `build/` and `.build/` folders.

Click **New game** at the bottom of the window (or press **⌘N**) to start with the standard initial position. The current played game is archived and added to the library first; an archive failure keeps the current game intact. Offline, you can play immediately by tap or drag. With USB connected, set the physical pieces to the starting position before recording begins. Analysis stays in Analysis with the new on-screen/live game; Performance switches to Display for new play. Previously loaded study games remain available.

The sidebar gives most of its height to a two-column White/Black scoresheet. Its game header shows only player names, colors, ratings, and event. Analysis results use a compact panel below the moves; hover over a candidate to see the full line. In Analysis and Performance, click a move or use the arrow keys to change position. Full PGN metadata remains available in the game-details editor.

## Choose a mode

### Connect a board

Choose **HOS USB** or **ChessUp Bluetooth** in the board selector. Only the selected connection runs, and the choice is remembered. Switching boards clears the previous connection's cached position and guidance before accepting a new reading.

For ChessUp, turn on the board, close any other app using its Bluetooth connection, and select **ChessUp Bluetooth**. Allow HOS Board's Bluetooth access when macOS asks. The app scans for a single ChessUp, checks its Bluetooth service, and reads its game position before marking it connected. **Reconnect** retries discovery. If several ChessUp boards are nearby, turn off the others. USB serial/debug ports are not used.

ChessUp supplies its **internally tracked game position**, rather than identifying every physical piece as the HOS board does. Start a local game on ChessUp and use **New game** in this app with the standard starting position to record from the beginning. An existing recording must match the ChessUp game before recording resumes. The app does not reset the ChessUp game or change its player/assistance settings; ChessUp's own move validation and lights continue to operate. Unsupported firmware or an unresponsive board reports a connection error instead of showing a stale position.

On **ChessUp 2**, set the pieces to their starting squares, choose **Two Player** on the board's screen, select a time format (including **no clock**), and press **Play**. If the board shows **Get Ready**, finish the setup and press **Play** again. A Bluetooth connection alone does not establish that a game has started. See the [manufacturer's two-player instructions](https://chessup2-knowledge-base.helpscoutdocs.com/article/177-2-player-game).

ChessUp input is available in all three modes. Analysis arrows and on-screen move guidance work normally. Physical LED guidance is available only for HOS. For Performance with ChessUp, its own game position must match the selected playback position; arranging arbitrary physical pieces alone does not establish the board's internal game state.

Completed ChessUp positions are recorded immediately; the 450 ms settling delay applies to raw HOS sensor readings. In live Analysis, a uniquely identifiable two-move gap can be recovered automatically. If a saved recording is behind the board after reopening the app, **Recover missed moves** below the analysis panel can reconcile one or two legal moves. For a longer or ambiguous gap, **Enter missing moves…** accepts the actual played sequence (up to 16 half-moves, using notation such as `c3 e6 Nf3 Nf6`). Every move must be legal and the final position must match the connected board before anything is added. Recovery never resets the board. Undo and paused-review synchronization still require deliberate reconciliation.

The ChessUp implementation uses the public Nordic UART service and position/move protocol described by [WhitePawn's ChessUp driver](https://github.com/mono424/chessupdriver) and corroborated by other integrations. It requests positions and acknowledges received moves/promotions; it sends no game resets, move injection, settings changes, or firmware commands. A live connection, standard starting position, and recording of the physical move **e2–e4** have been verified on the user's board after starting a local game on ChessUp. Reconnect restored the same position without duplicating the move. Its exact model and firmware are not yet identified; special moves remain unverified. See [ChessUp integration notes](docs/chessup-integration.md).

### Modes

The app starts in **Display** every launch. Choose a mode at the top of the window. **Flip board** changes the viewing perspective and remembers that preference. USB connection and removal are monitored automatically; **Reconnect** restarts discovery.

### Display — live board without player assistance

Display shows the physical piece placement with no move highlights, check alerts, legal-move suggestions, draw-claim prompts, or manual LED controls. LEDs are cleared when connecting or changing modes. This is the player-facing view intended for tournament use.

The live game is recorded in the background. The right-hand **Live PGN** pane shows move notation as each completed move is recorded, follows the latest moves automatically, and updates after Undo, Redo, entered results, or a new game. **Copy PGN** and **Export…** export the full game with headers. Connect one HOS board and set up the standard starting position to begin a new recording. Allow about 450 milliseconds after each completed move for the pieces to settle. Lifted pieces and unfinished captures do not advance the recording. The hardware supplies piece placement; the recorder retains the turn, castling rights, en passant rights, and move counters. It cannot reconstruct an earlier game from an arbitrary arrangement.

Open **Recording…** for player names, the recorded half-move count, **Copy PGN**, **Save to library**, **Undo** and **Redo**, **Enter result**, and **New game…**. Undo and Redo are also available below the board. The save dialog defaults to `HOS game.pgn`; choose its name and location.

Display is observation-only: completed, identifiable piece transfers are recorded whether legal or illegal, including moving out of turn or leaving a king in check. The display gives no illegality warning, rejection, correction suggestion, check/checkmate marker, or automatic game result. Players enter the result themselves. Offline tap/drag also accepts unrestricted piece transfers and shows no legal-destination dots in Display. Analysis retains legal-move validation and suggestions.

Display records legal moves in standard algebraic notation. For example, `Rd1` becomes `Rad1` only when the starting file distinguishes the moving rook from another rook that can legally reach d1. The live scoresheet hides check and mate markers. Exported PGN includes them. For transfers outside the rules, the recorder keeps the observed move and uses the starting square for piece moves. Undo/Redo, autosave, the library, and HOS PGN re-import preserve the observed positions. Exports include an `HOSPositions` extension containing the position sequence, because standard legal-game PGN alone cannot faithfully represent illegal play. Other chess software may reject such games or ignore this extension.

A lift without a destination is not a completed transfer. Whole castling and en-passant snapshots are recognized without legality checks. When a pawn is placed and then exchanged for its promotion piece, the same recording entry is completed silently. Hardware reports piece types and locations, not player intent: ambiguous rearrangements cannot reliably be assigned to a single move. Finish compound physical moves within the settling interval; separately settled transfers can be recorded separately.

**Undo** reverses the last recorded move or manually entered result; **Redo** restores it. After changing history, match the physical board to the recorded position before continuing. A new move or entered result clears the redo history. Redo history lasts for the current app session; the recording is autosaved. **New game…** archives the previous game if it has moves or a result, then waits for the standard starting position. **Enter result** records a player-entered win or draw.

### Analysis — review games in memory

Choose **Game library… → Import games…** to import a file. Select a game in the library and choose **Analyze** or **Perform**. **Open → Current recording** adds an independent copy of the live recording; **Open → Save this analysis** saves your current analysis game to the library.

[Practice games](examples/practice-games.pgn) contains two short opening lines, including castling, for trying the new modes.

In Analysis and Performance, **Left Arrow** goes back one move (Undo for live Analysis) and **Right Arrow** goes forward (Redo for live Analysis). The shortcuts are inactive in Display, while editing text, and in dialogs. Use Undo/Redo below the board to step backward/forward through the loaded game, or use the first, previous, next, and last position buttons or click a move. In Performance, Undo/Redo pauses guidance for setup; resume guidance after matching the displayed position. Loaded PGN analysis works without a connected board. It provides main-line browsing and Stockfish evaluation; variation editing is not included.

In **Analysis** and **Performance**, right-click and drag between squares to draw a large translucent **green arrow**. Hold **Shift** when starting the right-drag for a **red arrow**. You can draw several arrows; **Clear arrows** below the board removes them all. Arrows clear after a move or when navigating to another position or game. They follow their squares when the board is flipped and are not saved with the game. Display has no arrow drawing controls.

The game library is stored in SQLite at `~/Library/Application Support/HOS Board/games.sqlite` and survives restarts. **Save to library** saves a snapshot of the recording; exporting PGN and starting a new game also add saved games to the library. Existing PGN files in the app's `Games` archive folder are imported automatically without changing the originals. Exact canonical-game duplicates are skipped. The current recording continues to autosave separately; a new move does not create another library entry until you save it.

**Game library… → Dropbox… → Merge with Dropbox** combines saved games on this Mac with a cloud library using the Dropbox API. Exact duplicates are skipped; differing versions and original PGN imports are preserved. Connect the same Dropbox account and app key on your other Macs to merge their games too. Merging is manual and never deletes games. [Dropbox setup and merge behavior](docs/dropbox-games.md) explains the one-time app registration, connection, and conflict handling.

**Game library… → Edit details…** edits any saved or imported game in place. **New game…** creates a new library entry with its details. For a new or ongoing recording, use **Recording… → Edit game details…**; these details autosave with the recording and are included when saving to the library.

The editor includes game name (`Title`), White/Black names, date, event, site, round, result, ratings, ECO, opening/variation, time control, annotator, event/UTC dates, UTC time, termination, and source. Additional PGN tags can be added, edited, or removed. Imported descriptive tags are preserved. Use `YYYY.MM.DD` for dates, with `?` digits when unknown. Save commits the draft; Cancel discards it. Starting-position and recorded-position tags are managed by the app so metadata edits cannot change the game moves. Editing an existing entry keeps its database identity and move history; exact duplicate conflicts leave it unchanged. Selected-game PGN export uses the edited details, while original-import export keeps the original source.

The library supports search across game details, reopening games in Analysis or Performance, and PGN export. **Export PGN → Original import** exports the entire original PGN batch, including its annotations and variations. Board playback uses the validated main line. Imports reject a malformed or illegal batch without adding partial games. UTF-8 and Windows-1252 PGN are supported, including standard-chess FEN starting positions (up to 32 MB / 5,000 games per import).

Classic ChessBase **`.cbh`** databases can be imported with their `.cbp`, `.cbt`, `.cbc`, `.cbs`, `.cbg`, and `.cba` companion files in the same folder (up to 256 MB / 5,000 games). The bundled native reader converts game details and main lines, including custom starting positions and promotions. ChessBase annotations, side variations, and multimedia are not imported; retain the original database. **`.cbv`, `.cbf`, `.2cbh`, and `.2cbv` are not directly supported**: export to PGN or a classic CBH database in ChessBase first. No ChessBase installation or network service is required to read classic CBH.

The CBH reader uses [libcbh](https://github.com/rolandlo/libcbh); provenance, licensing, and the local patch are documented in `Vendor/libcbh/HOS-NOTICE.md`. Its source and rebuild script are included inside the app bundle. `make test-display` checks unassisted Display recording, USB settling, persistence, and observed-game replay. `make test-library` checks persistence, rollback, migration, duplicate handling, source preservation, and CBH imports against upstream PGN references.

### Performance — follow a game on the physical board

1. Choose **Performance**, load or select a game, and choose the position where you want to begin. The board view shows the position to set on the physical board.
2. Connect the HOS board and click **Start guidance**. If the setup differs, the differing squares flash until the physical board matches the selected position exactly.
3. Follow the next move shown in the pane. Its source and destination flash in turn, one square at a time: 350 milliseconds on, then 150 milliseconds off. Castling includes the rook's squares; en passant includes the captured pawn's square. Promotion requires the specified replacement piece. Other misplaced pieces are also highlighted for correction.
4. Complete the move on the board. When the exact next position remains stable for about 450 milliseconds, the game advances and guides the following move. Partial moves and other positions do not advance the cursor.

**Pause guidance**, changing modes, disconnecting, or reaching the end stops guidance. Connected-board LEDs are cleared when guidance stops; a disconnected board is cleared when it reconnects. Choosing another position or game also pauses guidance for setup. Starting again requires the physical board to match the selected position before any further move can advance it.

Loaded PGN Analysis and Performance never add their reviewed or performed moves to the live recording. Live board Analysis records validated legal moves; Display records observed transfers without adjudication. On returning to Display, restore the original recorded position before continuing that game, or use **Recording… → New game…** to begin another. A board left on a legal successor from playback cannot silently become a recorded live move.

The Performance start/pause controls were exercised with the connected board without reported USB errors. Visual confirmation of the repeated physical LED pulses and a complete replay including special moves remain to be verified. The October 14 calibration below established single-square illumination and clearing.

### Saved games

The current game is automatically saved at:

```text
~/Library/Application Support/HOS Board/current-game.json
```

Starting another game archives the previous game's PGN in:

```text
~/Library/Application Support/HOS Board/Games/
```

These autosave and archive files are local to this Mac. Save a recording to the library and use **Merge with Dropbox** to include it in the cloud library. **Export…** can also export to any chosen folder. Saved moves are replayed through the rules engine when restored; the app does not trust saved board snapshots as legal game history.

### Scope

This is a board display, recorder, game browser, and guided playback app with optional Dropbox library merging. It does not provide chess clocks, time-forfeit decisions, touch-move enforcement, competition arbitration, engine opponents, or online play. The live recorder begins from the standard position; imported PGN games can use a supported FEN setup for Analysis and Performance.

In live Analysis, the recorder handles checkmate, stalemate, proven insufficient-material positions, fivefold repetition, and the seventy-five-move limit. Display disables automatic results. Automatic material detection covers kings only, a lone bishop or knight against a king, and bishop-only material with every bishop on the same square color. It does not attempt to prove every blocked or otherwise dead position. The current interface provides no draw-claim assistance; **Enter result** can record an agreed or externally determined result.

## Three-mode validation — October 15, 2026

Version 0.3.0 builds and passes strict ad-hoc code-signature verification. `make test` passes the packet codec suite and 400 checks: 49 rules, 120 recorder, 56 session, 128 PGN, and 47 study checks. The study tests use synthetic sensor snapshots to cover stable advancement, interrupted moves, captures, castling, en passant, promotion, synchronization, and mode isolation.

The native app was checked with the USB board connected: Display rendered the physical position without square buttons or assistance; a two-game PGN loaded through the file picker; Analysis advanced the memory board to e4 and selected the second game; Performance started guidance for e2/e4 and paused; returning to Display removed guidance. The existing saved recording's SHA-256 was unchanged through review and replay testing. These UI and software checks do not establish a complete physical replay or visual confirmation of the LEDs.

## Historical validation — October 14, 2026

The updated native app builds and opens on this Mac, with the USB board connected and its standard starting position recognized. The move pane and PGN tab were checked in the native window. Copy PGN displayed its confirmation, and Save PGN wrote a file that parsed without errors in an independent PGN reader. Automated checks pass: 45 rules checks, 94 recorder checks, 33 session checks, and the recorded-packet codec suite. Independent comparison against `python-chess` 1.11.2 matched 900 positions and 19,961 legal move/SAN/successor-position cases. See [PGN and rules validation](docs/pgn-validation-2026-10-14.md) for evidence and the remaining physical-move verification.

The [earlier viewer validation](docs/app-validation-2026-10-14.md) records the previous milestone: live USB positions, board flipping, reconnect, and timed square LEDs. It predates game recording.

The initial hardware calibration decoded the full starting position, e2-e4, and g8-f6. The user confirmed that e4's LED illuminated the correct square and then cleared. Those historical checks establish square mapping and transport behavior; they do not establish PGN recording on hardware.

The observed device is manufacturer `ZMARTFUN`, product `All`, USB vendor/product ID `0925:1010`. Its descriptor advertises 32-byte input reports, 1-byte output reports, report ID 0, and no feature reports. No custom kernel driver is required by this implementation.

## Tests

```sh
make test
```

`make test` runs the codec, rules, recorder, session, PGN import, study, Display, metadata, engine, and library suites without opening the app or connecting to hardware. It builds the CBH reader when needed. Tests cover recorded sensor reports, legal move generation and notation, special moves, move settling and corrections, PGN output and import, game results, saved-game replay, session persistence, playback synchronization, guidance-square selection, recording isolation across modes, library persistence, and engine cancellation/timeouts. The codec rejects clock/status reports and unknown piece codes rather than displaying them as empty squares. Engine parser and simulated-process checks always run; real Stockfish checks are explicitly skipped when Stockfish is not installed.

To run only the new PGN and study suites:

```sh
make build/pgn-tests build/study-tests
./build/pgn-tests
./build/study-tests
```

An optional reference comparison requires `chess==1.11.2` in an isolated Python environment:

```sh
make check-reference PYTHON=/path/to/venv/bin/python
```

The production app has no Python or third-party chess-library dependency. Legal-move tree counts are checked against standard positions also used in [Stockfish's perft tests](https://github.com/official-stockfish/Stockfish/blob/master/tests/perft.sh). PGN headers and SAN output follow the [PGN specification](https://www.saremba.de/chessgml/standards/pgn/pgn-complete.htm).

## Diagnostic tools

### USB metadata

```sh
make probe
```

This compiles and runs `tools/hid-probe.swift`, filtering for USB identity `0925:1010`. The probe only inspects metadata; it does not open devices or send hardware commands. Run `build/hid-probe --help` for additional filters.

### Live calibration reader

```sh
make reader
```

This starts a read-only listener for up to 20 minutes. It prints JSON lines for changed positions and other report types, including raw hex and native square indices. Duplicate positions are suppressed. It sends no LED or configuration commands.

Native square indices run from a1=0 through h1=7, then a2=8, ending at h8=63: `8 * (rank - 1) + file`, with a=0 through h=7. Each input byte stores the lower-index square in its low nibble. Calibration confirmed e2-e4 at indices 12/28 and g8-f6 at indices 62/45.

### LED calibration

```sh
make build/hid-led
build/hid-led e4
build/hid-led clear
```

The standalone LED tool lights e4 for 15 seconds and then clears all LEDs. The `clear` command clears immediately. If the tool is interrupted before its timer finishes, run the clear command afterward. The app's Performance mode uses repeated single-square pulses; Display keeps guidance off; Analysis can light candidate moves.

## Protocol and development references

- [PGN and rules validation](docs/pgn-validation-2026-10-14.md)
- [Historical viewer validation](docs/app-validation-2026-10-14.md)
- [Verified live calibration results](docs/calibration-2026-10-14.md)
- [Recorded position reports](captures/live-calibration-2026-10-14.jsonl)
- [Observed device metadata](captures/device-2026-10-14.json)
- [Protocol reference notes](docs/protocol-notes.md)
- [Original development notes and milestones](docs/development-plan.md)

## Existing Mac support research

The initial research identified ChessConnect as another route for online play: its site lists macOS support, its changelog records HOS LED support, and ZMF's setup guide selects USB HID for House of Staunton boards. Chrome with ChessConnect has not been tested with this particular board.

- [ChessConnect](https://chessconnect.de/)
- [HOS LED support changelog](https://chessconnect.de/changelog/)
- [ZMF installation guide](https://zmfchess.com/chessconnect-quick-installation-guide/)

### Stockfish analysis

`make app` bundles the official Stockfish 19 macOS engine, so Analysis works without a separate installation. The first build downloads the pinned release into `.build/Stockfish-19` and verifies its SHA-256; subsequent builds use the cache. For an offline build, copy the official `stockfish-macos-universal.tar.gz` into that cache directory first. The app prefers its bundled engine and also supports `/opt/homebrew/bin/stockfish` and `/usr/local/bin/stockfish` as fallbacks. Stockfish runs locally as a separate UCI process; no account or network connection is needed for analysis. The matching source, build scripts, license, and attribution ship in `Contents/Resources/Stockfish`. See [Stockfish](https://stockfishchess.org/) and the [official release](https://github.com/official-stockfish/Stockfish/releases/tag/sf_19).

In **Analysis**, choose **Live board** to analyze and record a physical game, or **Loaded PGN** to inspect saved positions. Live analysis uses the legal recorded position, including turn and move history, rather than guessing from lifted pieces or an arbitrary setup. Use **Recording… → New game…** to start another live game. Undo/Redo applies to the selected source. Loading a PGN switches to Loaded PGN automatically.

HOS USB and ChessUp Bluetooth recordings use these same rules and the same engine pane below the recording. ChessUp shows candidate highlights on screen; physical ChessUp LED control is unavailable.

The engine pane streams two ranked lines with SAN, depth, and scores from White's perspective (+ favors White, − favors Black, M denotes mate). Both candidates come from the same completed search depth. Green squares marked 1 show the best move's source and destination; red squares marked 2 show the second choice. Overlapping squares retain both colored borders. Red means second choice, not necessarily a bad move. One legal move produces one line; mate and stalemate have no suggestions.

Each position receives up to ten seconds of analysis on two threads with 64 MB hash. Changing position cancels the old search and removes stale results. Display and Performance stop analysis. Colors are on-screen only: the current USB protocol has no verified color-selection command. In both Live board and Loaded PGN Analysis, **Board LEDs** selects Best move (default), Second choice, or Off. The physical board must match the analyzed position before candidate squares flash. Castling includes both king and rook squares; en passant includes the captured pawn square. Lights clear on a mismatched or invalid snapshot, while a new position is being analyzed, or when switching to Display. Performance retains its recorded-move guidance.

Run `make test-engine` for parser, score perspective, bundled-engine discovery, observed-position validation, process timeout/cancellation, and terminal-position checks. After `make app` (or when Homebrew Stockfish is installed), it also checks real-engine MultiPV, position switching, and timed searches. This suite is included in `make test`.

### Play without USB

When no board is connected, Display and the **On-screen game** source in Analysis show the recorded position (or the starting position for a new game). Click a piece, then a destination, or drag and drop it. In Analysis, translucent gray dots mark legal destinations, moves are validated, and promotion offers queen, rook, bishop, and knight. Display has no destination dots or rule enforcement; piece transfers are recorded silently. PGN, autosave, Undo/Redo, and engine analysis update after each move.

In Loaded PGN Analysis, playing the next recorded move advances the cursor. A different move creates a separate in-memory variation, preserving the imported game. In offline Performance, tap or drag the expected recorded move to advance the rehearsal. Screen input is disabled whenever USB is connected. After offline play, match the physical pieces to the recorded position before continuing with USB.
