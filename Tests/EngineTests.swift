import Foundation
import Darwin

@main
struct EngineTests {
    static var checks = 0
    static func check(_ value: Bool, _ message: String) {
        checks += 1
        if !value { fatalError(message) }
    }
    static func wait(_ condition: () -> Bool, seconds: Double = 5) {
        let end = Date().addingTimeInterval(seconds)
        while !condition() && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    }
    static func main() throws {
        try testExecutableDiscovery()
        testMultiPVBatches()
        let initial = ChessState.initial
        let parsed = EngineLine.parse("info depth 12 multipv 1 score cp 35 nodes 40 pv e2e4 e7e5 g1f3", state: initial)!
        check(parsed.score == "+0.35" && parsed.notation == "1. e4 e5 2. Nf3", "White score and SAN")
        let black = initial.applying(initial.move(uci: "e2e4")!)
        let reply = EngineLine.parse("info depth 10 multipv 2 score cp 25 pv e7e5", state: black)!
        check(reply.score == "-0.25" && reply.notation == "1… e5", "Black score converts to White perspective")
        check(EngineLine.parse("info depth 10 multipv 1 score mate -3 pv e7e5", state: black)?.score == "+M3", "Mate perspective")
        check(EngineLine.parse("info depth 10 multipv 1 score cp 0 pv e7e5", state: black)?.score == "+0.00", "Zero score does not acquire a negative sign")
        check(EngineLine.parse("info depth 10 multipv 1 score mate \(Int.min) pv e7e5", state: black)?.score == "+M\(Int.min.magnitude)", "Extreme engine score does not overflow when changing perspective")
        check(EngineLine.parse("info depth 10 multipv 1 score mate \(Int.min) pv e2e4", state: initial)?.score == "−M\(Int.min.magnitude)", "Extreme mate distance does not overflow its absolute value")
        check(EngineLine.parse("info depth 10 multipv 1 score cp 20 lowerbound pv e2e4", state: initial) == nil, "Bounds are not exact ranked results")
        check(EngineLine.parse("info depth 10 multipv 1 score cp 20 pv e2e5", state: initial) == nil, "Illegal first move rejected")
        check(EngineLine.depth(in: "info depth 20 multipv 1 score cp 35 pv e2e4") == 20, "Depth extraction feeds the stale-line filter")
        check(EngineLine.depth(in: "info string no depth token") == nil, "Lines without depth are skipped early")
        check(EngineLine.depth(in: "info depth") == nil, "Truncated depth is skipped early")
        let second = EngineLine.parse("info depth 12 multipv 2 score cp 20 pv d2d4", state: initial)!
        check(AnalysisGuidance.squares(state: initial, physicalCodes: initial.codes, lines: [parsed, second], rank: 1) == [12, 28], "Best move LED squares")
        check(AnalysisGuidance.squares(state: initial, physicalCodes: initial.codes, lines: [parsed, second], rank: 2) == [11, 27], "Second choice LED squares")
        check(AnalysisGuidance.squares(state: initial, physicalCodes: black.codes, lines: [parsed], rank: 1).isEmpty, "Mismatched board clears LEDs")
        check(AnalysisGuidance.squares(state: initial, physicalCodes: nil, lines: [parsed], rank: 1).isEmpty, "Invalid snapshot clears LEDs")
        check(AnalysisGuidance.squares(state: initial, physicalCodes: initial.codes, lines: [parsed], rank: 0).isEmpty, "Off clears LEDs")
        check(AnalysisGuidance.squares(state: initial, physicalCodes: initial.codes, lines: [], rank: 1).isEmpty, "Pending search clears LEDs")
        let castle = ChessState(fen: "r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1")!
        let castleLine = EngineLine.parse("info depth 12 multipv 1 score cp 20 pv e1g1", state: castle)!
        check(AnalysisGuidance.squares(state: castle, physicalCodes: castle.codes, lines: [castleLine], rank: 1) == [4, 5, 6, 7], "Castling lights king and rook squares")
        let missing = EngineAnalysis(executable: "/missing/stockfish")
        missing.analyze(state: initial)
        wait({ !missing.searching })
        check(missing.status.contains("Could not start"), "Unavailable engine has visible error")
        try testMockEngines(initial: initial, black: black)
        // Command-line tests are outside the app bundle. Exercise the same
        // discovery policy with the app produced by `make app` as our bundle.
        let appEngine = URL(fileURLWithPath: "build/HOS Board.app/Contents/MacOS/stockfish").path
        let executable = EngineAnalysis.discoverExecutable(bundledPath: appEngine)
        let engine = EngineAnalysis(executable: executable)
        let mate = ChessState(fen: "7k/6Q1/5K2/8/8/8/8/8 b - - 0 1")!
        engine.analyze(state: mate)
        check(engine.lines.isEmpty && !engine.searching && engine.status.contains("Checkmate"), "Terminal position has no move highlights")
        guard executable != nil else {
            print("SKIP: Real Stockfish integration checks (build the app or install Stockfish).")
            print("Engine tests passed (\(checks) checks).")
            return
        }
        engine.analyze(state: initial)
        wait({ engine.lines.count == 2 })
        check(engine.lines.count == 2, "Real Stockfish returns top two lines")
        check(engine.lines[0].depth == engine.lines[1].depth, "Ranks come from the same completed depth")
        check(engine.lines[0].moves.first != engine.lines[1].moves.first, "Distinct candidate moves")
        engine.analyze(state: black, positionCommand: "position startpos moves e2e4")
        check(engine.lines.isEmpty, "Position change immediately clears stale highlights")
        wait({ engine.lines.count == 2 })
        check(engine.lines.count == 2 && engine.lines.allSatisfy { black.legalMoves.contains($0.moves[0]) }, "Replacement position has legal Black suggestions")
        engine.analyze(state: initial)
        engine.analyze(state: black)
        engine.stop()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        check(engine.lines.isEmpty && !engine.searching, "Cancellation rejects queued engine output")
        engine.analyze(state: mate)
        check(engine.lines.isEmpty && !engine.searching && engine.status.contains("Checkmate"), "Terminal position has no move highlights")
        engine.analyze(state: initial)
        wait({ !engine.searching }, seconds: 14)
        check(!engine.searching && engine.lines.count == 2 && engine.status.contains("complete"), "Timed search completes and preserves results")
        engine.stop()
        print("Engine tests passed (\(checks) checks).")
    }

