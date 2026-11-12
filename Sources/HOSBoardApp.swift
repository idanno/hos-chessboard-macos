import SwiftUI
#if os(macOS)
import AppKit
#endif
import Combine
import UniformTypeIdentifiers

// Use the property wrapper available on macOS 13, rather than the newer
// same-named State macro introduced by the build SDK.
typealias ViewState<Value> = SwiftUI.State<Value>

final class AppModel: ObservableObject {
    static let shared = AppModel()
    @Published private(set) var mode: AppMode = .display
    @Published var connected = false
    @Published var status = "Looking for your board…"
    @Published var position: BoardPosition?
    @Published var error: String?
    @Published var importMessage: String?
    let transport: BoardTransportCoordinator
    @Published private(set) var selectedBoardSource: BoardSource
    var supportsSquareLEDs: Bool { transport.supportsSquareLEDs }
    let game: GameSession
    let study = GameStudy()
    let engine = EngineAnalysis()
    let library: GameLibrary
    @MainActor lazy var dropboxAuth = DropboxAuth()
    @MainActor lazy var dropboxSync: DropboxSync = {
        let auth = dropboxAuth
        return DropboxSync(library: library, tokenProvider: { try await auth.validAccessToken() })
    }()
    @Published var showingLibrary = false
    @Published private(set) var analysisUsesLiveBoard = true
    @Published var analysisLEDChoice = 1 {
        didSet { updateLights() }
    }
    var analysisState: ChessState? {
        analysisUsesLiveBoard ? game.recorder.state : study.currentState
    }
    var offlineState: ChessState? {
        guard !connected else { return nil }
        if mode == .display || mode == .analysis && analysisUsesLiveBoard {
            return game.recorder.result == .ongoing ? game.recorder.state : nil
        }
        return study.currentState
    }
    func startNewGame() {
        guard game.newGame() else { error = game.storageError; return }
        study.pause()
        // Performance rehearses saved games; new play starts in Display.
        // Analysis keeps its mode and switches to the new live/on-screen game.
        if mode == .performance { setMode(.display) }
        setAnalysisLive(true)
        error = nil
        refreshAnalysis()
        writeDiagnostics()
    }

    @discardableResult
    func navigateWithArrow(forward: Bool) -> Bool {
        guard mode == .analysis || mode == .performance else { return false }
        if mode == .analysis && analysisUsesLiveBoard {
            if forward { if game.recorder.canRedo { game.redo() } }
            else { if game.recorder.canUndo { game.undo() } }
        } else {
            if forward { if !study.isAtEnd { study.next() } }
            else { if !study.isAtStart { study.previous() } }
        }
        return true
    }

