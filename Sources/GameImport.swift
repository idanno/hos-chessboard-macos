import Foundation
import Darwin

struct ImportedGames {
    let games: [PGNGame]
    let originalPGN: String
    let note: String?
}

enum GameImport {
    #if os(macOS)
    static let supportedExtensions = ["pgn", "txt", "cbh", "cbv", "2cbh", "2cbv", "cbf"]
    #else
    static let supportedExtensions = ["pgn", "txt"]
    #endif
    static func read(_ url: URL, helperURL: URL? = nil) throws -> ImportedGames {
        switch url.pathExtension.lowercased() {
        case "pgn", "txt":
            let data = try boundedData(url, limit: 32 * 1024 * 1024)
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) else {
                throw LibraryError(message: "This PGN's text encoding could not be read.")
            }
            let games = try PGNGame.parse(text)
            guard games.count <= 5000 else { throw LibraryError(message: "Import up to 5,000 games at a time. Split this PGN into smaller files.") }
            return ImportedGames(games: games, originalPGN: text, note: nil)
        #if os(macOS)
        case "cbh": return try readCBH(url, helperURL: helperURL)
        case "cbv", "2cbv", "2cbh", "cbf":
            throw LibraryError(message: "This ChessBase format (.\(url.pathExtension)) is not supported directly. In ChessBase, copy the games to a PGN database or a classic CBH database, then import that file here. For CBH, keep its companion files together.")
        default: throw LibraryError(message: "Choose a PGN file or a classic ChessBase .cbh database.")
        #else
        case "cbh", "cbv", "2cbv", "2cbh", "cbf":
            throw LibraryError(message: "Import ChessBase games on your Mac, then export them as PGN or merge your library with Dropbox to open them on iPad.")
        default: throw LibraryError(message: "Choose a PGN file (.pgn or .txt).")
        #endif
        }
    }
    private static func boundedData(_ url: URL, limit: Int) throws -> Data {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= limit else {
            throw LibraryError(message: "This file is too large. Import a smaller database (PGN: 32 MB; CBH companion files: 256 MB total).")
        }
        return try Data(contentsOf: url)
    }
    #if os(macOS)
    private struct CBHGame: Decodable { let tags: [String: String]; let fen: String; let moves: [String] }
    private static func readCBH(_ url: URL, helperURL: URL?) throws -> ImportedGames {
        let helper = helperURL ?? Bundle.main.url(forAuxiliaryExecutable: "cbh-reader")
        guard let helper, FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw LibraryError(message: "The ChessBase reader is missing. Rebuild or reinstall HOS Board.")
        }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("hos-cbh-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        // The decoder expects lowercase companion names; a private copy also
        // guarantees the original ChessBase files are never opened for writing.
        let files = try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: [.fileSizeKey])
        var total = 0
        for ext in ["cbh", "cbp", "cbt", "cbc", "cbs", "cbg", "cba"] {
            guard let file = files.first(where: { $0.deletingPathExtension().lastPathComponent.lowercased() == url.deletingPathExtension().lastPathComponent.lowercased() && $0.pathExtension.lowercased() == ext }) else {
                throw LibraryError(message: "Missing ChessBase companion .\(ext). Keep all files belonging to this CBH database in the same folder.")
            }
            let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            total += values.fileSize ?? 0
            guard values.isRegularFile == true, total <= 256 * 1024 * 1024 else { throw LibraryError(message: "CBH imports are limited to 256 MB. Export a smaller database first.") }
            try FileManager.default.copyItem(at: file, to: temporary.appendingPathComponent("database." + ext))
        }
        let output = temporary.appendingPathComponent("decoded.json")
        let log = temporary.appendingPathComponent("reader.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: log)
        defer { try? logHandle.close() }
        let task = Process()
        task.executableURL = helper
        task.arguments = [temporary.appendingPathComponent("database.cbh").path, output.path]
        task.standardOutput = logHandle
        task.standardError = logHandle
        let done = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in done.signal() }
        try task.run()
        if done.wait(timeout: .now() + 120) == .timedOut {
            task.terminate()
            if done.wait(timeout: .now() + 2) == .timedOut { kill(task.processIdentifier, SIGKILL); task.waitUntilExit() }
            throw LibraryError(message: "ChessBase conversion timed out. Export a smaller PGN or CBH database and try again.")
        }
        guard task.terminationStatus == 0 else {
            let detail = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            throw LibraryError(message: "ChessBase conversion failed. " + String(detail.prefix(600)))
        }
        let decoded = try JSONDecoder().decode([CBHGame].self, from: boundedData(output, limit: 64 * 1024 * 1024))
        guard !decoded.isEmpty else { throw LibraryError(message: "No standard chess games were found in this database.") }
        var games: [PGNGame] = []
        for (index, item) in decoded.enumerated() {
            guard let initial = ChessState(fen: item.fen), initial.isConsistentStart,
                  let result = GameResult(rawValue: item.tags["Result"] ?? "*") else {
                throw LibraryError(message: "Unsupported starting position or result in ChessBase game \(index + 1). Export standard chess games as PGN instead.")
            }
            if let variant = item.tags["Variant"] {
                let name = variant.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard ["standard", "chess", "normal", "from position"].contains(name) else {
                    throw LibraryError(message: "Unsupported Variant \"\(variant)\" in ChessBase game \(index + 1). Only standard chess is supported.")
                }
            }
            var state = initial
            var states = [initial], records: [RecordedMove] = [], moves: [ChessMove] = []
            for uci in item.moves {
                guard let move = state.move(uci: uci) else { throw LibraryError(message: "Invalid or unsupported move \(uci) in ChessBase game \(index + 1). Nothing was imported.") }
                let next = state.applying(move)
                records.append(RecordedMove(ply: moves.count + 1, moveNumber: state.fullmoveNumber, isWhite: state.whiteToMove, san: state.san(for: move), uci: uci, fenAfter: next.fen))
                moves.append(move); states.append(next); state = next
            }
            // The replay above already validated everything the PGN importer
            // would check; constructing the game directly avoids replaying it
            // a second time through a generated PGN round trip.
            games.append(PGNGame(id: UUID(), tags: item.tags, initialState: initial,
                                 moves: moves, records: records, states: states, result: result))
        }
        return ImportedGames(games: games, originalPGN: games.map(\.pgn).joined(separator: "\n"),
                             note: "ChessBase main lines and game details imported. Annotations, side variations, and multimedia are not imported; keep your original ChessBase files.")
    }
    #endif
}
