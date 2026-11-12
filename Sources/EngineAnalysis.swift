import Foundation
import Combine

struct EngineLine: Identifiable, Equatable {
    let rank: Int
    let depth: Int
    let score: String
    let moves: [ChessMove]
    let notation: String
    var id: Int { rank }

    static func parse(_ line: String, state: ChessState) -> EngineLine? {
        let words = line.split(separator: " ").map(String.init)
        func value(_ key: String) -> String? {
            guard let i = words.firstIndex(of: key), i + 1 < words.count else { return nil }
            return words[i + 1]
        }
        guard words.first == "info", !words.contains("lowerbound"), !words.contains("upperbound"),
              let depth = value("depth").flatMap(Int.init),
              let rank = value("multipv").flatMap(Int.init), (1...2).contains(rank),
              let scoreIndex = words.firstIndex(of: "score"), scoreIndex + 2 < words.count,
              let scoreValue = Int(words[scoreIndex + 2]),
              let pv = words.firstIndex(of: "pv"), pv + 1 < words.count else { return nil }
        let score: String
        switch words[scoreIndex + 1] {
        case "cp":
            let whiteScore = Double(scoreValue) * (state.whiteToMove ? 1 : -1)
            score = String(format: "%+.2f", (whiteScore == 0 ? 0 : whiteScore) / 100)
        case "mate":
            // A negative distance or mate 0 means the side to move is (or is
            // being) mated; scores display from White's perspective.
            let whiteIsMated = scoreValue > 0 ? !state.whiteToMove : state.whiteToMove
            score = "\(whiteIsMated ? "−" : "+")M\(scoreValue.magnitude)"
        default: return nil
        }
        var position = state
        var moves: [ChessMove] = []
        var notation: [String] = []
        for uci in words[(pv + 1)...].prefix(10) {
            let legalMoves = position.legalMoves
            let normalized = uci.lowercased()
            guard let move = legalMoves.first(where: { $0.uci == normalized }) else { break }
            if position.whiteToMove { notation.append("\(position.fullmoveNumber).") }
            else if moves.isEmpty { notation.append("\(position.fullmoveNumber)…") }
            notation.append(position.san(for: move, legalMoves: legalMoves))
            moves.append(move)
            position = position.applying(move)
        }
        guard !moves.isEmpty else { return nil }
        return EngineLine(rank: rank, depth: depth, score: score, moves: moves,
                          notation: notation.joined(separator: " "))
    }

    /// Cheap depth extraction so stale `info` lines can be rejected before the
    /// expensive principal-variation legalization inside parse(_:state:).
    static func depth(in line: String) -> Int? {
        let words = line.split(separator: " ")
        guard let i = words.firstIndex(of: "depth"), i + 1 < words.count else { return nil }
        return Int(words[i + 1])
    }
}

/// Stockfish emits MultiPV lines in rank order, but an unfinished iteration may
/// mix the current depth with a previous-depth alternative. Keep each emission
/// separate so it cannot replace one rank in a previously published result.
struct EngineLineBatch {
    private var pending: [EngineLine] = []
    private var latestDepth = 0

    mutating func receive(_ text: String, state: ChessState, expectedCount: Int) -> [EngineLine]? {
        let words = text.split(separator: " ")
        guard words.first == "info", let index = words.firstIndex(of: "multipv"),
              index + 1 < words.count, let rank = Int(words[index + 1]),
              (1...2).contains(rank), (1...2).contains(expectedCount) else { return nil }
        // Even an inexact/bounded rank one starts a new output batch. Its score
        // is not usable, and neither is a later rank without its exact first row.
        if rank == 1 { pending.removeAll(keepingCapacity: true) }
        guard let depth = EngineLine.depth(in: text), depth >= latestDepth,
              let candidate = EngineLine.parse(text, state: state) else {
            pending.removeAll(keepingCapacity: true)
            return nil
        }
        guard rank == pending.count + 1,
              pending.first.map({ $0.depth == candidate.depth }) ?? true else {
            pending.removeAll(keepingCapacity: true)
            return nil
        }
        pending.append(candidate)
        guard pending.count == expectedCount else { return nil }
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        // An alternative must start with a different legal move. Keep the last
        // complete result if the engine stops during an inconsistent update.
        guard Set(batch.compactMap { $0.moves.first?.uci }).count == expectedCount else { return nil }
        latestDepth = candidate.depth
        return batch
    }
}

