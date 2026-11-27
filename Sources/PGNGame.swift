import Foundation

/// A validated mainline kept independently of the live board recorder. Position
/// zero is the starting position; position n is the board after move n.
struct PGNGame: Identifiable {
    let id: UUID
    let tags: [String: String]
    let initialState: ChessState
    let moves: [ChessMove]
    let records: [RecordedMove]
    let states: [ChessState]
    let result: GameResult

    func updatingMetadata(_ newTags: [String: String]) throws -> PGNGame {
        try PGNMetadata.validate(newTags)
        for key in PGNMetadata.protectedTags where newTags[key] != tags[key] {
            throw MetadataError(message: "\(key) describes the recorded moves and cannot be changed in game details.")
        }
        return PGNGame(id: id, tags: newTags, initialState: initialState, moves: moves,
                       records: records, states: states, result: GameResult(rawValue: newTags["Result"]!)!)
    }

    var title: String {
        let white = tags["White"].flatMap { $0.isEmpty || $0 == "?" ? nil : $0 } ?? "White"
        let black = tags["Black"].flatMap { $0.isEmpty || $0 == "?" ? nil : $0 } ?? "Black"
        let players = "\(white) — \(black)"
        guard let event = tags["Event"], !event.isEmpty, event != "?" else { return players }
        return "\(players) · \(event)"
    }

    /// Canonical SAN export of the imported mainline. Comments and variations
    /// are deliberately not included in the playable game.
    var pgn: String {
        let roster = ["Event", "Site", "Date", "Round", "White", "Black", "Result"]
        var exportedTags = tags
        for name in roster where exportedTags[name] == nil {
            exportedTags[name] = name == "Date" ? "????.??.??" : "?"
        }
        exportedTags["Result"] = result.rawValue
        if initialState != .initial || tags["FEN"] != nil {
            exportedTags["SetUp"] = "1"
            exportedTags["FEN"] = initialState.fen
        } else {
            exportedTags.removeValue(forKey: "SetUp")
            exportedTags.removeValue(forKey: "FEN")
        }
        let names = roster + exportedTags.keys.filter { !roster.contains($0) }.sorted()
        let headers = names.map { "[\($0) \"\(Self.escapeTag(exportedTags[$0]!))\"]" }
        var words: [String] = []
        for (index, record) in records.enumerated() {
            if record.isWhite {
                words.append("\(record.moveNumber).")
            } else if index == 0 || records[index - 1].moveNumber != record.moveNumber {
                words.append("\(record.moveNumber)...")
            }
            words.append(record.san)
        }
        words.append(result.rawValue)
        var lines: [String] = []
        var line = ""
        var length = 0
        for word in words {
            if !line.isEmpty && length + 1 + word.count > 80 {
                lines.append(line)
                line = ""
                length = 0
            }
            if line.isEmpty {
                line = word
                length = word.count
            } else {
                line += " " + word
                length += 1 + word.count
            }
        }
        if !line.isEmpty { lines.append(line) }
        return headers.joined(separator: "\n") + "\n\n" + lines.joined(separator: "\n") + "\n"
    }

    /// Parses all games before returning any. A malformed later game therefore
    /// cannot silently replace the library with a partially imported file.
    /// Read all PGN headers without replaying moves (for library browsing).
    static func metadata(in text: String) throws -> [String: String] {
        var lexer = PGNLexer(text)
        var tags: [String: String] = [:]
        while let token = try lexer.next() {
            if case .tag(let key, let value) = token.kind { tags[key] = value }
            else { break }
        }
        return tags
    }

    static func parse(_ text: String, preserveObservedSpelling: Bool = false) throws -> [PGNGame] {
        var parser = PGNParser(text, preserveObservedSpelling: preserveObservedSpelling)
        return try parser.parse()
    }

    private static func escapeTag(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .components(separatedBy: .newlines).joined(separator: " ")
    }
}

struct PGNImportError: LocalizedError {
    let gameNumber: Int
    let move: String?
    let line: Int
    let problem: String

