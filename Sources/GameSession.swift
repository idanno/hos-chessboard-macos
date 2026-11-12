import Foundation
import Combine
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif
import UniformTypeIdentifiers

/// A stable snapshot keeps a file export independent of moves played while the
/// system document picker is open.
struct PGNExportRequest: Identifiable, Equatable {
    let id = UUID()
    let pgn: String
    let filename: String
}

/// Coordinates stable sensor snapshots and durable game records on the main thread.
final class GameSession: ObservableObject {
    @Published private(set) var recorder: GameRecorder
    @Published private(set) var connected = false
    @Published private(set) var settling = false
    @Published private(set) var hasValidSnapshot = false
    @Published private(set) var physicalCodes: [UInt8]?
    @Published private(set) var recordingEnabled = true
    @Published private(set) var needsResumeSynchronization = false
    @Published var storageError: String?
    @Published var exportMessage: String?
    @Published var exportRequest: PGNExportRequest?
    var onSaveToLibrary: ((String, String) throws -> Void)?
    private var pending: DispatchWorkItem?
    private var generation = 0
    private let sessionURL: URL
    private var savingBlocked = false
    private var autosaveFailed = false

    var archiveDirectory: URL { sessionURL.deletingLastPathComponent().appendingPathComponent("Games", isDirectory: true) }

    init(sessionURL: URL? = nil) {
        let args = CommandLine.arguments
        if let sessionURL {
            self.sessionURL = sessionURL
        } else if let index = args.firstIndex(of: "--session-file"), index + 1 < args.count {
            self.sessionURL = URL(fileURLWithPath: args[index + 1])
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.sessionURL = support.appendingPathComponent("HOS Board/current-game.json")
        }
        recorder = GameRecorder()
        if FileManager.default.fileExists(atPath: self.sessionURL.path) {
            do {
                let saved = try JSONDecoder().decode(SavedGame.self, from: Data(contentsOf: self.sessionURL))
                recorder = try GameRecorder.restore(saved)
            } catch {
                // Preserve the unreadable original rather than overwrite a potentially recoverable game.
                let backup = self.sessionURL.deletingLastPathComponent().appendingPathComponent("unreadable-\(UUID().uuidString).json")
                do { try FileManager.default.moveItem(at: self.sessionURL, to: backup) }
                catch { savingBlocked = true; storageError = "The saved game could not be read or preserved. Automatic saving is disabled; export your PGN manually."; return }
                storageError = "The previous saved game could not be read. Its original file was preserved."
            }
        }
    }

    var statusText: String {
        if !recordingEnabled { return "Live recording is paused while reviewing games." }
        if !connected { return recorder.result == .ongoing ? "Tap a piece or drag it to make a move." : recorder.statusText }
        if !hasValidSnapshot { return "Waiting for a valid board reading…" }
        if needsResumeSynchronization { return "Restore the recorded position to resume recording, or start a new game." }
        if settling { return "Waiting for the pieces to settle…" }
        return recorder.statusText
    }
    var matchesRecordedPosition: Bool { physicalCodes == recorder.state.codes }
    var canConfirm: Bool { recordingEnabled && !needsResumeSynchronization && connected && hasValidSnapshot && !settling && recorder.pendingConfirmationSAN != nil }
    var canRecoverMissedMoves: Bool {
        recordingEnabled && connected && hasValidSnapshot && !settling &&
        !needsResumeSynchronization && !recorder.observationOnly &&
        recorder.isArmed && recorder.result == .ongoing &&
        physicalCodes != nil && !matchesRecordedPosition
    }

    func setObservationOnly(_ enabled: Bool) {
        cancelPending()
        recorder.setObservationOnly(enabled)
    }

    func setRecordingEnabled(_ enabled: Bool) {
        guard enabled != recordingEnabled else { return }
        cancelPending()
        recordingEnabled = enabled
        // Review/rehearsal may leave the physical board on any legal successor.
        // Require the recorded position before accepting another live move.
        needsResumeSynchronization = true
        if enabled, connected, hasValidSnapshot, physicalCodes == recorder.state.codes {
            needsResumeSynchronization = false
            _ = recorder.observe(codes: recorder.state.codes)
            persist()
        }
    }

