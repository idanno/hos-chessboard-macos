import Foundation
import Combine

enum AppMode: String, CaseIterable, Identifiable {
    case display = "Display"
    case analysis = "Analysis"
    case performance = "Performance"

    var id: String { rawValue }
}

/// Open study games and their playback cursor; GameLibrary handles persistence. Hardware observations
/// can advance only a running performance, one complete recorded move at a time.
final class GameStudy: ObservableObject {
    @Published private(set) var mode = AppMode.display
    @Published private(set) var games: [PGNGame] = []
    @Published private(set) var selectedID: UUID?
    @Published private(set) var cursor = 0
    @Published private(set) var isRunning = false
    @Published private(set) var needsSynchronization = true
    @Published private(set) var connected = false
    @Published private(set) var supportsSquareLEDs = true
    @Published private(set) var hasValidSnapshot = false
    @Published private(set) var physicalCodes: [UInt8]?
    @Published private(set) var settling = false
    /// Empty in Display and Analysis, while paused, and after the last move.
    /// Native board indices, including every square changed by a special move.
    @Published private(set) var guidanceSquares: [Int] = []

    private var offlineVariationID: UUID?
    private var pending: DispatchWorkItem?
    private var generation = 0

    var selectedGame: PGNGame? { games.first { $0.id == selectedID } }
    var currentState: ChessState? {
        guard let game = selectedGame, game.states.indices.contains(cursor) else { return nil }
        return game.states[cursor]
    }
    var nextRecord: RecordedMove? {
        guard let game = selectedGame, game.records.indices.contains(cursor) else { return nil }
        return game.records[cursor]
    }
    var isAtStart: Bool { cursor == 0 }
    var isAtEnd: Bool { selectedGame.map { cursor == $0.moves.count } ?? true }

    var statusText: String {
        guard let game = selectedGame else { return "Import a game or open one from the game library." }
        guard mode == .performance else {
            return cursor == 0 ? "Starting position · \(game.moves.count) moves to review."
                : "Position after \(moveLabel(game.records[cursor - 1]))."
        }
        if isAtEnd { return "Performance complete · \(game.result.rawValue)" }
        if !connected { return "Tap or drag the recorded move to rehearse: \(nextRecord?.san ?? "")." }
        if !isRunning { return supportsSquareLEDs ? "Paused. Resume to follow the flashing squares." : "Paused. Resume to follow the highlighted squares on screen." }
        if !hasValidSnapshot { return "Waiting for a valid board reading…" }
        if needsSynchronization { return supportsSquareLEDs ? "Match the pieces to the displayed position. Flashing squares need attention." : "Match the board's position to the displayed position. Highlighted squares need attention." }
        if settling { return "Waiting for the completed move to settle…" }
        guard let record = nextRecord else { return "Performance complete." }
        return "Play \(moveLabel(record)) on the board. " + (supportsSquareLEDs ? "Follow the flashing squares." : "Follow the highlighted squares on screen.")
    }

    /// Parsing is atomic: a bad game in the input leaves the library untouched.
    func importPGN(_ text: String) throws {
        let imported = try PGNGame.parse(text)
        guard let first = imported.first else { return }
        games.append(contentsOf: imported)
        select(first.id)
    }

    func updateMetadata(id: UUID?, from edited: PGNGame) {
        guard let id, let index = games.firstIndex(where: { $0.id == id }) else { return }
        let old = games[index]
        games[index] = PGNGame(id: id, tags: edited.tags, initialState: old.initialState,
                               moves: old.moves, records: old.records, states: old.states, result: edited.result)
    }

    func load(_ game: PGNGame) {
        if let index = games.firstIndex(where: { $0.id == game.id }) { games[index] = game }
        else { games.append(game) }
        select(game.id)
    }

    func select(_ id: UUID) {
        guard games.contains(where: { $0.id == id }) else { return }
        pause()
        selectedID = id
        cursor = 0
        needsSynchronization = true
    }

    func seek(_ ply: Int) {
        guard let game = selectedGame else { return }
        pause()
        cursor = min(max(0, ply), game.moves.count)
        needsSynchronization = true
    }
    func previous() { seek(cursor - 1) }
    func next() { seek(cursor + 1) }
    func start() { seek(0) }
    func end() { seek(selectedGame?.moves.count ?? 0) }