    var errorDescription: String? {
        let context = move.map { ", move \($0)" } ?? ""
        return "PGN game \(gameNumber)\(context), line \(line): \(problem)"
    }
}

private struct PGNParser {
    private var lexer: PGNLexer
    private var games: [PGNGame] = []
    private var tags: [String: String] = [:]
    private var states: [ChessState] = []
    private var moves: [ChessMove] = []
    private var records: [RecordedMove] = []
    private var hasMovetext = false
    private var variationDepth = 0
    private var lastMoveWasEnPassant = false
    private var numberBeforePeriods = false
    private var observedPositions: [String]? = nil

    private let preserveObservedSpelling: Bool

    init(_ text: String, preserveObservedSpelling: Bool) {
        lexer = PGNLexer(text)
        self.preserveObservedSpelling = preserveObservedSpelling
    }

    mutating func parse() throws -> [PGNGame] {
        while let token = try nextToken() {
            switch token.kind {
            case .variationStart:
                guard !moves.isEmpty else { throw error("A variation must follow a move.", at: token.line) }
                variationDepth += 1
            case .variationEnd:
                guard variationDepth > 0 else { throw error("Unexpected closing variation parenthesis.", at: token.line) }
                variationDepth -= 1
            default:
                // Variations are annotations, not additional performance moves.
                guard variationDepth == 0 else { continue }
                switch token.kind {
                case .tag(let name, let value):
                    guard !hasMovetext else {
                        throw error("The previous game is missing its result marker before the next header.", at: token.line)
                    }
                    guard tags[name] == nil else { throw error("Duplicate \(name) tag.", at: token.line) }
                    tags[name] = value
                case .nag:
                    guard !moves.isEmpty else { throw error("An annotation must follow a move.", at: token.line) }
                case .word(let word):
                    try consume(word, line: token.line)
                default: break
                }
            }
        }
        guard variationDepth == 0 else { throw error("Unclosed variation parenthesis.", at: lexer.line) }
        if !tags.isEmpty || hasMovetext {
            throw error("The game is missing its final result marker (1-0, 0-1, 1/2-1/2, or *).", at: lexer.line)
        }
        guard !games.isEmpty else { throw error("No games were found.", at: lexer.line) }
        return games
    }

    private mutating func nextToken() throws -> PGNToken? {
        do { return try lexer.next() }
        catch let syntax as PGNLexer.SyntaxError { throw error(syntax.problem, at: syntax.line) }
    }

    private mutating func preparePosition(line: Int) throws {
        guard states.isEmpty else { return }
        if let encoded = tags["HOSPositions"] {
            guard let data = Data(base64Encoded: encoded),
                  let positions = try? JSONDecoder().decode([String].self, from: data) else {
                throw error("Invalid recorded positions.", at: line)
            }
            observedPositions = positions
        }
        if let variant = tags["Variant"] {
            let name = variant.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard ["standard", "chess", "normal", "from position"].contains(name) else {
                throw error("Unsupported Variant \"\(variant)\". Only standard chess is supported.", at: line)
            }
        }
        if let setup = tags["SetUp"], setup != "0" && setup != "1" {
            throw error("SetUp must be 0 or 1.", at: line)
        }
        if tags["SetUp"] == "1" && tags["FEN"] == nil {
            throw error("SetUp 1 requires a FEN tag.", at: line)
        }
        if let result = tags["Result"], GameResult(rawValue: result) == nil {
            throw error("Invalid Result tag \"\(result)\".", at: line)
        }
        if let fen = tags["FEN"] {
            guard tags["SetUp"] != "0" else {
                throw error("The FEN tag conflicts with SetUp 0.", at: line)
            }
            guard let state = ChessState(fen: fen),
                  state.halfmoveClock < Int.max / 2, state.fullmoveNumber < Int.max / 2 else {
                throw error("Invalid starting FEN.", at: line)
            }
            // A side that has just moved cannot have left its own king in check.
            // This also excludes adjacent kings before asking for legal moves.
            guard state.isConsistentStart else {
                throw error("Invalid starting FEN: the side that just moved is in check.", at: line)
            }
            states = [state]
        } else {
            states = [.initial]
        }
    }