    static func testMultiPVBatches() {
        var output = EngineLineBatch()
        func receive(_ depth: Int, _ rank: Int, _ move: String, bound: String = "") -> [EngineLine]? {
            output.receive("info depth \(depth) multipv \(rank) score cp 20 \(bound) pv \(move)",
                           state: .initial, expectedCount: 2)
        }
        check(receive(17, 1, "e2e4") == nil, "A single candidate waits for its alternative")
        check(receive(17, 2, "d2d4")?.map { $0.moves[0].uci } == ["e2e4", "d2d4"], "Complete MultiPV output publishes together")
        check(receive(18, 1, "d2d4") == nil, "A deeper first candidate cannot reuse an old second rank")
        check(receive(17, 2, "e2e4") == nil, "A previous-depth second rank cannot duplicate the old best move")
        check(receive(17, 2, "d2d4") == nil, "A consumed batch cannot be updated by a stray second rank")
        check(receive(17, 1, "d2d4") == nil, "Same-depth reordering waits for a fresh second rank")
        check(receive(17, 2, "e2e4")?.map { $0.moves[0].uci } == ["d2d4", "e2e4"], "A complete same-depth update can reorder candidates")
        check(receive(18, 1, "e2e4") == nil && receive(18, 2, "e2e4") == nil,
              "Duplicate root moves never form a best/alternative pair")
        check(receive(18, 1, "e2e4") == nil, "Fresh partial result waits")
        check(receive(18, 1, "d2d4", bound: "lowerbound") == nil, "Bounded first rank begins a new unusable batch")
        check(receive(18, 2, "d2d4") == nil, "Exact second rank cannot combine with the first rank preceding a bounded update")
        check(receive(18, 1, "d2d4") == nil, "New exact batch starts after a bound")
        check(receive(18, 2, "e2e4")?.allSatisfy { $0.depth == 18 } == true, "Next complete exact batch recovers normally")
        check(receive(17, 1, "e2e4") == nil && receive(17, 2, "d2d4") == nil,
              "Older complete batches cannot regress published depth")
        var forced = EngineLineBatch()
        check(forced.receive("info depth 9 multipv 1 score cp 20 pv e2e4", state: .initial, expectedCount: 1)?.count == 1,
              "A single legal choice does not wait for a nonexistent second rank")
    }

