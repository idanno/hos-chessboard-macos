import Foundation

struct GameMetadata: Codable, Equatable {
    var event = "Casual game"
    var site = "?"
    var date: String = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy.MM.dd"
        return formatter.string(from: Date())
    }()
    var round = "?"
    var white = "White"
    var black = "Black"
    var extraTags: [String: String]? = nil

    func tags(result: GameResult) -> [String: String] {
        var tags = extraTags ?? [:]
        for (key, value) in ["Event": event, "Site": site, "Date": date, "Round": round,
                             "White": white, "Black": black, "Result": result.rawValue] { tags[key] = value }
        return tags
    }
    mutating func update(tags: [String: String]) {
        event = tags["Event"] ?? "?"; site = tags["Site"] ?? "?"
        date = tags["Date"] ?? "????.??.??"; round = tags["Round"] ?? "?"
        white = tags["White"] ?? "?"; black = tags["Black"] ?? "?"
        extraTags = tags.filter { !PGNMetadata.roster.contains($0.key) && !PGNMetadata.protectedTags.contains($0.key) }
    }
}

struct MetadataError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum PGNMetadata {
    static let roster = ["Event", "Site", "Date", "Round", "White", "Black", "Result"]
    static let protectedTags: Set<String> = ["FEN", "SetUp", "Variant", "HOSPositions", "PlyCount"]
    static func validate(_ tags: [String: String]) throws {
        guard GameResult(rawValue: tags["Result"] ?? "") != nil else { throw MetadataError(message: "Choose a game result.") }
        for (key, value) in tags {
            guard !key.isEmpty, key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else {
                throw MetadataError(message: "PGN tag names may contain only letters, numbers, and underscores.")
            }
            guard !value.contains(where: { $0.isNewline || $0 == "\0" }) else { throw MetadataError(message: "Enter a single-line value for \(key).") }
        }
        for key in ["Date", "EventDate", "UTCDate"] {
            guard let value = tags[key], !value.isEmpty, value != "?" else { continue }
            guard value.range(of: #"^[0-9?]{4}\.[0-9?]{2}\.[0-9?]{2}$"#, options: .regularExpression) != nil else {
                throw MetadataError(message: "Use YYYY.MM.DD for \(key), with ? for unknown digits (for example 2026.??.??).")
            }
        }
    }
}

enum GameResult: String, Codable, CaseIterable {
    case ongoing = "*"
    case whiteWins = "1-0"
    case blackWins = "0-1"
    case draw = "1/2-1/2"
}

struct RecordedMove: Codable, Equatable, Identifiable {
    let ply: Int
    let moveNumber: Int
    let isWhite: Bool
    let san: String
    let uci: String
    let fenAfter: String
    var id: Int { ply }
    var displaySAN: String {
        san.last == "+" || san.last == "#" ? String(san.dropLast()) : san
    }
}

enum SensorResult: Equatable {
    case waitingForStart
    case ready
    case recorded(RecordedMove)
    case incomplete
    case needsConfirmation(String)
    case mismatch
    case gameOver
}

/// Version 1 stores validated moves. Version 2 additionally stores observed
/// positions; restoration verifies their structure and piece transfers, not legality.
struct SavedGame: Codable, Equatable {
    var version: Int
    var metadata: GameMetadata
    var initialFEN: String
    var moves: [String]
    var isArmed: Bool
    var result: GameResult
    var resultReason: String?
    var observedPositions: [String]? = nil
    // Optional for compatibility with autosaves written before mixed-mode
    // recordings retained their original notation and result provenance.
    var notations: [String]? = nil
    var observationOnly: Bool? = nil
    var resultIsManual: Bool? = nil
}

enum GameRestoreError: LocalizedError {
    case unsupportedVersion, invalidStart, inconsistentGame
    case invalidMove(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion: return "This saved game uses an unsupported format."
        case .invalidStart: return "The saved starting position is invalid."
        case .inconsistentGame: return "The saved game contains inconsistent state."
        case .invalidMove(let move): return "The saved game contains an illegal move: \(move)."
        }
    }
}