    func setConnection(_ value: Bool) {
        connected = value
        invalidateSnapshot()
    }
    func invalidateSnapshot() {
        cancelPending()
        hasValidSnapshot = false
        physicalCodes = nil
    }
    func cancelPending() {
        generation += 1
        pending?.cancel()
        pending = nil
        settling = false
    }
    /// Resolved game positions can be recorded immediately. Raw sensor reports
    /// still wait for pieces to settle before validating a move.
    func observe(_ position: BoardPosition, settled: Bool = false) {
        guard connected else { return }
        cancelPending()
        physicalCodes = position.codes
        hasValidSnapshot = true
        guard recordingEnabled else { return }
        if needsResumeSynchronization {
            guard position.codes == recorder.state.codes else { return }
            needsResumeSynchronization = false
        }
        // Completed game snapshots must not replace one another in the sensor
        // debounce window: each can represent a separate legal move.
        if settled || position.codes == recorder.state.codes {
            let observation = recorder.observe(codes: position.codes)
            // Two completed captures can resemble an unfinished single capture
            // when the replacing piece has the same type as the captured piece.
            if settled && (observation == .mismatch || observation == .incomplete) {
                _ = recorder.recoverMissedMoves(codes: position.codes)
            }
            persist()
            return
        }
        settling = true
        let token = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, self.connected else { return }
            self.settling = false
            self.pending = nil
            _ = self.recorder.observe(codes: position.codes)
            self.persist()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }
    @discardableResult
    func playOffline(_ move: ChessMove) -> Bool {
        guard !connected, recordingEnabled else { return false }
        cancelPending()
        guard recorder.play(move) else { return false }
        // A later USB connection must match the virtual game before recording resumes.
        needsResumeSynchronization = true
        persist()
        return true
    }

