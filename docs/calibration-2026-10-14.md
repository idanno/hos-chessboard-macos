# Native macOS live calibration — October 14, 2026

Result: first native input/output milestone passed on the connected ZMARTFUN board, USB VID/PID `0925:1010`, using user-space IOKit HID.

| Check | Observed result |
|---|---|
| Initial setup | All 32 pieces decoded in the standard starting position |
| White pawn e2-e4 | Index 12 changed 6→0, then index 28 changed 0→6 |
| Black knight g8-f6 | Index 62 changed 10→0, then index 45 changed 0→10 |
| Lift/place handling | Each move generated separate lift and placement position reports |
| e4 LED | Output byte 128, report ID 0; IOKit returned success |
| LED clear | Output byte 186, report ID 0; IOKit returned success |
| Human confirmation | User confirmed e4 lit and went off after about 15 seconds |

Board input was received without initialization or polling output commands. Square indexing is `8 * (rank - 1) + file`, with a=0. Each report contains 64 four-bit square values packed into 32 bytes, low nibble first. The board's first row is White's home rank.

The exact initial report was `432551346666666600000000000000000000000000000000cccccccca98bb79a`.

The final verified piece placement (FEN placement field only) is `rnbqkb1r/pppppppp/5n2/8/4P3/8/PPPP1PPP/RNBQKBNR`. No side-to-move or castling metadata is claimed from the hardware alone.

Evidence: `captures/live-calibration-2026-10-14.jsonl` contains the changed-position reports with raw hex, native square values, diffs, and UTC timestamps. Duplicate unchanged positions were suppressed. Assertions verified that only indices 12/28 changed for the white move and 62/45 for the black move.

Tools: `tools/hid-read.swift` reads changed positions for a bounded 20-minute session; `tools/hid-led.swift` performs a single 15-second LED indication and clear. They are calibration utilities, not a completed chess application. The completed test listener was stopped and the LEDs were cleared.

Follow-up: the native application UI and reconnect control were subsequently built and exercised; see [app validation](app-validation-2026-10-14.md). Remaining work includes stable game-state handling, special moves, physical unplug/replug validation, broader LED coverage, and integrations.