/// Records settled positions. Analysis validates legal moves; Display records
/// physical transfers without adjudication. Lifts alone never advance the game.
/// The caller debounces hardware reports before calling observe(codes:).
struct GameRecorder {
    var metadata: GameMetadata
    private(set) var observationOnly = false
    private(set) var containsObservations = false
    private(set) var state: ChessState
    private(set) var history: [RecordedMove] = []
    private(set) var isArmed = false
    private(set) var result = GameResult.ongoing
    private(set) var resultReason: String?
    /// True when a player entered the result (resignation, agreement, or claim)
    /// rather than the rules ending the game. Undo reverts such a result first.
    private(set) var resultIsManual = false
    private(set) var observation = SensorResult.waitingForStart

    private struct RedoEntry {
        let record: RecordedMove?
        let state: ChessState
        let result: GameResult
        let reason: String?
        let manual: Bool
    }
    private var redoEntries: [RedoEntry] = []
    var canRedo: Bool { !redoEntries.isEmpty }
    /// The FEN this recording started from, without building a whole saved game.
    var initialFEN: String { initialState.fen }

    private let initialState: ChessState
    private var states: [ChessState]
    /// Cached repetitionKey per entry of states; computed once per recorded
    /// move instead of rescanning every historical position per query.
    private var repetitionKeys: [String]
    private var pendingMove: ChessMove?
    private var lastObservedCodes: [UInt8]?
    private var needsSynchronization = false

    /// The UI uses the standard initial state. A custom state must be supplied
    /// explicitly, including turn, castling rights, and en passant information.
    init(metadata: GameMetadata = GameMetadata(), initialState: ChessState = .initial) {
        self.metadata = metadata
        self.initialState = initialState
        state = initialState
        states = [initialState]
        repetitionKeys = [initialState.repetitionKey]
    }

    mutating func setObservationOnly(_ enabled: Bool) {
        observationOnly = enabled
        pendingMove = nil
        if enabled && !history.isEmpty { containsObservations = true }
        if enabled && !resultIsManual { result = .ongoing; resultReason = nil }
    }

    var canUndo: Bool { resultIsManual || !history.isEmpty }
    /// What Undo will revert next, for the UI.
    var undoDescription: String {
        resultIsManual ? "Undo the entered result" : "Undo the last recorded move, then restore the physical pieces."
    }
    var pendingConfirmationSAN: String? {
        pendingMove.map { state.san(for: $0) }
    }

    var drawClaimReason: String? {
        guard isArmed, result == .ongoing else { return nil }
        if repetitionCount >= 3 { return "Threefold repetition" }
        if state.halfmoveClock >= 100 { return "Fifty moves without a pawn move or capture" }
        return nil
    }
    var canClaimDraw: Bool { drawClaimReason != nil }

    var statusText: String {
        if observationOnly { return "Recording board moves." }
        if !isArmed { return "Set up the starting position to begin recording." }
        if needsSynchronization { return "Restore the pieces to the recorded position before continuing." }
        if result != .ongoing { return resultReason ?? "Game finished: \(result.rawValue)." }
        switch observation {
        case .waitingForStart: return "Set up the starting position to begin recording."
        case .needsConfirmation(let san):
            return "Finish castling, or confirm \(san) if that is the whole move."
        case .incomplete: return "Finish the move on the board."
        case .mismatch: return "This position does not match a legal move. Complete the move or restore the pieces."
        case .gameOver: return resultReason ?? "Game finished."
        case .ready, .recorded:
            let side = state.whiteToMove ? "White" : "Black"
            return state.isInCheck ? "\(side) to move — check." : "\(side) to move."
        }
    }