/// Each position gets an isolated UCI process. Generation checks reject late output
/// after navigation; reading and searching never block the UI thread.
#if os(macOS)
final class EngineAnalysis: ObservableObject {
    @Published private(set) var lines: [EngineLine] = []
    @Published private(set) var status = "Choose a position to analyze."
    @Published private(set) var name = "Stockfish"
    @Published private(set) var searching = false
    private var process: Process?
    private var input: FileHandle?
    private var generation = 0
    private var requestKey: String?
    private var pending: DispatchWorkItem?
    private var outputBatch = EngineLineBatch()
    private var expectedLineCount = 0
    private let executable: String?
    private let responseTimeout: TimeInterval

    /// Prefer the engine shipped with the app, while retaining separately
    /// installed Homebrew engines for development or older app bundles.
    static func discoverExecutable(
        bundledPath: String? = Bundle.main.url(forAuxiliaryExecutable: "stockfish")?.path,
        systemPaths: [String] = ["/opt/homebrew/bin/stockfish", "/usr/local/bin/stockfish"]
    ) -> String? {
        ([bundledPath].compactMap { $0 } + systemPaths).first { path in
            var isDirectory: ObjCBool = false
            return (path as NSString).isAbsolutePath &&
                FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) &&
                !isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: path)
        }
    }

    init(executable: String? = nil, responseTimeout: TimeInterval = 15) {
        self.executable = executable ?? Self.discoverExecutable()
        self.responseTimeout = responseTimeout
    }

    func analyze(state: ChessState?, positionCommand: String? = nil) {
        let key = state.map { (positionCommand ?? "position fen \($0.fen)") + "|" + $0.fen }
        guard key != requestKey else { return }
        stop()
        requestKey = key
        guard let state else { return }
        // Recorded physical positions may deliberately include unchecked moves.
        // Keep them available for review, but never send invalid positions to UCI.
        guard ChessState(fen: state.fen) != nil, state.isConsistentStart else {
            status = "Engine analysis is unavailable for this recorded position."
            return
        }
        let legalMoves = state.legalMoves
        if legalMoves.isEmpty {
            status = state.isInCheck ? "Checkmate. No legal moves." : "Stalemate. No legal moves."
            return
        }
        if state.hasInsufficientMaterial { status = "Draw by insufficient material."; return }
        guard let executable else {
            status = "Stockfish is not installed. Install it with: brew install stockfish"
            return
        }
        status = "Starting Stockfish…"
        searching = true
        expectedLineCount = min(2, legalMoves.count)
        let token = generation
        let work = DispatchWorkItem { [weak self] in
            self?.launch(executable, state: state, command: positionCommand ?? "position fen \(state.fen)", token: token)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    func stop() {
        generation += 1
        pending?.cancel()
        pending = nil
        if let process, process.isRunning { process.terminate() }
        try? input?.close()
        process = nil
        input = nil
        requestKey = nil
        lines = []
        outputBatch = EngineLineBatch()
        expectedLineCount = 0
        searching = false
        status = "Choose a position to analyze."
    }

    private func send(_ command: String) {
        do { try input?.write(contentsOf: Data((command + "\n").utf8)) }
        catch { stop(); status = "Could not communicate with Stockfish." }
    }

    private func launch(_ executable: String, state: ChessState, command: String, token: Int) {
        guard generation == token else { return }
        let task = Process()
        let stdin = Pipe(), stdout = Pipe()
        task.executableURL = URL(fileURLWithPath: executable)
        task.standardInput = stdin
        task.standardOutput = stdout
        task.standardError = stdout
        do { try task.run() }
        catch { searching = false; status = "Could not start Stockfish: \(error.localizedDescription)"; return }
        process = task
        input = stdin.fileHandleForWriting
        let reader = stdout.fileHandleForReading
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var buffer = Data()
            while true {
                let data = reader.availableData
                if data.isEmpty { break }
                buffer.append(data)
                while let newline = buffer.firstIndex(of: 10) {
                    let line = String(decoding: buffer[..<newline], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    buffer.removeSubrange(...newline)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation == token else { return }
                        self.receive(line, state: state, command: command)
                    }
                }
            }
            try? reader.close()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                if self.searching { self.searching = false; self.status = "Stockfish stopped unexpectedly. Change position to retry." }
            }
        }
        send("uci")
        DispatchQueue.main.asyncAfter(deadline: .now() + responseTimeout) { [weak self] in
            // Preliminary info does not guarantee the timed search will finish.
            // A stalled engine must also time out after publishing candidates.
            guard let self, self.generation == token, self.searching else { return }
            self.stop()
            self.status = "Stockfish did not respond. Change position to retry."
        }
    }

    private func receive(_ line: String, state: ChessState, command: String) {
        if line.hasPrefix("id name ") { name = String(line.dropFirst(8)) }
        if line == "uciok" {
            send("setoption name Threads value 2\nsetoption name Hash value 64\nsetoption name MultiPV value 2\nisready")
        } else if line == "readyok" {
            status = "Analyzing · \(state.whiteToMove ? "White" : "Black") to move"
            send(command + "\ngo movetime 10000")
        } else if line.hasPrefix("bestmove ") {
            searching = false
            status = "Analysis complete · \(state.whiteToMove ? "White" : "Black") to move"
            send("quit")
        } else if let batch = outputBatch.receive(line, state: state, expectedCount: expectedLineCount) {
            lines = batch
        }
    }

    deinit { if let process, process.isRunning { process.terminate() } }
}
#else
/// Native iPad searches run in-process on Stockfish's own worker threads. The
/// bridge serializes requests; generation checks discard late callbacks.
final class EngineAnalysis: ObservableObject {
    @Published private(set) var lines: [EngineLine] = []
    @Published private(set) var status = "Choose a position to analyze."
    @Published private(set) var name = "Stockfish 19"
    @Published private(set) var searching = false
    private let bridge: HOSStockfishBridge?
    private let searchDuration: TimeInterval
    private var generation = 0
    private var requestKey: String?
    private var pending: DispatchWorkItem?
    private var outputBatch = EngineLineBatch()
    private var expectedLineCount = 0

