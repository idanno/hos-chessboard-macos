# HOS USB HID protocol reference

Research date: October 14, 2026. These are original interoperability notes derived from an existing implementation, not copied source code or a manufacturer specification. Live calibration has now confirmed the initial-position decoding, two piece moves, and e4 LED on/clear on this unit; see [calibration results](calibration-2026-10-14.md). Other command behaviors remain reference-derived.

## Provenance

Inspected the officially distributed [ChessConnect Chrome extension](https://chromewebstore.google.com/detail/chessconnect/dmkkcjpbclkkhbdnjgcciohfbnpoaiam), reported manifest version 6.3.0. The HOS implementation appears in `dist/chesscomcontent.js`; source-map paths identify `scripts/boards/staunton/stauntonboard.ts`, `stauntonhidboard.ts`, and `ledlighter.ts`. Original TypeScript source contents were not included. No reuse license was established, so use these as protocol facts and implement our own transport/codec.

## Transport

The reference selects HID vendor `0x0925` without restricting the product ID. Our particular connected board independently reports product ID `0x1010`. Use the observed VID/PID plus vendor-defined usage to target this unit. The reference sends output with report ID 0; local descriptor sizes are 32 input bytes, one output byte, and zero feature bytes.

## Position input

The implementation accepts a 32-byte position report whose first byte is not `0xFF`. For square index `n = 8 * row + column`, inspect byte `n / 2` using integer division. Even square indices use the low nibble; odd indices use the high nibble.

| Value | Piece |
|---|---|
| 1 | White king |
| 2 | White queen |
| 3 | White rook |
| 4 | White knight |
| 5 | White bishop |
| 6 | White pawn |
| 7 | Black king |
| 8 | Black queen |
| 9 | Black rook |
| 10 | Black knight |
| 11 | Black bishop |
| 12 | Black pawn |

Other nibble values are treated as empty by the reference. Preserve unknown raw values in diagnostics until hardware observations establish their meaning. Traffic beginning `FF CA` is handled as clock data, not a board position.

Confirmed on this unit: row 0 is rank 1, column 0 is file a. Square index is `8 * (rank - 1) + file`, with a=0 through h=7. The initial position, e2-e4 (12 to 28), and g8-f6 (62 to 45) agree with this mapping.

## LED output

The reference sends one output byte with report ID 0:

- Light a square: `100 + 8 * row + column` (decimal 100 through 163).
- Clear LEDs: decimal `186` (`0xBA`).

It serializes sends with approximately 50 ms between commands. Treat this as reference pacing, not a proven device limit. Verify orientation, whether lighting accumulates, persistence, and clear behavior on the board before enabling automated move guidance. Hardware verification: e4 command 128 followed by clear 186 both returned success; the user confirmed that e4 illuminated and then went off. Multiple simultaneous LEDs and persistence behavior still need testing.

## First hardware validation

1. Receive a short input trace without sending commands.
2. Compare against the actual position; test corner squares and all twelve piece codes.
3. Validate movement framing and settling; keep clock messages separate.
4. Send one known square LED command followed by clear, then confirm the physical square.
5. Capture reproducible fixtures for decoder and orientation tests.