    @discardableResult
    mutating func observe(codes: [UInt8]) -> SensorResult {
        lastObservedCodes = codes
        pendingMove = nil
        guard codes.count == 64, codes.allSatisfy({ $0 <= 12 }) else {
            observation = isArmed ? .mismatch : .waitingForStart
            return observation
        }
        guard isArmed else {
            if codes == initialState.codes {
                isArmed = true
                evaluateAutomaticResult()
                observation = result == .ongoing ? .ready : .gameOver
            } else {
                observation = .waitingForStart
            }
            return observation
        }
        if codes == state.codes {
            needsSynchronization = false
            observation = result == .ongoing ? .ready : .gameOver
            return observation
        }
        // After Undo or restoration, require one matching physical snapshot.
        // Otherwise a board still showing the undone move would redo it at once.
        guard !needsSynchronization else {
            observation = .mismatch
            return observation
        }
        guard result == .ongoing else {
            observation = .gameOver
            return observation
        }

        if observationOnly {
            // A pawn can be set down before it is exchanged for a promotion
            // piece. Preserve the transfer immediately, then complete that same
            // entry when the replacement arrives, without prompting either player.
            if let last = history.last, states.count >= 2 {
                var destination: Int?
                var changedCount = 0
                for square in 0..<64 where state.codes[square] != codes[square] {
                    if destination == nil { destination = square }
                    changedCount += 1
                    if changedCount > 1 { break }
                }
                if let destination, changedCount == 1,
                   last.uci.dropFirst(2).prefix(2) == Substring(BoardPosition.squareName(destination)),
                   state.codes[destination] == 6 || state.codes[destination] == 12,
                   let transfer = states[states.count - 2].observedTransfer(to: codes) {
                    history.removeLast(); states.removeLast(); repetitionKeys.removeLast(); state = states.last!
                    commitObservation(transfer)
                    return observation
                }
            }
            if let transfer = state.observedTransfer(to: codes) { commitObservation(transfer) }
            else { observation = .incomplete }
            return observation
        }
        let candidates = state.legalMovesWithSuccessors
        let exact = candidates.filter { $0.successor.codes == codes }
        if exact.count == 1 {
            let move = exact[0].0
            // Rook-first castling initially looks exactly like Rf1/Rd1, and a
            // king paused on its transit square looks exactly like Kf1/Kd1 (or
            // Black's equivalents). Do not silently commit either move.
            let mayBeCastling = candidates.contains { candidate in
                isCastle(candidate.move) && candidate.move != move &&
                (isIntermediate(codes, move: candidate.move, successor: candidate.successor) ||
                 isCastlingTransit(move, castle: candidate.move))
            }
            if mayBeCastling {
                pendingMove = move
                observation = .needsConfirmation(state.san(for: move))
            } else {
                commit(move)
            }
        } else if candidates.contains(where: { isIntermediate(codes, move: $0.move, successor: $0.successor) }) {
            observation = .incomplete
        } else {
            observation = .mismatch
        }
        return observation
    }

    /// Repairs a short gap between complete, settled game positions. Automatic
    /// recovery is limited to two missing plies in an already synchronized
    /// Analysis recording. Explicit repair can also accept one missing ply and
    /// release the synchronization barrier after restoration or Undo.
    ///
    /// A placement can hide different moves (for example a promoted piece that
    /// is immediately captured), so accept only a unique complete sequence.
    /// Work on copies until the search succeeds; a failed repair changes nothing.
    @discardableResult
    mutating func recoverMissedMoves(codes: [UInt8], explicitlyRequested: Bool = false) -> Bool {
        guard isArmed, result == .ongoing, !observationOnly,
              codes.count == 64, codes.allSatisfy({ $0 <= 12 }),
              codes != state.codes, ChessState(fen: state.fen) != nil,
              state.isConsistentStart else { return false }
        guard explicitlyRequested ||
            (!needsSynchronization && (observation == .mismatch || observation == .incomplete)) else { return false }

        var recovered: GameRecorder?
        for first in state.legalMovesWithSuccessors {
            var candidate = self
            candidate.commit(first.move)
            if explicitlyRequested && candidate.state.codes == codes {
                guard recovered == nil else { return false }
                recovered = candidate
            }
            // A legal move can end the game through repetition or another draw
            // rule even when chess move generation still permits a reply.
            guard candidate.result == .ongoing else { continue }
            for second in candidate.state.legalMovesWithSuccessors where second.successor.codes == codes {
                guard recovered == nil else { return false }
                var complete = candidate
                complete.commit(second.move)
                recovered = complete
            }
        }
        guard var complete = recovered else { return false }
        complete.needsSynchronization = false
        complete.lastObservedCodes = codes
        complete.pendingMove = nil
        self = complete
        return true
    }

