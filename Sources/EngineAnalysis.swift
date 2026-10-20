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
            let positive = state.whiteToMove ? scoreValue >= 0 : scoreValue <= 0
            score = "\(positive ? "+" : "−")M\(scoreValue.magnitude)"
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

/// Each position gets an isolated UCI process. Generation checks reject late output
/// after navigation; reading and searching never block the UI thread.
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
    private var depthLines: [Int: [Int: EngineLine]] = [:]
    private var latestDepth = 0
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
        depthLines = [:]
        latestDepth = 0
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
        } else if let depth = EngineLine.depth(in: line), depth >= latestDepth,
                  let candidate = EngineLine.parse(line, state: state) {
            depthLines[candidate.depth, default: [:]][candidate.rank] = candidate
            if let batch = depthLines[candidate.depth], batch.count == expectedLineCount {
                lines = batch.values.sorted { $0.rank < $1.rank }
                latestDepth = candidate.depth
                depthLines = depthLines.filter { $0.key >= latestDepth }
            }
        }
    }

    deinit { if let process, process.isRunning { process.terminate() } }
}