    static func testExecutableDiscovery() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hos-engine-discovery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func candidate(_ name: String, executable: Bool) throws -> String {
            let url = directory.appendingPathComponent(name)
            try "#!/bin/sh\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: executable ? 0o700 : 0o600], ofItemAtPath: url.path)
            return url.path
        }
        let bundled = try candidate("bundled", executable: true)
        let firstSystem = try candidate("first-system", executable: true)
        let secondSystem = try candidate("second-system", executable: true)
        let nonExecutable = try candidate("non-executable", executable: false)
        let missing = directory.appendingPathComponent("missing").path
        check(EngineAnalysis.discoverExecutable(bundledPath: bundled, systemPaths: [firstSystem, secondSystem]) == bundled,
              "Bundled Stockfish takes precedence over system engines")
        check(EngineAnalysis.discoverExecutable(bundledPath: missing, systemPaths: [firstSystem, secondSystem]) == firstSystem,
              "Missing bundled engine falls back to the first installed engine")
        check(EngineAnalysis.discoverExecutable(bundledPath: nonExecutable, systemPaths: [missing, secondSystem]) == secondSystem,
              "Non-executable and missing candidates are skipped")
        check(EngineAnalysis.discoverExecutable(bundledPath: directory.path, systemPaths: [firstSystem]) == firstSystem,
              "An executable directory cannot be selected as the engine")
        check(EngineAnalysis.discoverExecutable(bundledPath: nil, systemPaths: [missing, nonExecutable]) == nil,
              "Discovery returns no engine when no executable file exists")
        check(EngineAnalysis.discoverExecutable(bundledPath: "build/engine-tests", systemPaths: []) == nil,
              "Runtime discovery does not select a working-directory-relative executable")
    }

    static func testMockEngines(initial: ChessState, black: ChessState) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hos-uci-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func fixture(named name: String, completes: Bool) throws -> String {
            let url = directory.appendingPathComponent(name)
            let script = """
            #!/bin/sh
            first=e2e4
            second=d2d4
            while IFS= read -r command; do
              case "$command" in
                uci) printf 'id name Fixture engine PID %s\\nuciok\\n' "$$" ;;
                isready) printf 'readyok\\n' ;;
                position*)
                  case "$command" in
                    *" b "*|*"moves e2e4") first=e7e5; second=d7d5 ;;
                    *) first=e2e4; second=d2d4 ;;
                  esac ;;
                go*)
                  printf 'info depth 12 multipv 1 score cp 35 pv %s\\n' "$first"
                  printf 'info depth 11 multipv 2 score cp 20 pv %s\\n' "$second"
                  printf 'info depth 12 multipv 1 score cp 35 pv %s\\n' "$first"
                  printf 'info depth 12 multipv 2 score cp 20 pv %s\\n' "$second"
                  printf 'info depth 10 multipv 1 score cp 10 pv %s\\n' "$first"
                  printf 'info depth 13 multipv 1 score cp 40 pv %s\\n' "$second"
                  printf 'info depth 12 multipv 2 score cp 35 pv %s\\n' "$first"
                  \(completes ? "printf 'bestmove %s\\n' \"$first\"" : ":") ;;
                quit) exit 0 ;;
              esac
            done
            """
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            return url.path
        }
        let complete = EngineAnalysis(executable: try fixture(named: "complete", completes: true), responseTimeout: 1)
        defer { complete.stop() }
        complete.analyze(state: initial)
        wait({ !complete.searching })
        check(complete.lines.count == 2 && complete.lines.allSatisfy { $0.depth == 12 }, "UCI batches require a shared depth and reject older info")
        check(complete.lines.map { $0.moves[0].uci } == ["e2e4", "d2d4"],
              "Final mixed-depth output preserves the complete distinct candidate pair")
        check(complete.status.contains("complete"), "UCI bestmove completes the search and preserves candidates")
        complete.analyze(state: black, positionCommand: "position startpos moves e2e4")
        check(complete.lines.isEmpty, "Changing a fake-engine position immediately clears previous results")
        wait({ !complete.searching })
        check(complete.lines.count == 2 && complete.lines.allSatisfy { black.legalMoves.contains($0.moves[0]) }, "Replacement UCI request produces legal Black candidates")
        let observedE4 = ChessState(fen: black.fen, observed: true)!
        complete.analyze(state: observedE4)
        wait({ !complete.searching })
        check(complete.lines.count == 2 && complete.lines.allSatisfy { observedE4.legalMoves.contains($0.moves[0]) },
              "A valid observed recording is analyzed directly from FEN with legal Black replies")
        let invalidObservation = ChessState(fen: "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQ1BNR w kq - 0 1", observed: true)!
        complete.analyze(state: invalidObservation)
        check(!complete.searching && complete.lines.isEmpty && complete.status.contains("unavailable for this recorded position"),
              "Invalid observed positions are refused before starting UCI analysis")
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        check(!complete.searching && complete.lines.isEmpty && complete.status.contains("unavailable for this recorded position"),
              "Invalid recordings cannot publish delayed engine results")
        complete.analyze(state: initial)
        complete.analyze(state: black)
        complete.stop()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        check(complete.lines.isEmpty && !complete.searching, "Cancellation rejects debounced fake-engine requests")

        let stalled = EngineAnalysis(executable: try fixture(named: "stalled", completes: false), responseTimeout: 1)
        defer { stalled.stop() }
        stalled.analyze(state: initial)
        wait({ stalled.lines.count == 2 }, seconds: 0.9)
        check(stalled.lines.count == 2 && stalled.searching, "Stalled UCI engine publishes preliminary candidates")
        let pid = Int32(stalled.name.split(separator: " ").last ?? "")!
        wait({ !stalled.searching }, seconds: 2)
        check(!stalled.searching && stalled.status.contains("did not respond"), "Watchdog stops engines that stall after publishing results")
        check(stalled.lines.isEmpty, "Timed-out engine clears stale candidates")
        wait({ kill(pid, 0) == -1 && errno == ESRCH }, seconds: 2)
        check(kill(pid, 0) == -1 && errno == ESRCH, "Watchdog terminates the stalled UCI process")
    }
}