    /// Recovers moves supplied by the player, preserving their stated order.
    /// Validate every move and the final physical position before changing the
    /// recording; a matching placement alone cannot identify a longer history.
    @discardableResult
    mutating func recoverMissingMoves(_ text: String, codes: [UInt8]) -> Bool {
        guard isArmed, result == .ongoing, !observationOnly,
              text.utf8.count <= 4096,
              codes.count == 64, codes.allSatisfy({ $0 <= 12 }),
              codes != state.codes, ChessState(fen: state.fen) != nil,
              state.isConsistentStart else { return false }
        let tokens = text.split(whereSeparator: \.isWhitespace).compactMap { word -> String? in
            var token = String(word)
            if let number = token.range(of: #"^[0-9]+\.(?:\.\.)?"#, options: .regularExpression) {
                token.removeSubrange(number)
            }
            return token.isEmpty ? nil : token
        }
        guard (1...16).contains(tokens.count) else { return false }
        var candidate = self
        for token in tokens {
            guard candidate.result == .ongoing else { return false }
            let legal = candidate.state.legalMoves
            let normalized = Self.recoverySAN(token)
            let matches = legal.filter { move in
                move.uci == token.lowercased() ||
                Self.recoverySAN(candidate.state.san(for: move, legalMoves: legal)) == normalized
            }
            guard matches.count == 1 else { return false }
            candidate.commit(matches[0])
        }
        guard candidate.state.codes == codes else { return false }
        candidate.needsSynchronization = false
        candidate.lastObservedCodes = codes
        candidate.pendingMove = nil
        self = candidate
        return true
    }

    private static func recoverySAN(_ text: String) -> String {
        var normalized = text.replacingOccurrences(of: "0", with: "O")
        while let suffix = normalized.last, "+#!?".contains(suffix) {
            normalized.removeLast()
        }
        return normalized
    }

    /// Explicit UI moves bypass sensor ambiguity (for example rook-first castling).
    @discardableResult
    mutating func play(_ move: ChessMove) -> Bool {
        if observationOnly {
            guard result == .ongoing, (0..<64).contains(move.from), (0..<64).contains(move.to), move.from != move.to, state.codes[move.from] != 0 else { return false }
            var board = state.codes
            if state.legalMoves.contains(move) { board = state.applying(move).codes }
            else { board[move.to] = board[move.from]; board[move.from] = 0 }
            guard let transfer = state.observedTransfer(to: board) else { return false }
            isArmed = true; needsSynchronization = false
            commitObservation(transfer)
            lastObservedCodes = state.codes
            return true
        }
        guard result == .ongoing, state.legalMoves.contains(move) else { return false }
        isArmed = true
        needsSynchronization = false
        pendingMove = nil
        commit(move)
        lastObservedCodes = state.codes
        return true
    }

    @discardableResult
    mutating func confirmPendingMove() -> Bool {
        guard result == .ongoing, let move = pendingMove,
              state.legalMoves.contains(move),
              lastObservedCodes == state.applying(move).codes else { return false }
        pendingMove = nil
        commit(move)
        return true
    }

