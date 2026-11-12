import XCTest
@testable import HOSBoard

@MainActor
final class StockfishTests: XCTestCase {
    private func waitUntil(timeout: TimeInterval = 20, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 50_000_000) }
        return condition()
    }

    private func assertLegalLines(_ lines: [EngineLine], from initial: ChessState,
                                  file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(lines.map(\.rank), [1, 2], file: file, line: line)
        XCTAssertEqual(Set(lines.compactMap { $0.moves.first?.uci }).count, 2,
                       "Best and alternative must have distinct first moves", file: file, line: line)
        XCTAssertEqual(Set(lines.map(\.depth)).count, 1,
                       "Candidates must come from one completed search depth", file: file, line: line)
        for candidate in lines {
            XCTAssertGreaterThan(candidate.depth, 0, file: file, line: line)
            XCTAssertFalse(candidate.moves.isEmpty, file: file, line: line)
            var state = initial
            for move in candidate.moves {
                XCTAssertTrue(state.legalMoves.contains(move), file: file, line: line)
                state = state.applying(move)
            }
        }
    }

    func testEmbeddedEngineProducesTwoLegalVariations() async {
        let engine = EngineAnalysis(searchDuration: 0.6)
        defer { engine.stop() }
        engine.analyze(state: .initial)
        let finished = await waitUntil { !engine.searching }
        XCTAssertTrue(finished, engine.status)
        XCTAssertTrue(engine.status.hasPrefix("Analysis complete"), engine.status)
        assertLegalLines(engine.lines, from: .initial)
    }

    func testPositionReplacementAndStopDiscardStaleResults() async throws {
        let engine = EngineAnalysis(searchDuration: 0.6)
        defer { engine.stop() }
        engine.analyze(state: .initial)
        try await Task.sleep(nanoseconds: 250_000_000)
        let e4 = ChessState.initial.applying(try XCTUnwrap(ChessState.initial.move(uci: "e2e4")))
        engine.analyze(state: e4, positionCommand: "position fen \(ChessState.initial.fen) moves e2e4")
        let finished = await waitUntil { !engine.searching }
        XCTAssertTrue(finished, engine.status)
        XCTAssertTrue(engine.status.hasPrefix("Analysis complete"), engine.status)
        assertLegalLines(engine.lines, from: e4)

        engine.analyze(state: .initial)
        try await Task.sleep(nanoseconds: 250_000_000)
        engine.stop()
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertFalse(engine.searching)
        XCTAssertTrue(engine.lines.isEmpty)
        XCTAssertEqual(engine.status, "Choose a position to analyze.")
    }

    func testMissingNetworkIsReportedWithoutTerminatingApp() async {
        let engine = EngineAnalysis(searchDuration: 0.1, networkPath: "/missing/nn-1a298aa575a0.nnue")
        defer { engine.stop() }
        engine.analyze(state: .initial)
        let finished = await waitUntil { !engine.searching }
        XCTAssertTrue(finished)
        XCTAssertTrue(engine.status.contains("network is missing"), engine.status)
        XCTAssertTrue(engine.lines.isEmpty)
    }
}