    func playOffline(_ move: ChessMove) {
        guard !connected else { return }
        if mode == .display || mode == .analysis && analysisUsesLiveBoard { _ = game.playOffline(move) }
        else { _ = study.playOffline(move) }
        refreshAnalysis()
    }
    func setAnalysisLive(_ live: Bool) {
        analysisUsesLiveBoard = live
        game.setRecordingEnabled(mode == .display || (mode == .analysis && live))
        refreshAnalysis()
    }
    func refreshAnalysis() {
#if os(iOS)
        // Transport teardown publishes session changes asynchronously. Those
        // callbacks must not restart an engine after the scene backgrounds.
        guard !backgrounded else { return }
#endif
        guard mode == .analysis, let state = analysisState else { engine.analyze(state: nil); updateLights(); return }
        let start: String
        let moves: [String]
        if analysisUsesLiveBoard {
            start = game.recorder.initialFEN
            moves = game.recorder.history.map(\.uci)
        } else if let selected = study.selectedGame {
            start = selected.initialState.fen
            moves = selected.moves.prefix(study.cursor).map(\.uci)
        } else { return }
        if (analysisUsesLiveBoard && game.recorder.containsObservations) || (!analysisUsesLiveBoard && study.selectedGame?.tags["HOSPositions"] != nil) {
            engine.analyze(state: state)
            updateLights()
            return
        }
        engine.analyze(state: state, positionCommand: "position fen \(start) moves " + moves.joined(separator: " "))
        updateLights()
    }
    private var observations = Set<AnyCancellable>()
    private var started = false
#if os(macOS)
    private var importPanel: NSOpenPanel?
#else
    @Published var showingImporter = false
    @Published var exportDocument: PGNDocument?
    @Published var showingExporter = false
    @Published var exportFilename = "Saved game.pgn"
    @Published private(set) var bluetoothEnabled = false
    private var backgrounded = false
#endif
    private var activeLights: [Int] = []
    private var diagnosticPath: String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--diagnostics"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    init(game: GameSession = GameSession(), library: GameLibrary = GameLibrary()) {
        self.game = game
        self.library = library
#if os(macOS)
        let source = UserDefaults.standard.string(forKey: "selectedBoardSource")
            .flatMap(BoardSource.init(rawValue:)) ?? .hos
        selectedBoardSource = source
        transport = BoardTransportCoordinator(source: source) { source in
            switch source {
            case .hos: return HOSBoardTransport()
            case .chessUp: return ChessUpTransport()
            }
        }
#else
        let savedSource = UserDefaults.standard.string(forKey: "iPadSelectedBoardSource").flatMap(BoardSource.init(rawValue:))
        let source = savedSource.flatMap { BoardSource.availableSources.contains($0) ? $0 : nil } ?? .chessUp
        selectedBoardSource = source
        transport = BoardTransportCoordinator(source: source) { source in
#if HOS_USB_DRIVER
            if source == .hos { return HOSUSBTransport() }
#endif
            return ChessUpTransport()
        }
        bluetoothEnabled = !CommandLine.arguments.contains("--ui-testing") && UserDefaults.standard.bool(forKey: "iPadBluetoothEnabled")
        status = source == .hos ? "Looking for the HOS USB driver…" : "On-screen play · Connect ChessUp to record a board game."
#endif
        study.setSquareLEDsAvailable(transport.supportsSquareLEDs)
        game.setObservationOnly(true)
        game.onSaveToLibrary = { [weak self] pgn, source in
            guard let self else { return }
            do { try self.library.save(pgn: pgn, source: source) }
            catch { self.library.error = error.localizedDescription; throw error }
        }
        library.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.objectWillChange.send() }
        }.store(in: &observations)
        library.migrateArchives(at: game.archiveDirectory)
        transport.onConnection = { [weak self] connected, message in
            guard let self else { return }
            self.connected = connected
            self.game.setConnection(connected)
            self.study.setConnection(connected)
            self.study.setSquareLEDsAvailable(self.transport.supportsSquareLEDs)
            self.status = message
            self.activeLights = []
            self.position = nil
            self.writeDiagnostics()
        }
        transport.onError = { [weak self] message in
            self?.error = message
            self?.writeDiagnostics()
        }
        transport.onPosition = { [weak self] position in self?.receive(position) }
        transport.onInvalidReport = { [weak self] in self?.invalidateBoardSnapshot() }
        game.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.objectWillChange.send(); self?.writeDiagnostics(); self?.refreshAnalysis() }
        }.store(in: &observations)
        study.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.objectWillChange.send(); self?.writeDiagnostics(); self?.refreshAnalysis() }
        }.store(in: &observations)
        engine.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.objectWillChange.send(); self?.updateLights() }
        }.store(in: &observations)
    }
    func start() {
        guard !started else { return }
        started = true
#if os(iOS)
        guard selectedBoardSource == .hos || bluetoothEnabled else { return }
#endif
        transport.start()
    }
#if os(iOS)
    func setBluetoothEnabled(_ enabled: Bool) {
        bluetoothEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "iPadBluetoothEnabled")
        guard selectedBoardSource == .chessUp else { return }
        error = nil
        if enabled {
            started = true
            transport.start()
        } else {
            study.pause()
            transport.stop()
            status = "On-screen play · Connect ChessUp to record a board game."
        }
    }

    func suspend() {
        backgrounded = true
        study.pause()
        transport.stop()
        engine.stop()
        game.cancelPending()
        started = false
    }

    func resume() {
        backgrounded = false
        start()
        refreshAnalysis()
    }