    @discardableResult
    mutating func undo() -> Bool {
        guard canUndo else { return false }
        redoEntries.append(RedoEntry(record: resultIsManual ? nil : history.last,
                                     state: state, result: result, reason: resultReason, manual: resultIsManual))
        if resultIsManual {
            // Revert only the entered result; the recorded moves stay.
            resultIsManual = false
            result = .ongoing
            resultReason = nil
            pendingMove = nil
            observation = !needsSynchronization && lastObservedCodes == state.codes ? .ready : .mismatch
            return true
        }
        guard !history.isEmpty else { return false }
        history.removeLast()
        states.removeLast()
        repetitionKeys.removeLast()
        state = states.last!
        result = .ongoing
        resultReason = nil
        resultIsManual = false
        pendingMove = nil
        needsSynchronization = true
        observation = .mismatch
        return true
    }

    @discardableResult
    mutating func redo() -> Bool {
        guard let entry = redoEntries.popLast() else { return false }
        if let record = entry.record {
            history.append(record)
            states.append(entry.state)
            repetitionKeys.append(entry.state.repetitionKey)
            state = entry.state
        }
        result = entry.result
        resultReason = entry.reason
        resultIsManual = entry.manual
        if observationOnly && !resultIsManual { result = .ongoing; resultReason = nil }
        pendingMove = nil
        if entry.record == nil {
            // A result-only redo changes no squares. Mirror undo()'s handling
            // of a manual result instead of demanding a board re-sync.
            observation = !needsSynchronization && lastObservedCodes == state.codes
                ? (result == .ongoing ? .ready : .gameOver) : .mismatch
        } else {
            needsSynchronization = true
            observation = .mismatch
        }
        return true
    }

    mutating func newGame() {
        var newMetadata = metadata
        newMetadata.date = GameMetadata().date
        let passive = observationOnly
        self = GameRecorder(metadata: newMetadata)
        observationOnly = passive
    }

    @discardableResult
    mutating func claimDraw() -> Bool {
        guard let reason = drawClaimReason else { return false }
        return finish(result: .draw, reason: reason)
    }

    @discardableResult
    mutating func finish(result newResult: GameResult, reason: String) -> Bool {
        guard isArmed, result == .ongoing, newResult != .ongoing else { return false }
        redoEntries.removeAll()
        result = newResult
        resultReason = reason.isEmpty ? "Game finished." : reason
        resultIsManual = true
        pendingMove = nil
        observation = .gameOver
        return true
    }

    mutating func updateMetadata(_ tags: [String: String]) throws {
        try PGNMetadata.validate(tags)
        metadata.update(tags: tags)
        let newResult = GameResult(rawValue: tags["Result"]!)!
        if newResult != result {
            redoEntries.removeAll()
            result = newResult
            resultReason = newResult == .ongoing ? nil : "Result entered by player"
            resultIsManual = newResult != .ongoing
            if resultIsManual { isArmed = true }
            // Preserve an edited result even when the rules would end this game.
            if !history.isEmpty { containsObservations = true }
        }
    }

    var movetext: String {
        var words: [String] = []
        for (index, record) in history.enumerated() {
            if record.isWhite {
                words.append("\(record.moveNumber).")
            } else if index == 0 || history[index - 1].moveNumber != record.moveNumber {
                words.append("\(record.moveNumber)...")
            }
            words.append(record.san)
        }
        words.append(result.rawValue)
        return words.joined(separator: " ")
    }

