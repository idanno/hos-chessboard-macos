# Development plan and evidence

Research date: October 14, 2026.

## Confirmed locally

The user has the LED board connected by USB. `hidutil list` and the device-specific IORegistry entry identify manufacturer `ZMARTFUN`, product `All`, VID `0x0925`, PID `0x1010`, vendor-defined usage page `0xFF00`, usage `0xFF01`.

The descriptor is `0600ff0a01ffa1011580257f9520750809018102950109029102c0`. It defines 32 input bytes and one output byte, without a report-ID item. The API's report ID is consequently 0. Registry feature-report size is 0. Do not infer LED command bytes or piece encoding from report size alone.

## Architecture

- `HIDTransport`: match the VID/PID and usage, open the board non-exclusively, handle connection/removal, and receive reports using IOHIDDevice callbacks. Add bounded reconnection and clear permission/error reporting.
- `BoardProtocol`: a pure Swift decoder/encoder whose input/output can be tested with recorded packets. Keep firmware-dependent behavior separate from transport.
- `GameState`: validate stable board transitions and retain side-to-move, castling rights, en-passant state, and move counters. A sensed piece layout alone cannot supply all FEN fields.
- `LEDController`: map chess squares to verified hardware commands; clear temporary indications on completion/disconnect where possible.
- `MacApp`: SwiftUI display, settings, game recording, optional engine integration.

Use IOKit HID for the first broadly compatible macOS implementation. Evaluate Core HID later if the minimum OS target permits it. DriverKit is a fallback only if ordinary user-space HID access proves insufficient.

## Protocol investigation

The official ChessConnect 6.3.0 extension supplies an implementation reference for board input and LEDs; see [protocol notes](protocol-notes.md). Validate these facts on this device and seek a manufacturer specification or suitably licensed library where useful. If unavailable, capture the known-working application's traffic while changing one square/LED at a time and derive a reproducible protocol description. Public availability of a binary does not establish permission to copy its implementation.

Experiments should cover each piece type and color, empty squares, all board corners, orientation reversal, full/partial updates, move settling, disconnect/reconnect, and malformed or incomplete packets. Record firmware identity when available. Do not flash firmware or send undocumented commands as part of discovery.

For LEDs, establish command structure, square index, on/off behavior, all-clear, multiple simultaneous LEDs, persistence, and rate limits before implementing move guidance. The one-byte output descriptor is a transport constraint to validate, not sufficient proof of the LED protocol.

## Milestones

1. **Discovery:** metadata probe detects the connected board and records its report sizes.
2. **Input:** receive raw packets and display a validated 64-square position. Unit-test decoding using captured samples.
3. **Output:** demonstrate a known LED command and all-clear on hardware.
4. **Game:** complete local games including special moves and corrections; save PGN.
5. **Integration:** choose Stockfish, a specific Mac chess GUI, or an online service and implement its supported interface. UCI controls an engine; it is not a universal physical-board API.
6. **Distribution:** app packaging, signing/notarization, permissions, and an installer if needed.

## Sources

- [ZMF quick setup](https://zmfchess.com/chessconnect-quick-installation-guide/) specifies USB HID for House of Staunton.
- [House of Staunton LED board](https://www.houseofstaunton.com/products/the-house-of-staunton-electronic-sensory-chess-board-e-board-with-leds) describes piece identification and square LEDs; lists ChessConnect support across operating systems. The exact retail SKU/firmware of this unit has not been confirmed.
- [ChessConnect](https://chessconnect.de/) lists macOS as a tested platform.
- [ChessConnect changelog](https://chessconnect.de/changelog/) identifies LED-board support in version 3.5; this is a historical addition, not a claim that 3.5 is the current version.
- [Apple IOHIDDevice user-space API](https://developer.apple.com/documentation/iokit/iohiddevice_h_user-space) supports device properties and input/output reports.
- [Apple IOHIDManager](https://developer.apple.com/documentation/iokit/iohidmanager_h) supports discovery and removal notifications.

## Open decisions

Desired first application: standalone local play/analysis, PGN recording, online games, or compatibility with an existing Mac GUI. Physical orientation, initial-position decoding, e2-e4, g8-f6, and the e4 LED/clear commands have been verified on hardware. Exact firmware and broader input/output behavior remain to be verified. See [calibration results](calibration-2026-10-14.md). No assumption of DGT protocol compatibility is made.

## Completed hardware milestone

The October 14 live calibration verified standard setup, white-pawn and black-knight moves, and e4 illumination/clear confirmed by the user. The native reader and LED tool are saved in `tools/`; the trace and result notes are retained in `captures/` and `docs/`.

## Native viewer milestone

`Sources/HIDTransport.swift`, `Sources/BoardPosition.swift`, and `Sources/HOSBoardApp.swift` now implement the native live-position viewer. `make app` packages `build/HOS Board.app`; `make run` opens it. Live changes, board orientation, Reconnect, and the timed square-light control were exercised on the connected board. `make test` passes the recorded-packet codec suite. See [app validation](app-validation-2026-10-14.md) for evidence and remaining coverage. Game-state interpretation and integrations remain the next milestones.

## PGN and rules milestone

The native app now contains a legal-move engine, physical-position reconciliation, SAN/PGN recording, game results, undo, and local save/resume. The move list and PGN pane sit next to the live board. Automated rules, recorder, session, and codec checks pass; independent reference comparison and native PGN export checks also pass. See [PGN validation](pgn-validation-2026-10-14.md) for exact evidence and scope. Engine play, custom setup, PGN import, and online integrations remain future work.