#endif
    func setMode(_ value: AppMode) {
        guard value != mode else { return }
        // Cancel physical output before changing the visible mode.
        transport.clearLEDs()
        activeLights = []
        mode = value
        game.setObservationOnly(value == .display)
        game.setRecordingEnabled(value == .display || (value == .analysis && analysisUsesLiveBoard))
        study.setMode(value)
        if let position, connected {
            game.receive(position, settled: selectedBoardSource == .chessUp)
            study.observe(position)
        }
        refreshAnalysis()
        writeDiagnostics()
    }
    func receive(_ next: BoardPosition) {
        guard next != position || !game.hasValidSnapshot || !study.hasValidSnapshot else { return }
        // ChessUp reports completed game positions. Debouncing them like raw
        // HOS piece sensors can discard a whole move when the next arrives.
        game.receive(next, settled: selectedBoardSource == .chessUp)
        study.observe(next)
        position = next
        error = nil
        updateLights()
        writeDiagnostics()
    }
    private func invalidateBoardSnapshot() {
        // Do not replay a previously valid cached position on a mode change.
        position = nil
        game.invalidateSnapshot()
        study.invalidateSnapshot()
        updateLights()
        writeDiagnostics()
    }
    private func updateLights() {
        let allowed: [Int]
        if !connected || !transport.supportsSquareLEDs { allowed = [] }
        else if mode == .performance { allowed = study.guidanceSquares }
        else if mode == .analysis {
            allowed = AnalysisGuidance.squares(state: analysisState, physicalCodes: position?.codes,
                                               lines: engine.lines, rank: analysisLEDChoice)
        } else { allowed = [] }
        guard allowed != activeLights else { return }
        activeLights = allowed
        if allowed.isEmpty { transport.clearLEDs() }
        else { transport.flash(indices: allowed) }
        writeDiagnostics()
    }
    func reconnect() {
        error = nil
#if os(iOS)
        if selectedBoardSource == .chessUp && !bluetoothEnabled { setBluetoothEnabled(true); return }
#endif
        transport.reconnect()
    }
    func selectBoardSource(_ source: BoardSource) {
#if os(iOS)
        guard BoardSource.availableSources.contains(source) else { return }
#endif
        guard source != selectedBoardSource else { return }
        selectedBoardSource = source
#if os(iOS)
        UserDefaults.standard.set(source.rawValue, forKey: "iPadSelectedBoardSource")
#else
        UserDefaults.standard.set(source.rawValue, forKey: "selectedBoardSource")
#endif
        error = nil
#if os(iOS)
        // Stop before selecting so a disabled Bluetooth preference cannot briefly
        // start discovery while switching away from USB.
        transport.stop()
#endif
        transport.select(source)
#if os(iOS)
        if !backgrounded && (source == .hos || bluetoothEnabled) { transport.start() }
        else { status = "On-screen play · Connect ChessUp to record a board game." }
#endif
        study.setSquareLEDsAvailable(transport.supportsSquareLEDs)
        writeDiagnostics()
    }
    func openPGN(savedGames: Bool = false) {
#if os(iOS)
        guard !library.importing else { return }
        showingImporter = true
#else
        guard importPanel == nil, !library.importing else { return }
        let panel = NSOpenPanel()
        importPanel = panel
        panel.title = "Import games into your library"
        // PGN/CBH frequently lack registered UTTypes on macOS. Validate the
        // selected extension in GameImport instead of disabling valid files.
        panel.message = "Choose a PGN file or a classic ChessBase .cbh database."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if savedGames { panel.directoryURL = game.archiveDirectory }
        panel.begin { [weak self] response in
            guard let self else { return }
            self.importPanel = nil
            guard response == .OK, let url = panel.url else { return }
            self.library.importing = true
            self.library.error = nil
            self.library.message = "Reading \(url.lastPathComponent)…"
            let helper = Bundle.main.url(forAuxiliaryExecutable: "cbh-reader")
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                do {
                    let imported = try GameImport.read(url, helperURL: helper)
                    // Parsing and inserting both run off the main thread; the
                    // library applies its published state on the main thread.
                    try self.library.add(imported.games, source: url.lastPathComponent, originalPGN: imported.originalPGN)
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.library.importing = false
                        if let first = imported.games.first { self.study.load(first) }
                        self.setAnalysisLive(false)
                        let note = imported.note ?? "PGN annotations are retained in the original import; the board displays main lines."
                        self.importMessage = self.library.message
                        self.library.message = (self.library.message ?? "") + " " + note
                    }
                } catch {
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.library.importing = false
                        self.library.error = error.localizedDescription
                        self.library.message = nil
                        self.importMessage = error.localizedDescription
                    }
                }
            }
    }
#endif
    }
#if os(iOS)
    func importPGN(from url: URL) {
        guard !library.importing else { return }
        error = nil
        library.importing = true
        library.error = nil
        library.message = "Reading \(url.lastPathComponent)…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                let imported = try GameImport.read(url)
                try self.library.add(imported.games, source: url.lastPathComponent, originalPGN: imported.originalPGN)
                DispatchQueue.main.async {
                    self.library.importing = false
                    if let first = imported.games.first { self.study.load(first) }
                    self.setAnalysisLive(false)
                    self.setMode(.analysis)
                    self.showingLibrary = false
                    self.importMessage = self.library.message
                }
            } catch {
                DispatchQueue.main.async {
                    self.library.importing = false
                    self.library.error = error.localizedDescription
                    self.library.message = nil
                    self.importMessage = error.localizedDescription
                    self.error = error.localizedDescription
                }
            }
        }
    }
