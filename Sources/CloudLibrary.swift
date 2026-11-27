import Foundation
import CryptoKit

/// Content identities travel between Macs; each local SQLite row keeps its own ID.
struct CloudGame: Codable, Equatable {
    let fingerprint: String
    let pgn: String
    let source: String
    let importID: String?

    init(fingerprint: String, pgn: String, source: String, importID: String? = nil) {
        self.fingerprint = fingerprint
        self.pgn = pgn
        self.source = source
        self.importID = importID
    }
}

struct CloudImport: Codable, Equatable {
    let id: String
    let name: String
    let originalPGN: String
}

struct CloudLibraryError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// A portable, append-only collection of games and their unmodified imports.
/// A metadata edit changes a game's fingerprint, so independent edits survive
/// a merge as separate versions instead of overwriting one another.
struct CloudLibrarySnapshot: Codable, Equatable {
    static let currentVersion = 1
    static let maximumBytes = 50 * 1024 * 1024

    let version: Int
    let games: [CloudGame]
    let imports: [CloudImport]

    /// Validation replays every PGN, and a single merge run validates the same
    /// immutable snapshots repeatedly. Snapshot values are copied freely, so
    /// the memoized result lives in a shared reference cell; content never
    /// changes after construction. The memo stores plain arrays rather than a
    /// snapshot so a returned value cannot retain its own memo.
    private final class ValidationMemo: @unchecked Sendable {
        private let lock = NSLock()
        private var memo: (games: [CloudGame], imports: [CloudImport], summaries: [String: GameSummary])?

        func validated(
            _ compute: () throws -> ([CloudGame], [CloudImport], [String: GameSummary])
        ) rethrows -> (snapshot: CloudLibrarySnapshot, summaries: [String: GameSummary]) {
            lock.lock()
            defer { lock.unlock() }
            if let memo {
                return (CloudLibrarySnapshot(games: memo.games, imports: memo.imports), memo.summaries)
            }
            let (games, imports, summaries) = try compute()
            memo = (games, imports, summaries)
            return (CloudLibrarySnapshot(games: games, imports: imports), summaries)
        }
    }

    private var validationMemo = ValidationMemo()

