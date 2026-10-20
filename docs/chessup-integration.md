# ChessUp Bluetooth integration

The app has separate HOS USB and ChessUp BLE adapters behind a single-board
coordinator. Switching adapters disconnects the previous source and invalidates
its cached positions. Late callbacks from a stopped adapter are ignored.

ChessUp is treated as a source of its own **game position**, not as a raw
piece-recognition board. This distinction matters for arbitrary setups,
illegal moves, and playback synchronization. Live recording still requires
the standard starting position or a match with the existing recording.

## Protocol sources

The implementation was written independently from these public protocol
references:

- [WhitePawn ChessUp driver, MIT](https://github.com/mono424/chessupdriver):
  `lib/ChessUpProtocol.dart`, `lib/messages/in/BoardPositionMessage.dart`,
  `lib/messages/in/MoveFromBoardMessage.dart`, and message definitions.
- [Bluecheese](https://github.com/atomice1/bluecheese): corroborates the BLE
  service, 73-byte board snapshot, move acknowledgments and promotion messages.
- [Bryght Labs developer's PC utility](https://github.com/Kevin-BryghtLabs/chessup-pc):
  `ChessupBLE.py` independently confirms the ChessUp name and Nordic UART
  service/characteristics. Its screenshot-transfer commands are not used.

The service UUID is `6E400001-B5A3-F393-E0A9-E50E24DCCA9E`. The host writes to
`6E400002-…` with a response and subscribes to `6E400003-…`. A matching device
name alone never authorizes writes: both characteristics and their required
properties must also be discovered.

Position query: `67 00`. The response starts with `67`, followed by 64 piece
codes in a1 through h8 order and eight state bytes. The total length is 73;
the older Dart decoder's declared length of 72 is inconsistent with its own
access to byte 72. The app validates the complete frame before creating a
canonical board position. It does not infer piece types from occupancy.

The app requests an initial position, refreshes on move/promotion events, and
polls at most once per second with only one position query outstanding.
Writes are serialized. A missing response invalidates the current snapshot;
an extended timeout disconnects instead of leaving an apparently live board.
No board reset, configuration, new-game, LED, or firmware command is sent.

Resolved ChessUp snapshots bypass the raw-sensor debounce in `GameSession`.
In synchronized live Analysis, a missed intermediate snapshot can be repaired
only if exactly one legal two-ply sequence reaches the reported placement.
The search is bounded and transactional, respects game-ending rules, and
rejects ambiguous histories such as a promotion whose piece was then captured.
Restoration and Undo retain their automatic synchronization barriers. The
explicit **Recover missed moves** action can reconcile one or two plies after
restoration; paused review must still synchronize normally. Passive Display
recordings and raw HOS sensor debounce retain their existing rules.
For longer or ambiguous gaps, **Enter missing moves…** accepts a player-supplied
sequence of at most 16 plies. It validates all moves and the final board match
on a copy before committing, so an invalid or incomplete sequence changes
nothing. The app does not infer the order of independent moves from placement.

## Verification

`make test-boards` checks protocol decoding and board-source lifecycle without
accessing Bluetooth or USB. `make app` builds and signs the CoreBluetooth app
with a Bluetooth usage description.

On October 20, 2026, the complete test suite passed, including 514 ChessUp
decoder checks and 27 transport-selection/lifecycle checks. Version 0.4.0
built and passed strict ad-hoc signature verification. An isolated native app
confirmed the board picker, visible permission status, and disabled unsupported
LED controls in Analysis. After correcting the test app's packaging and granting
its Bluetooth permission, it discovered and connected to the user's ChessUp,
read the complete standard starting position, and stayed connected for over
30 seconds without an error. After the user started a local game on the board
and physically moved **e2–e4**, the app received the new position and recorded
`1. e4 *` with one ply and no reported error. Diagnostics showed placement
`rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR` and game FEN
`rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1`.
Using the app's **Reconnect** button disconnected and rediscovered the board,
then restored that position without an error or a duplicate move; the recording
remained at one ply.
The user's normal saved-game file remained unchanged during the isolated tests.
The updated main app was then relaunched and connected to ChessUp, displaying
the same e4 position. Its existing 10-move recording and notation were preserved;
the test move was not inserted into that game. The main app rewrote the save
using the current format, so the file was no longer byte-identical after launch.

The subsequent Analysis fix bundles official Stockfish 19. The missing engine,
not a ChessUp mode restriction, caused the empty analysis pane. All 46 engine
checks passed, including real-engine MultiPV, position switching, cancellation,
and timed completion. After rebuilding and verifying the app signature, the
main app reconnected to ChessUp and displayed two completed analysis lines
beneath the user's `1. d4` recording. Its recorded moves and metadata were
preserved. Both board sources retain the same Analysis rules and settings.

A later recording interruption exposed the shared sensor debounce dropping
completed ChessUp positions and leaving the recorder behind the board.
The resolved-position path and bounded recovery now have regression coverage.
The user's recording ended at `3…Bf5`, while ChessUp had four further plies;
their order was confirmed by the user as `4. c3 e6 5. Nf3 Nf6`. The native
**Enter missing moves…** action validated that sequence against the connected
board and saved it exactly once, preserving the original six plies and metadata.
The scoresheet and board then matched, the recovery controls disappeared,
and Stockfish analyzed the new White-to-move position. Recorder and session
suites passed 227 and 114 checks, respectively.

The exact board model and firmware are not yet identified. Captures,
promotion, castling, and en passant remain unverified on this board.
Public protocol compatibility does not establish that these checks have passed.