    func confirmMove() {
        guard canConfirm else { return }
        if recorder.confirmPendingMove() { persist() }
    }
    @discardableResult
    func recoverMissedMoves() -> Bool {
        guard canRecoverMissedMoves, let codes = physicalCodes else {
            exportMessage = "The board or recording changed. Return to live Analysis with a valid connected board position, then try again."
            return false
        }
        let priorCount = recorder.history.count
        guard recorder.recoverMissedMoves(codes: codes, explicitlyRequested: true) else {
            exportMessage = "Could not identify a unique sequence. Enter the missing moves in their played order, or restore the recorded position."
            return false
        }
        persist()
        let count = recorder.history.count - priorCount
        exportMessage = "Recovered \(count) missed \(count == 1 ? "move" : "moves")."
        return true
    }
    @discardableResult
    func recoverMissingMoves(_ text: String) -> Bool {
        guard canRecoverMissedMoves, let codes = physicalCodes else {
            exportMessage = "The board or recording changed. Return to live Analysis with a valid connected board position, then try again."
            return false
        }
        let priorCount = recorder.history.count
        guard recorder.recoverMissingMoves(text, codes: codes) else {
            exportMessage = "Enter up to 16 legal moves in their played order, such as Nf3 e6. The final position must match the connected board."
            return false
        }
        persist()
        let count = recorder.history.count - priorCount
        exportMessage = "Recovered \(count) missed \(count == 1 ? "move" : "moves")."
        return true
    }
    func undo() { changeHistory(redo: false) }
    func redo() { changeHistory(redo: true) }
    private func changeHistory(redo: Bool) {
        cancelPending()
        let changed = redo ? recorder.redo() : recorder.undo()
        guard changed else { return }
        // HID filters duplicate reports, so acknowledge an already matching board now.
        if recordingEnabled, connected, hasValidSnapshot, let codes = physicalCodes,
           codes == recorder.state.codes {
            needsResumeSynchronization = false
            _ = recorder.observe(codes: codes)
        }
        persist()
    }
    func receive(_ position: BoardPosition, settled: Bool = false) {
        observe(position, settled: settled)
    }
    @discardableResult
    func newGame() -> Bool {
        cancelPending()
        do {
            if !recorder.history.isEmpty || recorder.result != .ongoing {
                let archive = sessionURL.deletingLastPathComponent().appendingPathComponent("Games", isDirectory: true)
                try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
                let name = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
                try recorder.pgn.write(to: archive.appendingPathComponent("\(name)-\(UUID().uuidString.prefix(6)).pgn"), atomically: true, encoding: .utf8)
                try onSaveToLibrary?(recorder.pgn, "Archived recording")
            }
            recorder.newGame()
            exportMessage = nil
            storageError = nil
            needsResumeSynchronization = false
            if !connected { _ = recorder.observe(codes: ChessState.initial.codes) }
            if recordingEnabled, connected, hasValidSnapshot, let codes = physicalCodes { _ = recorder.observe(codes: codes) }
            persist()
            return true
        } catch {
            storageError = "Could not archive the current game. Save PGN before starting another game: \(error.localizedDescription)"
            return false
        }
    }
    func updateMetadata(_ tags: [String: String]) throws {
        try recorder.updateMetadata(tags)
        persist()
        if autosaveFailed || savingBlocked { throw MetadataError(message: storageError ?? "Could not save game details.") }
        exportMessage = "Game details saved"
    }
    func updatePlayer(_ name: String, white: Bool) {
        if white { recorder.metadata.white = name } else { recorder.metadata.black = name }
        persist()
    }
    func finish(_ result: GameResult) {
        cancelPending()
        if recorder.finish(result: result, reason: result == .draw ? "Draw agreed" : "Result entered by player") { persist() }
    }
    func saveToLibrary() {
        do {
            guard let onSaveToLibrary else { return }
            try onSaveToLibrary(recorder.pgn, "Saved recording")
            exportMessage = "Game saved in the library"
        } catch { storageError = "Could not save to the game library: \(error.localizedDescription)" }
    }
    func copyPGN() {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(recorder.pgn, forType: .string)
        #elseif os(iOS)
        UIPasteboard.general.string = recorder.pgn
        #endif
        exportMessage = "PGN copied"
    }
    func savePGN() {
        #if os(macOS)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "pgn") ?? .plainText]
        panel.nameFieldStringValue = "HOS game.pgn"
        panel.title = "Save chess game"
        panel.canCreateDirectories = true
        // Snapshot like the iOS exporter: moves played while the panel is open
        // must not silently change the exported game.
        let snapshot = recorder.pgn
        panel.begin { [weak self] response in
            guard response == .OK, let self, let url = panel.url else { return }
            do {
                try snapshot.write(to: url, atomically: true, encoding: .utf8)
                self.exportMessage = "Saved \(url.lastPathComponent)"
                do { try self.onSaveToLibrary?(snapshot, url.lastPathComponent) }
                catch { self.storageError = "PGN exported, but could not add it to the library: \(error.localizedDescription)" }
            } catch { self.storageError = "Could not save PGN: \(error.localizedDescription)" }
        }
        #elseif os(iOS)
        exportRequest = PGNExportRequest(pgn: recorder.pgn, filename: "HOS game.pgn")
        #endif
    }
    /// Called by the iPad document exporter after the chosen destination is saved.
    func completePGNExport(_ result: Result<URL, Error>, request: PGNExportRequest) {
        if exportRequest?.id == request.id { exportRequest = nil }
        switch result {
        case .success(let url):
            exportMessage = "Saved \(url.lastPathComponent)"
            do { try onSaveToLibrary?(request.pgn, url.lastPathComponent) }
            catch { storageError = "PGN exported, but could not add it to the library: \(error.localizedDescription)" }
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError {
                storageError = "Could not save PGN: \(error.localizedDescription)"
            }
        }
    }
    private func persist() {
        guard !savingBlocked else { return }
        do {
            try FileManager.default.createDirectory(at: sessionURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(recorder.savedGame).write(to: sessionURL, options: .atomic)
            if autosaveFailed { storageError = nil; autosaveFailed = false }
        } catch {
            autosaveFailed = true
            storageError = "Automatic saving failed. Use Save PGN to keep this game: \(error.localizedDescription)"
        }
    }
}