#endif
    func openLibraryGame(_ entry: LibraryEntry, mode: AppMode) {
        do {
            let parsed = try PGNGame.parse(library.pgn(id: entry.id))[0]
            let game = PGNGame(id: UUID(uuidString: entry.id) ?? UUID(), tags: parsed.tags,
                               initialState: parsed.initialState, moves: parsed.moves,
                               records: parsed.records, states: parsed.states, result: parsed.result)
            study.load(game)
            setAnalysisLive(false)
            setMode(mode)
            showingLibrary = false
        } catch { library.error = error.localizedDescription }
    }
    func saveStudyToLibrary() {
        guard let game = study.selectedGame else { return }
        do {
            try library.save(pgn: game.pgn, source: "Saved analysis")
            importMessage = library.message
        } catch {
            library.error = error.localizedDescription
            importMessage = error.localizedDescription
        }
    }
    func exportLibraryGame(_ entry: LibraryEntry, original: Bool = false) {
#if os(iOS)
        do {
            exportDocument = PGNDocument(pgn: try library.pgn(id: entry.id, originalImport: original))
            exportFilename = original ? "Original import.pgn" : "Saved game.pgn"
            showingExporter = true
        } catch { library.error = error.localizedDescription }
#else
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "pgn") ?? .plainText]
        panel.nameFieldStringValue = original ? "Original import.pgn" : "Saved game.pgn"
        panel.begin { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                try self.library.pgn(id: entry.id, originalImport: original).write(to: url, atomically: true, encoding: .utf8)
                self.library.message = "Exported \(url.lastPathComponent)"
            } catch { self.library.error = error.localizedDescription }
        }
#endif
    }
    func loadCurrentGame() {
        do {
            try study.importPGN(game.recorder.pgn)
            setAnalysisLive(false)
            importMessage = "A copy of the current recording is loaded for review."
        } catch { importMessage = error.localizedDescription }
    }
    func writeDiagnostics() {
        guard let path = diagnosticPath else { return }
        let state: [String: Any] = ["connected": connected, "status": status, "mode": mode.rawValue,
            "board_source": selectedBoardSource.rawValue, "supports_square_leds": supportsSquareLEDs,
            "placement": position?.placement ?? "", "white_count": position?.whiteCount ?? 0,
            "black_count": position?.blackCount ?? 0, "error": error ?? "",
            "updated": ISO8601DateFormatter().string(from: Date()), "game_fen": game.recorder.state.fen,
            "pgn": game.recorder.pgn, "game_status": game.statusText, "ply_count": game.recorder.history.count,
            "loaded_games": study.games.count, "study_cursor": study.cursor,
            "study_fen": study.currentState?.fen ?? "", "study_status": study.statusText,
            "guidance_squares": activeLights]
        if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }
}

let boardInk = Color(red: 0.15, green: 0.19, blue: 0.18)
let boardMuted = Color(red: 0.43, green: 0.47, blue: 0.44)
private let paper = Color(red: 0.965, green: 0.96, blue: 0.935)

#if os(macOS)
struct ContentView: View {
    @ObservedObject var model: AppModel
    @AppStorage("boardFlipped") private var flipped = false
    @ViewState private var recordingControls = false
    @ViewState private var enteringMissingMoves = false
    @ViewState private var boardArrows: [BoardArrow] = []
    @ViewState private var arrowPreview: BoardArrow?
    @ViewState private var arrowResetToken = 0

    private var arrowsEnabled: Bool { model.mode == .analysis || model.mode == .performance }
    private var arrowContext: String {
        let live = model.mode == .analysis && model.analysisUsesLiveBoard
        let position = live ? model.game.recorder.state.fen : model.study.currentState?.fen ?? ""
        return "\(model.mode.rawValue)|\(live)|\(model.study.selectedID?.uuidString ?? "")|\(live ? 0 : model.study.cursor)|\(position)|\(model.connected)"
    }
    private func clearArrows() {
        boardArrows = []
        arrowPreview = nil
        arrowResetToken += 1
    }