    /// Rehearsal follows the recorded move; Analysis can create an independent
    /// continuation without changing the imported game or the live recording.
    @discardableResult
    func playOffline(_ move: ChessMove) -> Bool {
        guard !connected, let game = selectedGame, let state = currentState,
              state.legalMoves.contains(move), mode != .display else { return false }
        if cursor < game.moves.count, game.moves[cursor] == move {
            seek(cursor + 1)
            return true
        }
        guard mode == .analysis else { return false }
        var replay = GameRecorder(initialState: game.initialState)
        for prior in game.moves.prefix(cursor) {
            guard replay.play(prior) else { return false }
        }
        guard replay.play(move) else { return false }
        let continuing = selectedID == offlineVariationID
        let id = continuing ? game.id : UUID()
        var tags = game.tags
        tags.removeValue(forKey: "HOSPositions")
        if !continuing { tags["Event"] = (tags["Event"] ?? "Analysis") + " (variation)" }
        tags["Result"] = replay.result.rawValue
        let variation = PGNGame(id: id, tags: tags, initialState: game.initialState,
                                moves: Array(game.moves.prefix(cursor)) + [move], records: replay.history,
                                states: Array(game.states.prefix(cursor + 1)) + [replay.state], result: replay.result)
        pause()
        if continuing, let index = games.firstIndex(where: { $0.id == id }) { games[index] = variation }
        else { games.append(variation) }
        offlineVariationID = id
        selectedID = id
        cursor += 1
        return true
    }

    func setMode(_ value: AppMode) {
        guard mode != value else { return }
        pause()
        mode = value
        needsSynchronization = true
    }

    func setConnection(_ value: Bool) {
        guard connected != value else { return }
        pause()
        connected = value
        invalidateSnapshot()
    }

    func setSquareLEDsAvailable(_ available: Bool) {
        guard supportsSquareLEDs != available else { return }
        supportsSquareLEDs = available
    }

    /// An unreadable report cannot authorize a move or leave stale LEDs active.
    func invalidateSnapshot() {
        cancelPending()
        hasValidSnapshot = false
        physicalCodes = nil
        needsSynchronization = true
        updateGuidance()
    }

    func resume() {
        guard mode == .performance, selectedGame != nil, connected, !isAtEnd else { return }
        cancelPending()
        isRunning = true
        needsSynchronization = true
        // Reuse a still-valid matching snapshot: HID suppresses duplicates, so
        // resuming a correctly set up board must not require lifting a piece.
        if hasValidSnapshot, physicalCodes == currentState?.codes {
            needsSynchronization = false
        }
        updateGuidance()
    }

    func pause() {
        cancelPending()
        isRunning = false
        needsSynchronization = true
        updateGuidance()
    }

    func observe(_ position: BoardPosition) {
        guard connected else { return }
        // Repeated identical snapshots must not postpone a stable target forever.
        if hasValidSnapshot, physicalCodes == position.codes, settling { return }
        cancelPending()
        physicalCodes = position.codes
        hasValidSnapshot = true
        guard mode == .performance, isRunning, !isAtEnd,
              let current = currentState, let game = selectedGame else {
            updateGuidance()
            return
        }
        if needsSynchronization {
            // Never infer synchronization from a later position in the PGN.
            if position.codes == current.codes { needsSynchronization = false }
            updateGuidance()
            return
        }
        guard position.codes == game.states[cursor + 1].codes else {
            updateGuidance()
            return
        }
        settling = true
        let token = generation
        let expectedID = selectedID
        let expectedCursor = cursor
        let expectedCodes = position.codes
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token,
                  self.mode == .performance, self.isRunning, self.connected,
                  self.hasValidSnapshot, !self.needsSynchronization,
                  self.selectedID == expectedID, self.cursor == expectedCursor,
                  self.physicalCodes == expectedCodes else { return }
            self.pending = nil
            self.settling = false
            self.cursor += 1
            if self.isAtEnd { self.isRunning = false }
            self.updateGuidance()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        updateGuidance()
    }

    private func cancelPending() {
        generation += 1
        pending?.cancel()
        pending = nil
        settling = false
    }

    private func updateGuidance() {
        guard mode == .performance, isRunning, connected, hasValidSnapshot,
              !isAtEnd, let current = currentState, let actual = physicalCodes,
              let game = selectedGame else {
            guidanceSquares = []
            return
        }
        if needsSynchronization {
            guidanceSquares = (0..<64).filter { actual[$0] != current.codes[$0] }
        } else {
            let target = game.states[cursor + 1].codes
            // Keep both source and destination flashing throughout the move.
            // Include misplaced pieces outside the move so they can be restored.
            guidanceSquares = (0..<64).filter {
                current.codes[$0] != target[$0] || actual[$0] != target[$0]
            }
        }
    }

    private func moveLabel(_ record: RecordedMove) -> String {
        "\(record.moveNumber)\(record.isWhite ? "." : "…") \(record.san)"
    }
}
