# PGN and chess-rules validation — October 14, 2026

## Implemented behavior

`ChessRules.swift` maintains a complete game position and generates legal moves. It handles king safety, pins, checks, castling rights and attacked transit squares, en passant, and promotion to queen, rook, bishop, or knight. SAN includes legal-move disambiguation, captures, promotion, castling, check, and checkmate.

`GameRecorder.swift` accepts a physical position only when it matches one legal successor of the recorded state. Temporary lifts, unfinished captures, partial castling, en passant, and promotion do not become recorded moves. Rook-first castling that also resembles a legal rook-only move requires either completing the castle or explicitly confirming the rook move. Recording starts from the standard initial position. Undo requires physical restoration before another move is accepted.

`GameSession.swift` waits 450 milliseconds for changed positions to settle, persists accepted games, and coordinates restore, export, and correction controls. `GamePane.swift` adds a move table, complete PGN view, player names, copy/save, undo, new-game, result, and draw-claim controls alongside the live board.

The current session is stored at `~/Library/Application Support/HOS Board/current-game.json`; starting a new game archives a previous game containing moves under `~/Library/Application Support/HOS Board/Games/`. **Save PGN…** opens a native save dialog with the default filename `HOS game.pgn`. Saved UCI moves are replayed and validated when a session is restored.

## Automated evidence

`make test` passes the existing recorded-packet codec suite and these additional checks:

| Suite | Checks | Coverage |
| --- | ---: | --- |
| Rules | 45 | Move-tree counts, castling, en passant pins, promotions, legal SAN disambiguation, checkmate, stalemate, material draws, FEN, and move serialization |
| Recorder | 94 | Sensor transitions, incomplete special moves, rook-first confirmation, undo, PGN, repetition and move-count draws, results, persistence replay, and invalid saved histories |
| Session | 33 | Settling, duplicate/malformed reports, connection handling, physical restoration, persistence, PGN archiving, and save-recovery paths |

Representative legal-move tree counts match standard reference positions:

| Position | Depth | Leaf positions |
| --- | ---: | ---: |
| Standard initial position | 4 | 197,281 |
| Kiwipete | 3 | 97,862 |
| Rook/en-passant ending | 4 | 43,238 |
| Promotion/castling test position | 3 | 9,467 |

The fixtures are also represented in the [Stockfish perft test suite](https://github.com/official-stockfish/Stockfish/blob/master/tests/perft.sh). Counts exercise combinations of legal moves beyond isolated examples.

Independent differential validation against `python-chess` 1.11.2 passed for **900 positions and 19,961 legal move/SAN/successor-position cases**. The reference library is used only for development checks. The native app uses its own dependency-free Swift rules implementation. Reproduce the optional comparison with `make check-reference PYTHON=/path/to/venv/bin/python` after installing `chess==1.11.2` in that environment.

## Native app and hardware evidence

The updated application builds and opens on the Mac. Its window shows the connected USB board, correctly recognizes the standard starting position, and reports White to move. The native PGN tab displays all seven standard headers and the ongoing result marker `*`. Copy PGN displayed its success feedback. The native Save PGN dialog wrote `/tmp/hos-pgn-ui-check.pgn`; `python-chess` parsed that exported file with `pgn.read_game` without errors. The window was returned to the Moves tab.

**Still pending:** recording physical e2-e4 and e7-e5 through the updated app and confirming the displayed PGN. Automated sensor-transition tests have passed; they are distinct from this remaining hardware interaction. No completed live PGN move sequence is claimed here yet.

The [earlier viewer validation](app-validation-2026-10-14.md) and [initial calibration](calibration-2026-10-14.md) remain historical evidence for USB input, square mapping, board orientation, reconnect, and LED control. Their e2-e4/g8-f6 observations predate the rules and PGN implementation.

## Rules and format scope

The implementation distinguishes current-position threefold/50-move draw claims from automatic fivefold/75-move draws. Checkmate takes precedence at the 75-move threshold. It detects stalemate and proven insufficient-material cases: kings only, one bishop or knight against a king, or bishop-only material confined to one square color. These choices are based on the [FIDE Laws of Chess](https://handbook.fide.com/chapter/E012023).

It does not enforce clocks, touch-move, competition procedures, or claims based on a declared intended move. It does not attempt to prove all dead positions involving blocked material. Player-entered **Result** actions support resignation, agreed draws, and externally determined results. There is no engine, online integration, custom-position setup UI, or PGN import in this milestone.

PGN export includes the standard headers, escaped tag values, SAN movetext, and the result marker; movetext is wrapped for export. Format reference: [Portable Game Notation Specification and Implementation Guide](https://www.saremba.de/chessgml/standards/pgn/pgn-complete.htm).