    private var boardPosition: BoardPosition? {
        if model.mode == .display, !model.connected || !model.game.recorder.isArmed {
            return BoardPosition(codes: model.game.recorder.state.codes)
        }
        if model.mode == .analysis { return model.analysisState.map { BoardPosition(codes: $0.codes) } }
        if model.mode == .performance, model.study.needsSynchronization || !model.study.isRunning {
            return model.study.currentState.map { BoardPosition(codes: $0.codes) }
        }
        return model.position
    }
    private var boardCaption: String {
        switch model.mode {
        case .display: return model.connected ? (model.game.recorder.isArmed ? "Live board" : "Set up the starting position") : "Tap or drag to play"
        case .analysis: return model.analysisUsesLiveBoard ? "Live recorded position" : "Position in memory"
        case .performance:
            return model.study.needsSynchronization || !model.study.isRunning ? "Position to set on your board" : "Live board"
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.selectedBoardSource == .hos ? "HOS / SENSORY BOARD" : "CHESSUP / BLUETOOTH BOARD")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(2).foregroundStyle(boardMuted)
                    Text(model.mode == .display ? "The game, on display." : model.mode == .analysis ? "Explore a game." : "Bring a game to the board.")
                        .font(.system(size: 27, weight: .semibold, design: .serif)).foregroundStyle(boardInk)
                }
                Spacer()
                Picker("Mode", selection: Binding(get: { model.mode }, set: model.setMode)) {
                    Text("Display").tag(AppMode.display)
                    Text("Analysis").tag(AppMode.analysis)
                    Text("Performance").tag(AppMode.performance)
                }.pickerStyle(.segmented).frame(width: 320).accessibilityIdentifier("app-mode")
            }.padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 22)
            HStack(alignment: .top, spacing: 26) {
                VStack(spacing: 12) {
                    GeometryReader { geometry in
                        let side = min(geometry.size.width, geometry.size.height, 760)
                        ChessBoardView(position: boardPosition, flipped: flipped,
                                       highlights: model.mode == .performance ? Set(model.study.guidanceSquares) : [],
                                       analysisLines: model.mode == .analysis ? model.engine.lines : [],
                                       interactionState: model.offlineState, observationOnly: model.mode == .display, onMove: model.playOffline,
                                       arrows: arrowsEnabled ? boardArrows : [], arrowPreview: arrowsEnabled ? arrowPreview : nil,
                                       arrowsEnabled: arrowsEnabled, arrowContext: arrowContext, arrowResetToken: arrowResetToken,
                                       onArrowPreview: { arrowPreview = $0 },
                                       onArrowCommit: { arrow in
                                           arrowPreview = nil
                                           if let arrow, !boardArrows.contains(arrow) { boardArrows.append(arrow) }
                                       },
                                       emptyMessage: model.mode == .display ? "Your board will appear here" : "Load a game to begin")
                            .id("\(model.mode.rawValue)-\(model.analysisUsesLiveBoard)-\(model.study.selectedID?.uuidString ?? "")-\(model.connected)")
                            .frame(width: side, height: side)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                    HStack {
                        Text(boardCaption).font(.system(size: 12)).foregroundStyle(boardMuted)
                            .lineLimit(1).help(boardCaption)
                        Spacer()
                        if arrowsEnabled {
                            Button("Clear arrows", action: clearArrows)
                                .disabled(boardArrows.isEmpty && arrowPreview == nil)
                                .help("Right-drag to draw green arrows. Hold Shift while right-dragging for red. Arrows clear after a move.")
                                .accessibilityIdentifier("clear-arrows")
                        }
                        Button {
                            if model.mode == .display || model.analysisUsesLiveBoard && model.mode == .analysis { model.game.undo() } else { model.study.previous() }
                        } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                            .disabled((model.mode == .display || model.mode == .analysis && model.analysisUsesLiveBoard) ? !model.game.recorder.canUndo : model.study.isAtStart)
                            .help((model.mode == .display || model.mode == .analysis && model.analysisUsesLiveBoard) ? model.game.recorder.undoDescription : "Go back one move. Performance guidance pauses.")
                            .accessibilityIdentifier("undo")
                        Button {
                            if model.mode == .display || model.analysisUsesLiveBoard && model.mode == .analysis { model.game.redo() } else { model.study.next() }
                        } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                            .disabled((model.mode == .display || model.mode == .analysis && model.analysisUsesLiveBoard) ? !model.game.recorder.canRedo : model.study.isAtEnd)
                            .help((model.mode == .display || model.mode == .analysis && model.analysisUsesLiveBoard) ? "Restore the last undone entry, then match the physical pieces." : "Go forward one move. Performance guidance pauses.")
                            .accessibilityIdentifier("redo")
                        Button { flipped.toggle() } label: { Label("Flip board", systemImage: "arrow.triangle.2.circlepath") }
                            .buttonStyle(.plain).font(.system(size: 12)).accessibilityIdentifier("flip-board")
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(alignment: .leading, spacing: 10) {
                    if model.mode == .analysis {
                        Picker("Analyze", selection: Binding(get: { model.analysisUsesLiveBoard }, set: model.setAnalysisLive)) {
                            Text(model.connected ? "Live board" : "On-screen game").tag(true)
                            Text("Loaded PGN").tag(false)
                        }.pickerStyle(.segmented).controlSize(.small).accessibilityIdentifier("analysis-source")
                    }
                    if model.mode == .display || model.mode == .analysis && model.analysisUsesLiveBoard {
                        LivePGNPane(session: model.game)
                    } else {
                        StudyPane(model: model, study: model.study)
                    }
                    if model.mode == .analysis {
                        VStack(spacing: 6) {
                            EnginePane(engine: model.engine)
                            if model.analysisUsesLiveBoard, model.connected {
                                Text(model.game.statusText).font(.system(size: 10)).foregroundStyle(boardMuted)
                                    .fixedSize(horizontal: false, vertical: true).help(model.game.statusText)
                                if model.selectedBoardSource == .chessUp,
                                   model.game.hasValidSnapshot, !model.game.matchesRecordedPosition {
                                    HStack {
                                        Button("Recover missed moves") {
                                            _ = model.game.recoverMissedMoves()
                                            model.refreshAnalysis()
                                        }
                                        .help("Recover one or two legal moves only when they uniquely match the current board. Your recording is preserved if the moves are ambiguous.")
                                        .accessibilityIdentifier("recover-missed-moves")
                                        Button("Enter missing moves…") { enteringMissingMoves = true }
                                            .accessibilityIdentifier("enter-missing-moves")
                                    }.controlSize(.small).disabled(!model.game.canRecoverMissedMoves)
                                }
                            }
                            HStack {
                                Picker("Board LEDs", selection: $model.analysisLEDChoice) {
                                    Text("Off").tag(0)
                                    Text("Best").tag(1)
                                    Text("Second").tag(2)
                                }.controlSize(.mini).accessibilityIdentifier("analysis-led-choice")
                                    .disabled(!model.supportsSquareLEDs)
                                    .help(model.supportsSquareLEDs ? "Choose the move to show on the board." : "ChessUp LED control is not available. Move highlights appear on screen.")
                                if model.analysisUsesLiveBoard {
                                    Button("Import…") { model.openPGN() }.disabled(model.library.importing).controlSize(.mini)
                                }
                            }.font(.system(size: 10))
                        }.fixedSize(horizontal: false, vertical: true)
                    }
                }.frame(width: 410).frame(maxHeight: .infinity)

            }.padding(.horizontal, 28)
            if model.selectedBoardSource == .chessUp {
                VStack(alignment: .leading, spacing: 3) {
                    if !model.connected {
                        Text(model.status).accessibilityIdentifier("board-connection-status")
                    }
                    Text("Start a game on ChessUp itself to send moves. The app follows that game; guidance appears on screen.")
                }.font(.system(size: 11)).foregroundStyle(boardMuted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 28).padding(.top, 10)
            }
            HStack(spacing: 10) {
                Picker("Board", selection: Binding(get: { model.selectedBoardSource }, set: model.selectBoardSource)) {
                    ForEach(BoardSource.allCases) { source in Text(source.label).tag(source) }
                }.labelsHidden().frame(width: 168).accessibilityIdentifier("board-source")
                Circle().fill(model.connected ? Color.green : Color.orange).frame(width: 7, height: 7)
                Text(model.connected ? "Connected" : "On-screen play").font(.system(size: 11))
                    .help(model.status)
                if let error = model.error { Text(error).font(.system(size: 11)).foregroundStyle(.orange).lineLimit(2) }
                Spacer()
                if model.mode == .display || model.mode == .analysis && model.analysisUsesLiveBoard {
                    Text(model.mode == .display ? (model.supportsSquareLEDs ? "Display only · LEDs off" : "Display only") : "Live analysis")
                        .font(.system(size: 11)).foregroundStyle(boardMuted)
                    Button("Recording…") { recordingControls = true }.accessibilityIdentifier("recording-controls")
                }
                Button("New game") { model.startNewGame() }.accessibilityIdentifier("start-new-game")
                Button("Game library…") { model.showingLibrary = true }.accessibilityIdentifier("game-library")
                Button { model.reconnect() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Reconnect to the board").accessibilityLabel("Reconnect").accessibilityIdentifier("reconnect")
            }.controlSize(.small).foregroundStyle(boardInk).padding(.horizontal, 28).padding(.vertical, 18)
        }
        .frame(minWidth: 960, minHeight: 700).background(paper).preferredColorScheme(.light)
        .onAppear { model.start() }
        .onChange(of: arrowContext) { _ in clearArrows() }
        .onChange(of: flipped) { _ in arrowPreview = nil; arrowResetToken += 1 }
        .background(MoveNavigationKeys { model.navigateWithArrow(forward: $0) }.frame(width: 0, height: 0))
        .sheet(isPresented: $model.showingLibrary) { LibraryPane(model: model, library: model.library) }
        .sheet(isPresented: $recordingControls) { GamePane(session: model.game).frame(width: 460).padding(24) }
        .sheet(isPresented: $enteringMissingMoves) { MissingMovesEditor(session: model.game) }
    }
}

#endif

struct ChessBoardView: View {
    let position: BoardPosition?
    let flipped: Bool
    var highlights: Set<Int> = []
    var analysisLines: [EngineLine] = []
    var interactionState: ChessState? = nil
    var observationOnly = false
    var onMove: (ChessMove) -> Void = { _ in }
    var arrows: [BoardArrow] = []
    var arrowPreview: BoardArrow?
    var arrowsEnabled = false
    var arrowContext = ""
    var arrowResetToken = 0
    var onArrowPreview: (BoardArrow?) -> Void = { _ in }
    var onArrowCommit: (BoardArrow?) -> Void = { _ in }
    var emptyMessage = "Load a game to begin"
    @ViewState private var selectedSquare: Int?
    @ViewState private var draggedSquare: Int?
    @ViewState private var dragLocation = CGPoint.zero
    @ViewState private var promotionMoves: [ChessMove] = []
    @ViewState private var showPromotion = false

    private var legalMoves: [ChessMove] { interactionState?.legalMoves ?? [] }
    /// Destination squares for the selection; computed once per body evaluation
    /// and passed down, instead of regenerating legal moves for every square.
    private var destinationSquares: Set<Int> {
        guard !observationOnly, let selectedSquare else { return [] }
        return Set(legalMoves.filter { $0.from == selectedSquare }.map(\.to))
    }
    private func clearSelection() {
        selectedSquare = nil
        draggedSquare = nil
        promotionMoves = []
        showPromotion = false
    }
    private func attemptMove(from: Int, to: Int) {
        if observationOnly {
            guard from != to, interactionState?.codes[from] != 0 else { clearSelection(); return }
            onMove(ChessMove(from: from, to: to))
            clearSelection()
            return
        }
        let choices = legalMoves.filter { $0.from == from && $0.to == to }
        guard !choices.isEmpty else { return }
        if choices.count > 1 {
            promotionMoves = choices
            showPromotion = true
        } else {
            onMove(choices[0])
            clearSelection()
        }
    }
    private func tap(_ square: Int, destinations: Set<Int>) {
        guard interactionState != nil else { return }
        if let selectedSquare, observationOnly || destinations.contains(square) {
            attemptMove(from: selectedSquare, to: square)
        } else {
            selectedSquare = selectedSquare == square ? nil :
                ((observationOnly ? interactionState!.codes[square] != 0 : legalMoves.contains { $0.from == square }) ? square : nil)
        }
    }
    private func drag(_ index: Int, cell: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("chessboard"))
            .onChanged { value in
                // Once accepted, dragging only changes the pointer location.
                // Position changes clear the drag, and dropping validates again.
                if draggedSquare != index {
                    guard let interactionState, observationOnly ? interactionState.codes[index] != 0 : legalMoves.contains(where: { $0.from == index }) else { return }
                }
                selectedSquare = index
                draggedSquare = index
                dragLocation = value.location
            }
            .onEnded { value in
                guard draggedSquare == index else { return }
                draggedSquare = nil
                guard let destination = BoardInput.square(at: value.location, origin: CGPoint(x: BoardInput.rankLabelWidth, y: BoardInput.boardTopPadding), cell: cell, flipped: flipped) else { return }
                attemptMove(from: index, to: destination)
            }
    }
    var body: some View {
        GeometryReader { geometry in
            let cell = (geometry.size.width - 36) / 8
            let destinations = destinationSquares
            VStack(spacing: 0) {
                ForEach(0..<8, id: \.self) { screenRow in
                    let rank = flipped ? screenRow : 7 - screenRow
                    HStack(spacing: 0) {
                        Text(String(rank + 1)).font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(boardMuted).frame(width: BoardInput.rankLabelWidth, height: cell)
                        ForEach(0..<8, id: \.self) { screenFile in
                            let file = flipped ? 7 - screenFile : screenFile
                            square(index: rank * 8 + file, rank: rank, file: file, size: cell, destinations: destinations)
                        }
                    }
                }
                HStack(spacing: 0) {
                    Color.clear.frame(width: BoardInput.rankLabelWidth, height: 22)
                    ForEach(0..<8, id: \.self) { screenFile in
                        let file = flipped ? 7 - screenFile : screenFile
                        Text(String(Array("abcdefgh")[file])).font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(boardMuted).frame(width: cell, height: 22)
                    }
                }
            }.padding(.top, BoardInput.boardTopPadding)
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .overlay(alignment: .topLeading) {
                if let draggedSquare, let piece = position?[draggedSquare] {
                    Text(piece.symbol).font(.custom("Apple Symbols", size: cell * 0.84))
                        .foregroundStyle(piece.isWhite ? Color.white : boardInk)
                        .shadow(color: .black.opacity(0.6), radius: 2)
                        .position(dragLocation).allowsHitTesting(false)
                }
            }
            .overlay {
                if position == nil {
                    Text(emptyMessage).font(.system(size: 15, weight: .medium)).foregroundStyle(boardInk)
                        .padding(23).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .overlay(alignment: .topLeading) {
                if arrowsEnabled {
                    let visibleArrows = arrows.filter { $0 != arrowPreview } + (arrowPreview.map { [$0] } ?? [])
                    ZStack(alignment: .topLeading) {
                        ForEach(visibleArrows) { arrow in
                            Path { path in
                                let points = arrow.polygon(cell: cell, flipped: flipped)
                                guard let first = points.first else { return }
                                path.move(to: first)
                                for point in points.dropFirst() { path.addLine(to: point) }
                                path.closeSubpath()
                            }
                            .fill((arrow.color == .green ? Color(red: 0.04, green: 0.78, blue: 0.22) : Color(red: 0.96, green: 0.12, blue: 0.12)).opacity(0.48))
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .background {
#if os(macOS)
                // Use the full geometry, including rank/file labels, for the
                // same coordinate space as piece dragging and arrow rendering.
                BoardArrowInput(cell: cell, flipped: flipped,
                                enabled: arrowsEnabled && position != nil,
                                contextID: arrowContext, resetToken: arrowResetToken,
                                preview: onArrowPreview, commit: onArrowCommit)
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
#endif
            }
        }
        .coordinateSpace(name: "chessboard")
        .onChange(of: interactionState?.fen) { _ in clearSelection() }
        .onChange(of: flipped) { _ in clearSelection() }
        .confirmationDialog("Promote pawn to", isPresented: $showPromotion, titleVisibility: .visible) {
            ForEach(promotionMoves, id: \.uci) { move in
                Button(move.promotion?.rawValue.capitalized ?? "Queen") {
                    if legalMoves.contains(move) { onMove(move) }
                    clearSelection()
                }
            }
            Button("Cancel", role: .cancel) { clearSelection() }
        }
    }
    private func square(index: Int, rank: Int, file: Int, size: CGFloat, destinations: Set<Int>) -> some View {
        let piece = position?[index]
        let isDark = (rank + file) % 2 == 0
        return ZStack {
            (isDark ? Color(red: 0.40, green: 0.49, blue: 0.40) : Color(red: 0.89, green: 0.89, blue: 0.79))
            if let piece, draggedSquare != index {
                ZStack {
                    if piece.isWhite {
                        ForEach(0..<4, id: \.self) { n in
                            Text(piece.symbol).foregroundStyle(Color.black.opacity(0.85))
                                .offset(x: [CGFloat(-0.8),0.8,0,0][n], y: [CGFloat(0),0,-0.8,0.8][n])
                        }
                    }
                    Text(piece.symbol).foregroundStyle(piece.isWhite ? Color(red: 1, green: 0.99, blue: 0.92) : Color(red: 0.12, green: 0.16, blue: 0.14))
                }.font(.custom("Apple Symbols", size: size * 0.84))
                    .shadow(color: .black.opacity(0.15), radius: 1, x: 0, y: 2).accessibilityHidden(true)
            }
            ForEach(analysisLines) { line in
                if let move = line.moves.first, move.from == index || move.to == index {
                    Rectangle().strokeBorder(line.rank == 1 ? Color.green : Color.red, lineWidth: 4)
                        .padding(line.rank == 1 ? 2 : 7)
                    VStack {
                        HStack {
                            if line.rank == 2 { Spacer() }
                            Text("\(line.rank)").font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white).padding(3)
                                .background(line.rank == 1 ? Color.green : Color.red, in: Circle())
                            if line.rank == 1 { Spacer() }
                        }
                        Spacer()
                    }.padding(3)
                }
            }
            if selectedSquare == index {
                Rectangle().strokeBorder(Color.yellow.opacity(0.85), lineWidth: 3)
            }
            if destinations.contains(index) {
                Circle().fill(Color.gray.opacity(0.55)).frame(width: size * 0.29, height: size * 0.29)
                    .allowsHitTesting(false)
            }
            if highlights.contains(index) { Rectangle().strokeBorder(Color.orange.opacity(0.9), lineWidth: 3) }
        }.frame(width: size, height: size)
            .contentShape(Rectangle())
            .onTapGesture { tap(index, destinations: destinations) }
            .simultaneousGesture(drag(index, cell: size), including: interactionState == nil ? .none : .all)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(BoardPosition.squareName(index)), \(piece?.name ?? "empty")")
            .accessibilityIdentifier("square-\(BoardPosition.squareName(index))")
            .accessibilityValue(destinations.contains(index) ? "Legal destination" : selectedSquare == index ? "Selected" : "")
            .accessibilityAction { tap(index, destinations: destinations) }
    }
}

#if os(macOS)
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppModel.shared.engine.stop()
        AppModel.shared.transport.stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

@main
struct HOSBoardApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        Window("HOS Board", id: "main") { ContentView(model: AppModel.shared) }
            .defaultSize(width: 1120, height: 780).windowResizability(.contentMinSize)
            .commands {
                CommandGroup(replacing: .newItem) {
                    Button("New Game") {
                        guard NSApp.keyWindow?.attachedSheet == nil, NSApp.keyWindow?.sheetParent == nil,
                              !(NSApp.keyWindow is NSPanel), NSApp.modalWindow == nil else { return }
                        AppModel.shared.startNewGame()
                    }
                        .keyboardShortcut("n", modifiers: .command)
                        .disabled(NSApp.keyWindow?.attachedSheet != nil || NSApp.modalWindow != nil)
                }
            }
    }
}
#endif