    private enum CodingKeys: String, CodingKey { case version, games, imports }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.version == rhs.version && lhs.games == rhs.games && lhs.imports == rhs.imports
    }

    init(version: Int = Self.currentVersion, games: [CloudGame] = [], imports: [CloudImport] = []) {
        self.version = version
        self.games = games
        self.imports = imports
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw sizeError }
        do {
            let snapshot = try JSONDecoder().decode(Self.self, from: data)
            return try snapshot.validated().snapshot
        } catch let error as CloudLibraryError { throw error }
        catch { throw CloudLibraryError(message: "The Dropbox games database is invalid: \(error.localizedDescription)") }
    }

    func encoded() throws -> Data {
        let snapshot = try validated().snapshot
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(snapshot)
        guard data.count <= Self.maximumBytes else { throw Self.sizeError }
        return data
    }

    func merged(with other: Self) throws -> Self {
        let left = try validated().snapshot
        let right = try other.validated().snapshot
        var allImports = Dictionary(uniqueKeysWithValues: left.imports.map { ($0.id, $0) })
        for imported in right.imports {
            if let existing = allImports[imported.id] {
                guard existing.originalPGN == imported.originalPGN else {
                    throw CloudLibraryError(message: "An original import has conflicting contents. No games were changed.")
                }
                // Names and sources are descriptive, not identities. Picking
                // the same winner in either merge direction makes retries stable.
                if imported.name < existing.name { allImports[imported.id] = imported }
            } else { allImports[imported.id] = imported }
        }
        var allGames = Dictionary(uniqueKeysWithValues: left.games.map { ($0.fingerprint, $0) })
        for game in right.games {
            if let existing = allGames[game.fingerprint] {
                guard existing.pgn == game.pgn else {
                    throw CloudLibraryError(message: "A game has conflicting contents. No games were changed.")
                }
                if Self.precedes(game, existing) { allGames[game.fingerprint] = game }
            } else { allGames[game.fingerprint] = game }
        }
        let result = Self(games: allGames.values.sorted { $0.fingerprint < $1.fingerprint },
                          imports: allImports.values.sorted { $0.id < $1.id })
        try Self.checkContentSize(of: result.games, imports: result.imports)
        return result
    }

    /// Only lightweight summaries survive validation; replay state arrays for
    /// each PGN can be released before validating the next game.
    struct GameSummary {
        let tags: [String: String]
        let result: String
        let plies: Int
    }

    func validated() throws -> (snapshot: Self, summaries: [String: GameSummary]) {
        try validationMemo.validated { [version, games, imports] in
            guard version == Self.currentVersion else {
                throw CloudLibraryError(message: "This Dropbox games database uses an unsupported format (version \(version)). No games were changed.")
            }
            try Self.checkContentSize(of: games, imports: imports)
            var checkedImports: [String: CloudImport] = [:]
            for imported in imports {
                guard imported.id == Self.fingerprint(imported.originalPGN) else {
                    throw CloudLibraryError(message: "An original import failed its integrity check. No games were changed.")
                }
                guard checkedImports[imported.id] == nil else {
                    throw CloudLibraryError(message: "The Dropbox games database contains a repeated import identity. No games were changed.")
                }
                do { _ = try PGNGame.parse(imported.originalPGN) }
                catch { throw CloudLibraryError(message: "An original import is invalid: \(error.localizedDescription)") }
                checkedImports[imported.id] = imported
            }
            var checkedGames: [String: CloudGame] = [:]
            var summaries: [String: GameSummary] = [:]
            for game in games {
                guard game.fingerprint == Self.fingerprint(game.pgn) else {
                    throw CloudLibraryError(message: "A game failed its integrity check. No games were changed.")
                }
                guard checkedGames[game.fingerprint] == nil else {
                    throw CloudLibraryError(message: "The Dropbox games database contains a repeated game identity. No games were changed.")
                }
                if let importID = game.importID, checkedImports[importID] == nil {
                    throw CloudLibraryError(message: "A game is missing its original import. No games were changed.")
                }
                let parsed: [PGNGame]
                // Fingerprints include the exact validated spelling in older Display recordings.
                do { parsed = try PGNGame.parse(game.pgn, preserveObservedSpelling: true) }
                catch { throw CloudLibraryError(message: "A game is invalid: \(error.localizedDescription)") }
                guard parsed.count == 1, let parsedGame = parsed.first, parsedGame.pgn == game.pgn else {
                    throw CloudLibraryError(message: "A Dropbox game is not in the supported canonical PGN format. No games were changed.")
                }
                checkedGames[game.fingerprint] = game
                summaries[game.fingerprint] = GameSummary(tags: parsedGame.tags, result: parsedGame.result.rawValue, plies: parsedGame.moves.count)
            }
            return (checkedGames.values.sorted { $0.fingerprint < $1.fingerprint },
                    checkedImports.values.sorted { $0.id < $1.id }, summaries)
        }
    }

    private static func precedes(_ first: CloudGame, _ second: CloudGame) -> Bool {
        if first.source != second.source { return first.source < second.source }
        // Prefer an archived original over an absent reference.
        if first.importID == nil { return false }
        if second.importID == nil { return true }
        return first.importID! < second.importID!
    }

    private static func checkContentSize(of games: [CloudGame], imports: [CloudImport]) throws {
        var remaining = Self.maximumBytes
        func include(_ text: String) throws {
            let count = text.utf8.count
            guard count <= remaining else { throw Self.sizeError }
            remaining -= count
        }
        // Bound both payload bytes and empty-entry overhead before parsing.
        guard games.count <= Self.maximumBytes / 128,
              imports.count <= Self.maximumBytes / 128 else { throw Self.sizeError }
        for game in games {
            try include(game.fingerprint)
            try include(game.pgn)
            try include(game.source)
            if let importID = game.importID { try include(importID) }
        }
        for imported in imports {
            try include(imported.id)
            try include(imported.name)
            try include(imported.originalPGN)
        }
    }

    static func fingerprint(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static var sizeError: CloudLibraryError {
        CloudLibraryError(message: "The Dropbox games database exceeds the 50 MB limit. No games were changed.")
    }
}