    init(searchDuration: TimeInterval = 3, networkPath: String? = nil) {
        let path = networkPath ?? Bundle.main.path(forResource: "nn-1a298aa575a0", ofType: "nnue")
        bridge = path.map(HOSStockfishBridge.init(networkPath:))
        self.searchDuration = searchDuration
    }

    func analyze(state: ChessState?, positionCommand: String? = nil) {
        let key = state.map { (positionCommand ?? "position fen \($0.fen)") + "|" + $0.fen }
        guard key != requestKey else { return }
        stop()
        requestKey = key
        guard let state else { return }
        guard ChessState(fen: state.fen) != nil, state.isConsistentStart else {
            status = "Engine analysis is unavailable for this recorded position."
            return
        }
        let legalMoves = state.legalMoves
        if legalMoves.isEmpty {
            status = state.isInCheck ? "Checkmate. No legal moves." : "Stalemate. No legal moves."
            return
        }
        if state.hasInsufficientMaterial { status = "Draw by insufficient material."; return }
        guard let bridge else {
            status = "Stockfish's evaluation network is missing. Reinstall the app."
            return
        }
        var fen = state.fen
        var moves: [String] = []
        if let command = positionCommand, command.hasPrefix("position fen ") {
            let parts = String(command.dropFirst("position fen ".count)).components(separatedBy: " moves ")
            fen = parts[0]
            if parts.count > 1 { moves = parts[1].split(separator: " ").map(String.init) }
        }
        status = "Analyzing · \(state.whiteToMove ? "White" : "Black") to move"
        searching = true
        expectedLineCount = min(2, legalMoves.count)
        let token = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token else { return }
            bridge.analyze(fen: fen, moves: moves, duration: Int(self.searchDuration * 1000)) { [weak self] line in
                DispatchQueue.main.async {
                    guard let self, self.generation == token else { return }
                    self.receive(line, state: state)
                }
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(20, searchDuration + 15)) { [weak self] in
            guard let self, self.generation == token, self.searching else { return }
            self.stop()
            self.status = "Stockfish did not respond. Change position to retry."
        }
    }

    func stop() {
        generation += 1
        pending?.cancel()
        pending = nil
        bridge?.stop()
        requestKey = nil
        lines = []
        outputBatch = EngineLineBatch()
        expectedLineCount = 0
        searching = false
        status = "Choose a position to analyze."
    }

    private func receive(_ line: String, state: ChessState) {
        if line.hasPrefix("error ") {
            searching = false
            status = String(line.dropFirst(6))
        } else if line.hasPrefix("bestmove ") {
            searching = false
            status = "Analysis complete · \(state.whiteToMove ? "White" : "Black") to move"
        } else if let batch = outputBatch.receive(line, state: state, expectedCount: expectedLineCount) {
            lines = batch
        }
    }

    deinit { bridge?.stop() }
}
#endif