    private mutating func consume(_ raw: String, line: Int) throws {
        hasMovetext = true
        try preparePosition(line: line)
        var word = raw
        // Import format permits omitted numbers, separated periods, and move
        // numbers joined directly to SAN (for example 1.e4 or 23...Kg8).
        let digits = word.prefix { $0.isASCII && $0.isNumber }
        let remainder = word.dropFirst(digits.count)
        if !digits.isEmpty && (remainder.isEmpty || remainder.first == ".") {
            guard let number = Int(digits), number == states.last!.fullmoveNumber else {
                throw error("Move number \(digits) does not match the position (expected \(states.last!.fullmoveNumber)).", at: line)
            }
            word = String(remainder.drop(while: { $0 == "." }))
            numberBeforePeriods = true
            if word.isEmpty { return }
        } else if word.allSatisfy({ $0 == "." }) {
            guard numberBeforePeriods else { throw error("Periods without a move number.", at: line) }
            return
        }
        if let result = GameResult(rawValue: word) {
            if let declared = tags["Result"], declared != word {
                throw error("Result marker \(word) disagrees with the Result tag \(declared).", at: line)
            }
            if let observedPositions, observedPositions.count != moves.count { throw error("Recorded position count does not match moves.", at: line) }
            tags["Result"] = word
            games.append(PGNGame(id: UUID(), tags: tags, initialState: states[0],
                                 moves: moves, records: records, states: states, result: result))
            tags = [:]
            observedPositions = nil
            states = []
            moves = []
            records = []
            hasMovetext = false
            lastMoveWasEnPassant = false
            numberBeforePeriods = false
            return
        }
        if word == "e.p." || word == "ep" {
            guard lastMoveWasEnPassant else { throw error("En passant annotation does not follow an en passant capture.", at: line) }
            lastMoveWasEnPassant = false
            return
        }
        if ["!", "?", "!!", "??", "!?", "?!"].contains(word) {
            guard !moves.isEmpty else { throw error("An annotation must follow a move.", at: line) }
            return
        }
        let state = states.last!
        let normalized = Self.normalizedSAN(word)
        if let observedPositions {
            guard moves.count < observedPositions.count,
                  let next = ChessState(fen: observedPositions[moves.count], observed: true),
                  let transfer = state.observedTransfer(to: next.codes), next == transfer.next else {
                throw error("Invalid recorded transfer.", at: line)
            }
            guard normalized == transfer.explicitNotation || normalized == Self.normalizedSAN(transfer.notation) else {
                throw error("Move text does not match recorded transfer.", at: line)
            }
            records.append(RecordedMove(ply: moves.count + 1, moveNumber: state.fullmoveNumber,
                                        isWhite: state.codes[transfer.move.from] <= 6,
                                        san: preserveObservedSpelling ? word : transfer.notation,
                                        uci: transfer.move.uci, fenAfter: next.fen))
            moves.append(transfer.move); states.append(next)
            return
        }
        let legal = state.legalMoves
        // SAN generation replays the move and may scan the board for check.
        // A token can only spell moves whose destination, piece family, and
        // castling shape agree, so reject the rest before computing any SAN.
        func spellsToken(_ move: ChessMove) -> Bool {
            let kind = (state.codes[move.from] - 1) % 6
            if normalized.hasPrefix("O-O") { return kind == 0 && abs(move.to - move.from) == 2 }
            let body = normalized.firstIndex(of: "=").map { String(normalized[..<$0]) } ?? normalized
            guard String(body.suffix(2)) == BoardPosition.squareName(move.to) else { return false }
            guard let letter = normalized.first, "KQRBN".contains(letter) else { return kind == 5 }
            return kind == (letter == "K" ? 0 : letter == "Q" ? 1 : letter == "R" ? 2 : letter == "N" ? 3 : 4)
        }
        var match: (move: ChessMove, san: String)?
        for move in legal where spellsToken(move) {
            let san = state.san(for: move, legalMoves: legal)
            let canonical = Self.normalizedSAN(san)
            var matched = canonical == normalized
            if !matched, let piece = canonical.first, "KQRBN".contains(piece) {
                // Some exporters disambiguate even when the other piece is pinned.
                // Match only explicit origins of legal moves, retaining capture syntax.
                let origin = Array(move.uci.prefix(2))
                let ending = (canonical.contains("x") ? "x" : "") + String(canonical.suffix(2))
                matched = [String(origin[0]), String(origin[1]), String(origin)].contains {
                    String(piece) + $0 + ending == normalized
                }
            }
            if matched {
                guard match == nil else { match = nil; break }
                match = (move, san)
            }
        }
        guard let move = match?.move, let san = match?.san else {
            throw error("Illegal or ambiguous move \"\(word)\" for \(state.whiteToMove ? "White" : "Black").", at: line)
        }
        let next = state.applying(move)
        lastMoveWasEnPassant = state.enPassantTarget == move.to && state.codes[move.to] == 0 &&
            (state.codes[move.from] == 6 || state.codes[move.from] == 12) && move.from % 8 != move.to % 8
        moves.append(move)
        records.append(RecordedMove(ply: moves.count, moveNumber: state.fullmoveNumber,
                                    isWhite: state.whiteToMove, san: san, uci: move.uci, fenAfter: next.fen))
        states.append(next)
        numberBeforePeriods = false
    }

