# HOS Board for Windows 11

Windows 11 ARM64 and Intel/AMD x64 port of HOS Board, version 0.4.3. The original macOS application remains at the repository root. The interface and operating-system integrations have been rewritten in C#/.NET. Chess rules, recording semantics, protocol behavior, PGN format and the CBH reader are derived from the supplied source.

## Run

Use **HOS-Board-ARM64** on an ARM Windows 11 PC, or **HOS-Board-x64** on an Intel/AMD 64-bit Windows 11 PC. Open **HOS Board.exe**. Keep all files in its folder together. Each build includes its own .NET runtime, Stockfish 19 and CBH converter.

These are portable builds. Recordings, SQLite library, preferences and encrypted Dropbox credentials are stored in the **Data** folder beside the executable. Back up this folder before replacing an installation. A new Data folder is created at first launch. Personal recordings and credentials are not part of this source tree.

HOS Board keeps the computer and display awake while its window is open, including when minimized. Closing the app returns control to your usual Windows idle timers.

HOS USB recognizes a complete starting or saved position with White at either end of the physical board. Recording, analysis, rehearsal and LEDs use the detected orientation, which is remembered between launches. **Flip board** changes only the on-screen view. The status line explains when recording is waiting for setup or synchronization.

The app starts in Display. Select HOS USB or ChessUp Bluetooth and use Reconnect as needed. Only the selected transport runs. HOS uses the standard Windows HID driver, vendor 0925 / product 1010. No firmware update or replacement USB driver is performed.

## Features

- Display: unassisted live board, unrestricted observed move recording, neutral notation, autosave, new-game archiving, Undo/Redo, metadata, entered results, copying and exporting PGN. Illegal or out-of-turn transfers are retained in the HOSPositions PGN extension.
- Analysis: legal-move recording, Stockfish's best and second lines, on-screen arrows, best/second/off HOS LED guidance, legal offline play, independent study continuations, missed-move recovery and entered missing sequences.
- Performance: main-line navigation and rehearsal, synchronization with the physical board, 450 ms HOS settling, 350 ms on / 150 ms off LED guidance, castling/en-passant/promotion squares, and isolation from the live recording.
- ChessUp Bluetooth: Nordic UART discovery, fragmented position decoding, move/promotion acknowledgments, position requests and reconnect. Start a local game on ChessUp itself; the board supplies its internally tracked position. Physical LED guidance remains HOS-only.
- SQLite library: search, duplicate detection, transactional imports, editable details, PGN export and original-import preservation.
- PGN: UTF-8 and Windows-1252, main lines, FEN setups, comments/variations retained in original imports; up to 32 MB / 5,000 games.
- Classic CBH: native libcbh converter with all seven companion files; up to 256 MB / 5,000 games. Other ChessBase formats require export to PGN or classic CBH.
- Dropbox: manual additive merge compatible with the Mac format at /games-library-v1.json, OAuth PKCE, Windows DPAPI credential protection, content hashes and revision-conflict retries.

Kingside and queenside castling are recorded as one O-O or O-O-O move for either color. In Display, moving the king or rook first may briefly show that piece move; placing the other piece combines it into castling. Analysis waits for the complete position, or lets you confirm an ordinary rook or king move.

Use the **Open** selector to switch between live recording and study games. **Study recording** opens an independent review copy. Right-drag draws a green arrow; Shift-right-drag draws red. Arrows clear after moves/navigation. Arrow keys navigate in Analysis/Performance unless a text field or dialog is active. Ctrl+N archives the previous recording and starts another game.

After Undo or returning from study, restore the physical board to the recorded position before recording resumes. Display does not arbitrate chess rules or announce automatic results. The program does not provide chess clocks, an engine opponent, online play or firmware updates.

For Dropbox, use the same app-folder app key and account as on the Mac, with files.content.read and files.content.write permissions. Complete authorization yourself in the system browser, then paste its displayed authorization code into the app.

## Validation and remaining checks

The validation folder contains machine-readable results. Both architectures pass 141 regression checks covering rules, recording, PGN, SQLite, cloud format, ChessUp decoding, CBH and Stockfish. Intel x64 execution was tested under Windows x64 emulation on the available ARM64 PC; a physical Intel PC has not been tested. Independent comparison with python-chess 1.11.2 matched 903 positions and 28,550 legal-move, SAN and successor-position cases.

Live ARM64 HOS tests established USB input, recording of ten physical half-moves, autosave, restart/reconnect without duplicated moves, and Stockfish analysis. Windows LED writes succeeded, and the user confirmed e2/e3 flashing in turn. Automated sensor-frame tests cover castling for both colors and sides, every king/rook lift-and-place order, duplicate reports, ordinary moves, PGN/save reload, and Undo/Redo. On November 25, a USB reconnect restored piece detection and the live scoresheet/autosave correctly recorded White kingside and Black queenside castling. Physical testing of every remaining special-move case, ChessUp hardware, and an actual Dropbox account merge remain unverified on Windows.

The original CBH reference PGNs contain two documented defects. Tests use the original project's corrections: compare the first 56 standard-result games in BielMTO and correct the reference-only "4. Qd2" typo to "14. Qd2". Original fixtures are unchanged.

This is a first Windows port. The included tests and live checks do not establish that every device, firmware and long-game scenario has been exercised.

## Rebuild

From the Windows folder, use PowerShell 7, .NET SDK 10.0.403 or a compatible .NET 10 SDK, LLVM-MinGW 20261020 (UCRT), and the official Windows ARM64 and x64 Stockfish 19 executables. Native executables and runtime build products are generated locally; this branch tracks their source and build instructions.

    pwsh -File tools/build-windows.ps1 -DotnetPath C:\tools\dotnet\dotnet.exe -LlvmBin C:\tools\llvm-mingw\bin -StockfishArm64 C:\engines\stockfish-arm64.exe -StockfishX64 C:\engines\stockfish-x64.exe

The script builds build/win-arm64 and build/win-x64. Microsoft Windows SDK .NET projections restore from NuGet. Tool sources:
- https://dotnet.microsoft.com/download/dotnet/10.0
- https://github.com/mstorsjo/llvm-mingw/releases/tag/20261020
- https://github.com/official-stockfish/Stockfish/releases/tag/sf_19

Run only one HOS Board instance against the physical board at a time.

Run regression checks with the built application:

    & '.\HOS Board.exe' --test 'test-results.json' 'path\to\tests\Fixtures\CBH' | Out-Null

The independent comparison is reproducible with `python tests/compare-python-chess.py "path/to/HOS Board.exe"` after installing `chess==1.11.2`.

A read-only USB probe is available as --probe followed by a JSON output path. A restricted build sandbox may deny the HID device even when the normal desktop app can open it. --data-dir selects a separate recording/library directory for testing.

This Windows folder includes the C# port, native helper, libcbh source/license, fixtures, and build scripts. The original macOS source and documentation are in ../Sources and ../docs. Third-party provenance and licenses are in THIRD-PARTY-NOTICES.txt and licenses/.