    var pgn: String {
        let tags = metadata.tags(result: result)
        let names = PGNMetadata.roster + tags.keys.filter { !PGNMetadata.roster.contains($0) }.sorted()
        var lines = names.map { "[\($0) \"\(Self.escapeTag(tags[$0]!))\"]" }
        if initialState.fen != ChessState.initial.fen {
            lines += ["[SetUp \"1\"]", "[FEN \"\(Self.escapeTag(initialState.fen))\"]"]
        }
        if containsObservations, let data = try? JSONEncoder().encode(history.map(\.fenAfter)) {
            lines.append("[HOSPositions \"\(data.base64EncodedString())\"]")
        }
        return lines.joined(separator: "\n") + "\n\n" + Self.wrapMovetext(movetext) + "\n"
    }

    var savedGame: SavedGame {
        SavedGame(version: containsObservations ? 2 : 1, metadata: metadata, initialFEN: initialState.fen,
                  moves: history.map(\.uci), isArmed: isArmed,
                  result: result, resultReason: resultReason, observedPositions: containsObservations ? history.map(\.fenAfter) : nil,
                  notations: containsObservations ? history.map(\.san) : nil,
                  observationOnly: observationOnly, resultIsManual: resultIsManual)
    }

    static func restore(_ saved: SavedGame) throws -> GameRecorder {
        guard saved.version == 1 || saved.version == 2 else { throw GameRestoreError.unsupportedVersion }
        guard let initial = ChessState(fen: saved.initialFEN) else { throw GameRestoreError.invalidStart }
        guard saved.isArmed || (saved.moves.isEmpty && saved.result == .ongoing) else {
            throw GameRestoreError.inconsistentGame
        }
        guard saved.resultIsManual != true || saved.result != .ongoing else { throw GameRestoreError.inconsistentGame }
        var recorder = GameRecorder(metadata: saved.metadata, initialState: initial)
        recorder.isArmed = saved.isArmed
        if saved.version == 2 {
            guard let positions = saved.observedPositions, positions.count == saved.moves.count,
                  saved.notations == nil || saved.notations?.count == positions.count else { throw GameRestoreError.inconsistentGame }
            recorder.observationOnly = true
            recorder.containsObservations = true
            for (index, pair) in zip(positions, saved.moves).enumerated() {
                let (fen, uci) = pair
                guard let next = ChessState(fen: fen, observed: true),
                      let transfer = recorder.state.observedTransfer(to: next.codes), transfer.next == next,
                      transfer.move.uci == uci else { throw GameRestoreError.inconsistentGame }
                if let notation = saved.notations?[index],
                   notation != transfer.notation && notation != transfer.explicitNotation {
                    throw GameRestoreError.inconsistentGame
                }
                recorder.commitObservation(transfer)
            }
        }
        recorder.observationOnly = saved.observationOnly ?? (saved.version == 2)
        // Observed histories can contain impossible chess positions; replaying
        // them must not invent a result simply because Analysis was selected.
        if saved.version == 1 && recorder.isArmed && saved.resultIsManual != true {
            recorder.evaluateAutomaticResult()
        }
        for uci in (saved.version == 1 ? saved.moves : []) {
            guard recorder.result == .ongoing, let move = recorder.state.move(uci: uci) else {
                throw GameRestoreError.invalidMove(uci)
            }
            recorder.commit(move)
        }
        if recorder.result != .ongoing && recorder.result != saved.result && saved.resultIsManual != true {
            throw GameRestoreError.inconsistentGame
        }
        if saved.result != .ongoing {
            recorder.resultIsManual = saved.resultIsManual ?? (recorder.result == .ongoing)
            recorder.result = saved.result
            recorder.resultReason = saved.resultReason ?? recorder.resultReason ?? "Game finished."
        }
        recorder.pendingMove = nil
        recorder.lastObservedCodes = nil
        recorder.needsSynchronization = recorder.isArmed
        recorder.observation = recorder.isArmed ? .mismatch : .waitingForStart
        return recorder
    }

    private var repetitionCount: Int {
        let current = repetitionKeys.last!
        return repetitionKeys.reduce(0) { $0 + ($1 == current ? 1 : 0) }
    }