    private static func normalizedSAN(_ text: String) -> String {
        var san = text
        while let last = san.last, "!?+#".contains(last) { san.removeLast() }
        // Common import spellings use zero for castling or omit the promotion =.
        if san.hasPrefix("0-0") { san = san.replacingOccurrences(of: "0", with: "O") }
        if san.hasPrefix("o-o") { san = san.uppercased() }
        let characters = Array(san)
        if characters.count >= 3,
           "QRBN".contains(characters[characters.count - 1]),
           "18".contains(characters[characters.count - 2]),
           "abcdefgh".contains(characters[characters.count - 3]) {
            san.insert("=", at: san.index(before: san.endIndex))
        }
        return san
    }

    private func error(_ problem: String, at line: Int) -> PGNImportError {
        let move = states.last.map { "\($0.fullmoveNumber)\($0.whiteToMove ? "." : "...")" }
        return PGNImportError(gameNumber: games.count + 1, move: move, line: line, problem: problem)
    }
}

private struct PGNToken {
    enum Kind {
        case tag(String, String), word(String), nag, variationStart, variationEnd
    }
    let kind: Kind
    let line: Int
}

private struct PGNLexer {
    struct SyntaxError: Error {
        let problem: String
        let line: Int
    }

    // Scanning UTF-8 bytes keeps memory near the file size for imports up to
    // the documented 32 MB limit, instead of the 16 bytes per character a
    // [Character] copy plus two whole-string replacements would need.
    private static let delimiters: Set<UInt8> = Set("{}[]();$\"".unicodeScalars.map { UInt8($0.value) })

    private let bytes: [UInt8]
    private var index = 0
    private var column = 1
    private(set) var line = 1

    init(_ text: String) {
        var input = Array(text.utf8)
        // One normalization pass for CR/CRLF endings and no-break spaces;
        // files containing neither keep the single byte-per-character copy.
        if input.contains(13) || input.contains(0xC2) {
            var normalized = [UInt8]()
            normalized.reserveCapacity(input.count)
            var i = 0
            while i < input.count {
                let byte = input[i]
                if byte == 13 {
                    normalized.append(10)
                    if i + 1 < input.count, input[i + 1] == 10 { i += 1 }
                } else if byte == 0xC2, i + 1 < input.count, input[i + 1] == 0xA0 {
                    normalized.append(32)
                    i += 1
                } else {
                    normalized.append(byte)
                }
                i += 1
            }
            input = normalized
        }
        bytes = input
    }