    private mutating func commit(_ move: ChessMove) {
        redoEntries.removeAll()
        let san = state.san(for: move)
        let next = state.applying(move)
        let record = RecordedMove(ply: history.count + 1,
                                  moveNumber: state.fullmoveNumber,
                                  isWhite: state.whiteToMove,
                                  san: san, uci: move.uci, fenAfter: next.fen)
        history.append(record)
        state = next
        states.append(next)
        repetitionKeys.append(next.repetitionKey)
        pendingMove = nil
        evaluateAutomaticResult()
        observation = .recorded(record)
    }

    private mutating func commitObservation(_ transfer: ObservedTransfer) {
        redoEntries.removeAll()
        containsObservations = true
        let record = RecordedMove(ply: history.count + 1, moveNumber: state.fullmoveNumber,
                                  isWhite: state.codes[transfer.move.from] <= 6,
                                  san: transfer.notation, uci: transfer.move.uci, fenAfter: transfer.next.fen)
        history.append(record); state = transfer.next; states.append(state)
        repetitionKeys.append(state.repetitionKey)
        pendingMove = nil
        observation = .recorded(record)
    }

    private mutating func evaluateAutomaticResult() {
        guard !observationOnly else { return }
        if state.isCheckmate {
            result = state.whiteToMove ? .blackWins : .whiteWins
            resultReason = "Checkmate — \(state.whiteToMove ? "Black" : "White") wins."
        } else if state.isStalemate {
            result = .draw
            resultReason = "Draw by stalemate."
        } else if state.hasInsufficientMaterial {
            result = .draw
            resultReason = "Draw by insufficient mating material."
        } else if state.halfmoveClock >= 150 {
            result = .draw
            resultReason = "Draw by the seventy-five-move rule."
        } else if repetitionCount >= 5 {
            result = .draw
            resultReason = "Draw by fivefold repetition."
        }
    }

    private func isCastle(_ move: ChessMove) -> Bool {
        let piece = state.codes[move.from]
        return (piece == 1 || piece == 7) && abs(move.to - move.from) == 2
    }

    /// A one-square king step onto the square the king crosses while castling.
    private func isCastlingTransit(_ move: ChessMove, castle: ChessMove) -> Bool {
        let piece = state.codes[move.from]
        return (piece == 1 || piece == 7) && move.from == castle.from &&
            move.to == (castle.from + castle.to) / 2
    }

    private func isIntermediate(_ codes: [UInt8], move: ChessMove, successor: ChessState) -> Bool {
        guard codes != state.codes, codes != successor.codes else { return false }
        for index in 0..<64 {
            let before = state.codes[index]
            let after = successor.codes[index]
            let observed = codes[index]
            if before == after {
                if observed != before { return false }
            } else if observed != before && observed != after && observed != 0 {
                // A physical pawn on its last rank is unfinished promotion.
                if !(move.promotion != nil && index == move.to && observed == state.codes[move.from]) {
                    return false
                }
            }
        }
        return true
    }

    private static func escapeTag(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .components(separatedBy: .newlines).joined(separator: " ")
    }

    private static func wrapMovetext(_ text: String) -> String {
        var lines: [String] = []
        var line = ""
        var length = 0
        for word in text.split(separator: " ") {
            if line.isEmpty {
                line = String(word)
                length = word.count
            } else if length + 1 + word.count <= 80 {
                line += " " + word
                length += 1 + word.count
            } else {
                lines.append(line)
                line = String(word)
                length = word.count
            }
        }
        if !line.isEmpty { lines.append(line) }
        return lines.joined(separator: "\n")
    }
}

struct ObservedTransfer {
    let move: ChessMove
    let next: ChessState
    // Older Display recordings used the explicit spelling even for legal moves.
    let explicitNotation: String
    let notation: String
}

extension ChessState {
    /// Identify completed physical transfers independently of chess legality.
    /// A lift alone has no destination and is not a completed move.
    func observedTransfer(to board: [UInt8]) -> ObservedTransfer? {
        guard board.count == 64, board.allSatisfy({ $0 <= 12 }) else { return nil }
        let changed = (0..<64).filter { codes[$0] != board[$0] }
        let arrivals = changed.filter { board[$0] != 0 }
        let departures = changed.filter { codes[$0] != 0 && board[$0] == 0 }
        var from: Int, to: Int
        var castle = false
        if arrivals.count == 2, departures.count == 2,
           let kingFrom = departures.first(where: { codes[$0] == 1 || codes[$0] == 7 }),
           let kingTo = arrivals.first(where: { board[$0] == codes[kingFrom] }),
           let rookFrom = departures.first(where: { codes[$0] == codes[kingFrom] + 2 }),
           let rookTo = arrivals.first(where: { board[$0] == codes[rookFrom] }),
           abs(kingTo - kingFrom) == 2, rookTo == (kingFrom + kingTo) / 2 {
            from = kingFrom; to = kingTo; castle = true
        } else {
            guard arrivals.count == 1, let destination = arrivals.first else { return nil }
            let sources = departures.filter { source in
                codes[source] == board[destination] ||
                ((codes[source] == 6 || codes[source] == 12) &&
                 (codes[source] <= 6) == (board[destination] <= 6) &&
                 [2, 3, 4, 5].contains(Int((board[destination] - 1) % 6 + 1)))
            }
            guard sources.count == 1, let source = sources.first else { return nil }
            // An extra removed pawn can be an en-passant capture. No rights or
            // check tests: record what the players did, even out of turn.
            guard departures.count == 1 || (departures.count == 2 &&
                (codes[source] == 6 || codes[source] == 12) &&
                departures.contains(where: { $0 != source && codes[$0] == (codes[source] == 6 ? 12 : 6) && $0 == destination + (codes[source] == 6 ? -8 : 8) })) else { return nil }
            from = source; to = destination
        }
        let piece = BoardPosition(codes: codes)[from]!
        let promotion = board[to] != codes[from] ? BoardPosition(codes: board)[to]?.kind : nil
        let move = ChessMove(from: from, to: to, promotion: promotion)
        let capture = codes[to] != 0 || (!castle && departures.count == 2)
        var notation = piece.kind == .pawn ? (capture ? String(BoardPosition.squareName(from).prefix(1)) : "") : piece.fen.uppercased() + BoardPosition.squareName(from)
        notation += (capture ? "x" : "") + BoardPosition.squareName(to)
        if promotion != nil { notation += "=" + BoardPosition(codes: board)[to]!.fen.uppercased() }
        if castle { notation = to > from ? "O-O" : "O-O-O" }
        var rights = castlingRights
        for (square, flags): (Int, UInt8) in [(4, 3), (60, 12), (0, 2), (7, 1), (56, 8), (63, 4)] where changed.contains(square) {
            rights &= ~flags
        }
        let ep = piece.kind == .pawn && from % 8 == to % 8 &&
            from / 8 == (piece.isWhite ? 1 : 6) && to - from == (piece.isWhite ? 16 : -16) && board[(from + to) / 2] == 0 ? (from + to) / 2 : nil
        let next = ChessState(codes: board, whiteToMove: !piece.isWhite, castlingRights: rights,
                              enPassantTarget: ep, halfmoveClock: piece.kind == .pawn || capture ? 0 : halfmoveClock + 1,
                              fullmoveNumber: fullmoveNumber + (piece.isWhite ? 0 : 1))
        // A king moving two squares without its rook, for example, can have
        // the same coordinates as a legal castle but a different final board.
        let legal = legalMoves
        let matchesLegalMove = legal.contains(move) && applying(move).codes == board
        return ObservedTransfer(move: move, next: next, explicitNotation: notation,
                                notation: matchesLegalMove ? san(for: move, legalMoves: legal) : notation)
    }
}