    mutating func next() throws -> PGNToken? {
        if index == 0, bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { index = 3 }
        while let byte = current {
            if Self.isWhitespace(byte) { advance(); continue }
            if byte == UInt8(ascii: ";") || (byte == UInt8(ascii: "%") && column == 1) {
                while let item = current, item != 10 { advance() }
                continue
            }
            if byte == UInt8(ascii: "{") {
                let startLine = line
                advance()
                while let item = current, item != UInt8(ascii: "}") { advance() }
                guard current == UInt8(ascii: "}") else { throw SyntaxError(problem: "Unclosed comment.", line: startLine) }
                advance()
                continue
            }
            let tokenLine = line
            switch byte {
            case UInt8(ascii: "["): return try tag()
            case UInt8(ascii: "("): advance(); return PGNToken(kind: .variationStart, line: tokenLine)
            case UInt8(ascii: ")"): advance(); return PGNToken(kind: .variationEnd, line: tokenLine)
            case UInt8(ascii: "$"):
                advance()
                let start = index
                while let item = current, (48...57).contains(item) { advance() }
                guard index > start else { throw SyntaxError(problem: "A NAG ($) must be followed by a number.", line: tokenLine) }
                return PGNToken(kind: .nag, line: tokenLine)
            case UInt8(ascii: "}"), UInt8(ascii: "]"), UInt8(ascii: "\""):
                throw SyntaxError(problem: "Unexpected character \"\(String(UnicodeScalar(byte)))\".", line: tokenLine)
            default:
                let start = index
                while let item = current, !Self.isWhitespace(item), !Self.delimiters.contains(item) { advance() }
                return PGNToken(kind: .word(String(decoding: bytes[start..<index], as: UTF8.self)), line: tokenLine)
            }
        }
        return nil
    }

    private mutating func tag() throws -> PGNToken {
        let startLine = line
        advance()
        skipWhitespace()
        let start = index
        while let item = current, Self.isNameByte(item) { advance() }
        guard index > start else { throw SyntaxError(problem: "Missing tag name.", line: startLine) }
        let name = String(decoding: bytes[start..<index], as: UTF8.self)
        guard let afterName = current, Self.isWhitespace(afterName) else {
            throw SyntaxError(problem: "Expected whitespace after the \(name) tag name.", line: startLine)
        }
        skipWhitespace()
        guard current == UInt8(ascii: "\"") else { throw SyntaxError(problem: "Expected a quoted value for \(name).", line: startLine) }
        advance()
        var value: [UInt8] = []
        while let item = current, item != UInt8(ascii: "\"") {
            if item == UInt8(ascii: "\\") {
                advance()
                guard let escaped = current, escaped == UInt8(ascii: "\\") || escaped == UInt8(ascii: "\"") else {
                    throw SyntaxError(problem: "Invalid escape in the \(name) tag.", line: line)
                }
                value.append(escaped)
            } else {
                value.append(item == 10 ? UInt8(ascii: " ") : item)
            }
            advance()
        }
        guard current == UInt8(ascii: "\"") else { throw SyntaxError(problem: "Unclosed quoted value for \(name).", line: startLine) }
        advance()
        skipWhitespace()
        guard current == UInt8(ascii: "]") else { throw SyntaxError(problem: "Expected ] after the \(name) tag.", line: line) }
        advance()
        return PGNToken(kind: .tag(name, String(decoding: value, as: UTF8.self)), line: startLine)
    }

    private var current: UInt8? { index < bytes.count ? bytes[index] : nil }

    private mutating func advance() {
        if current == 10 { line += 1; column = 1 } else { column += 1 }
        index += 1
    }

    private mutating func skipWhitespace() {
        while let item = current, Self.isWhitespace(item) { advance() }
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 32 || (9...13).contains(byte)
    }

    private static func isNameByte(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 95
    }
}
