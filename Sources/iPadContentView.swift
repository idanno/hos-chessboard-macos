#if os(iOS)
import SwiftUI
import UIKit

struct iPadContentView: View {
    @ObservedObject var model: AppModel
    @AppStorage("boardFlipped") private var flipped = false
    @State private var recordingControls = false
    @State private var enteringMissingMoves = false
    @State private var confirmingNewGame = false
    @State private var showingConnection = false
    @State private var drawingArrows = false
    @State private var arrowColor: BoardArrowColor = .green
    @State private var arrows: [BoardArrow] = []
    @State private var arrowPreview: BoardArrow?
    private let paper = Color(red: 0.965, green: 0.96, blue: 0.935)

    private var isLive: Bool { model.mode == .display || model.mode == .analysis && model.analysisUsesLiveBoard }
    private var annotationsAllowed: Bool { model.mode != .display }
    private var connectionName: String { model.selectedBoardSource == .hos ? "HOS USB" : "ChessUp" }
    private var connectionIcon: String { model.selectedBoardSource == .hos ? "cable.connector" : "antenna.radiowaves.left.and.right" }
    private var connectionStatus: String {
        if model.connected { return "\(connectionName) connected" }
        return model.selectedBoardSource == .hos || model.bluetoothEnabled ? model.status : "On-screen play"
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
    private var arrowContext: String {
        "\(model.mode.rawValue)|\(model.analysisUsesLiveBoard)|\(model.study.selectedID?.uuidString ?? "")|\(model.study.cursor)|\(boardPosition?.placement ?? "")|\(model.connected)"
    }
    private var boardCaption: String {
        if drawingArrows { return "Drag between squares to draw an arrow" }
        switch model.mode {
        case .display: return model.connected ? "Live board" : "Tap or drag to play"
        case .analysis: return model.analysisUsesLiveBoard ? "Current recorded position" : "Position in memory"
        case .performance: return model.study.isRunning && !model.study.needsSynchronization ? "Live board" : "Position to set on your board"
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Mode", selection: Binding(get: { model.mode }, set: model.setMode)) {
                    ForEach(AppMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
                }
                .pickerStyle(.segmented).accessibilityIdentifier("app-mode")
                .padding(.horizontal, 20).padding(.vertical, 12)
                GeometryReader { geometry in
                    if geometry.size.width >= 900 && geometry.size.height >= 400 && geometry.size.width > geometry.size.height {
                        let boardSide = min(geometry.size.width - 410, geometry.size.height - 100)
                        HStack(alignment: .top, spacing: 24) {
                            boardColumn(side: max(280, boardSide))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            ScrollView {
                                gameColumn(scoresheetHeight: max(300, geometry.size.height - (model.mode == .analysis ? 340 : 16)))
                            }.frame(width: 350, height: geometry.size.height - 16)
                        }.padding(.horizontal, 20)
                    } else {
                        ScrollView {
                            VStack(spacing: 24) {
                                boardColumn(side: min(geometry.size.width - 32, 650))
                                gameColumn(scoresheetHeight: 440)
                                    .frame(maxWidth: 650)
                            }.padding(.horizontal, 16).padding(.bottom, 20)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                connectionBar
            }
            .background(paper)
            .foregroundStyle(boardInk)
            .navigationTitle("HOS Board")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { model.showingLibrary = true } label: { Label("Game library", systemImage: "books.vertical") }
                        .accessibilityIdentifier("game-library")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { confirmingNewGame = true } label: { Label("New game", systemImage: "plus") }
                        .accessibilityIdentifier("start-new-game")
                    Menu {
                        Button("Recording details", systemImage: "record.circle") { recordingControls = true }
                        Button("Import PGN", systemImage: "square.and.arrow.down") { model.openPGN() }
                            .disabled(model.library.importing)
                        Button("\(connectionName) connection", systemImage: connectionIcon) { showingConnection = true }
                    } label: { Label("Game actions", systemImage: "ellipsis.circle") }
                        .accessibilityIdentifier("game-actions")
                }
            }
            .sheet(isPresented: $model.showingLibrary) { LibraryPane(model: model, library: model.library) }
            .sheet(isPresented: $recordingControls) {
                ScrollView { GamePane(session: model.game).padding(24) }
                    .presentationDetents([.large])
            }
            .sheet(isPresented: $enteringMissingMoves) { ScrollView { MissingMovesEditor(session: model.game) } }
            .sheet(isPresented: $showingConnection) { connectionSheet }
            .confirmationDialog("Start a new game?", isPresented: $confirmingNewGame, titleVisibility: .visible) {
                Button("Archive and start new game") { model.startNewGame() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your current game will be saved before a new recording starts.")
            }
            .alert("HOS Board", isPresented: Binding(
                get: { model.error != nil && !showingConnection && !model.showingLibrary },
                set: { if !$0 { model.error = nil } })) {
                Button("OK", role: .cancel) { model.error = nil }
            } message: { Text(model.error ?? "") }
            .modifier(iPadLibraryFiles(model: model, active: !model.showingLibrary))
            .modifier(iPadRecordingFiles(session: model.game, active: !recordingControls && !model.showingLibrary))
            .onChange(of: arrowContext) { _ in arrows = []; arrowPreview = nil }
            .onChange(of: model.mode) { mode in if mode == .display { drawingArrows = false } }
            .onChange(of: flipped) { _ in arrowPreview = nil }
            .onOpenURL { url in
                guard url.isFileURL else { return }
                model.importPGN(from: url)
            }
        }
        .preferredColorScheme(.light)
    }

    private func boardColumn(side: CGFloat) -> some View {
        VStack(spacing: 10) {
            ChessBoardView(position: boardPosition, flipped: flipped,
                           highlights: model.mode == .performance ? Set(model.study.guidanceSquares) : [],
                           analysisLines: model.mode == .analysis ? model.engine.lines : [],
                           interactionState: drawingArrows ? nil : model.offlineState,
                           observationOnly: model.mode == .display, onMove: model.playOffline,
                           arrows: annotationsAllowed ? arrows : [], arrowPreview: annotationsAllowed ? arrowPreview : nil,
                           arrowsEnabled: annotationsAllowed,
                           emptyMessage: "Open a game from the library or import a PGN")
                .id("\(model.mode.rawValue)-\(model.analysisUsesLiveBoard)-\(model.study.selectedID?.uuidString ?? "")-\(model.connected)")
                .frame(width: side, height: side)
                .overlay {
                    if drawingArrows && annotationsAllowed {
                        Color.clear.contentShape(Rectangle())
                            .gesture(arrowGesture(side: side))
                            .accessibilityLabel("Arrow drawing surface")
                    }
                }
            HStack {
                Text(boardCaption).font(.caption).foregroundStyle(boardMuted)
                Spacer()
                if isLive {
                    Text("\(model.game.recorder.history.count) half-moves")
                        .font(.caption).foregroundStyle(boardMuted).accessibilityIdentifier("live-ply-count")
                }
            }
            HStack(spacing: 12) {
                Button {
                    if isLive { model.game.undo() } else { model.study.previous() }
                } label: { Label(isLive ? "Undo" : "Previous", systemImage: "arrow.uturn.backward") }
                    .disabled(isLive ? !model.game.recorder.canUndo : model.study.isAtStart)
                    .accessibilityIdentifier("undo")
                Button {
                    if isLive { model.game.redo() } else { model.study.next() }
                } label: { Label(isLive ? "Redo" : "Next", systemImage: "arrow.uturn.forward") }
                    .disabled(isLive ? !model.game.recorder.canRedo : model.study.isAtEnd)
                    .accessibilityIdentifier("redo")
                Spacer(minLength: 0)
                Button { flipped.toggle() } label: { Image(systemName: "arrow.triangle.2.circlepath").frame(minWidth: 24) }
                    .accessibilityLabel("Flip board").accessibilityIdentifier("flip-board")
                if annotationsAllowed {
                    Menu {
                        Button(drawingArrows ? "Move pieces" : "Draw arrows") { drawingArrows.toggle(); arrowPreview = nil }
                        Picker("Arrow color", selection: $arrowColor) {
                            Text("Green").tag(BoardArrowColor.green)
                            Text("Red").tag(BoardArrowColor.red)
                        }
                        Button("Clear arrows") { arrows = []; arrowPreview = nil }
                            .disabled(arrows.isEmpty && arrowPreview == nil)
                    } label: { Image(systemName: drawingArrows ? "pencil.tip.crop.circle.fill" : "pencil.tip.crop.circle").frame(minWidth: 24) }
                        .accessibilityLabel("Board annotations").accessibilityIdentifier("board-annotations")
                }
            }.buttonStyle(.bordered).controlSize(.regular)
        }.frame(width: side)
    }

    private func arrowGesture(side: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in arrowPreview = arrow(from: value.startLocation, to: value.location, side: side) }
            .onEnded { value in
                if let arrow = arrow(from: value.startLocation, to: value.location, side: side) {
                    if arrows.contains(arrow) { arrows.removeAll { $0 == arrow } }
                    else { arrows.append(arrow) }
                }
                arrowPreview = nil
            }
    }
    private func arrow(from start: CGPoint, to end: CGPoint, side: CGFloat) -> BoardArrow? {
        let cell = (side - 36) / 8
        let origin = CGPoint(x: BoardInput.rankLabelWidth, y: BoardInput.boardTopPadding)
        guard let from = BoardInput.square(at: start, origin: origin, cell: cell, flipped: flipped),
              let to = BoardInput.square(at: end, origin: origin, cell: cell, flipped: flipped), from != to else { return nil }
        return BoardArrow(from: from, to: to, color: arrowColor)
    }

    private func gameColumn(scoresheetHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.mode == .analysis {
                Picker("Analyze", selection: Binding(get: { model.analysisUsesLiveBoard }, set: model.setAnalysisLive)) {
                    Text(model.connected ? "Live board" : "On-screen game").tag(true)
                    Text("Loaded PGN").tag(false)
                }.pickerStyle(.segmented).accessibilityIdentifier("analysis-source")
                EnginePane(engine: model.engine).fixedSize(horizontal: false, vertical: true)
            }
            Group {
                if isLive { LivePGNPane(session: model.game) }
                else { StudyPane(model: model, study: model.study) }
            }.frame(height: scoresheetHeight)
            if model.mode == .analysis {
#if HOS_USB_DRIVER
                if model.supportsSquareLEDs {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("HOS board LEDs").font(.caption).foregroundStyle(boardMuted)
                        Picker("HOS board LEDs", selection: $model.analysisLEDChoice) {
                            Text("Off").tag(0)
                            Text("Best").tag(1)
                            Text("Second").tag(2)
                        }.pickerStyle(.segmented).accessibilityIdentifier("analysis-led-choice")
                    }
                }
#endif
                if model.analysisUsesLiveBoard && model.connected {
                    Text(model.game.statusText).font(.caption).foregroundStyle(boardMuted)
                    if model.selectedBoardSource == .chessUp && model.game.hasValidSnapshot && !model.game.matchesRecordedPosition {
                        HStack {
                            Button("Recover missed moves") { _ = model.game.recoverMissedMoves(); model.refreshAnalysis() }
                            Button("Enter moves…") { enteringMissingMoves = true }
                        }.disabled(!model.game.canRecoverMissedMoves).font(.callout)
                    }
                }
            }
        }
    }

    private var connectionBar: some View {
        HStack(spacing: 10) {
            Circle().fill(model.connected ? Color.green : boardMuted).frame(width: 8, height: 8)
            Text(connectionStatus)
                .font(.caption).lineLimit(2).accessibilityIdentifier("board-connection-status")
            Spacer()
            if model.library.importing { ProgressView().accessibilityLabel("Importing games") }
            Button { showingConnection = true } label: { Label(connectionName, systemImage: connectionIcon) }
                .font(.callout).accessibilityIdentifier(model.selectedBoardSource == .hos ? "hos-usb-connection" : "chessup-connection")
        }.padding(.horizontal, 20).padding(.vertical, 12)
            .background(.thinMaterial)
    }

    private var connectionSheet: some View {
        NavigationStack {
            Form {
#if HOS_USB_DRIVER
                Section("Board") {
                    Picker("Connection", selection: Binding(get: { model.selectedBoardSource }, set: model.selectBoardSource)) {
                        ForEach(BoardSource.availableSources) { source in Text(source.label).tag(source) }
                    }.accessibilityIdentifier("board-source")
                }
                if model.selectedBoardSource == .hos {
                    Section("HOS USB") {
                        Text(model.status).foregroundStyle(.secondary)
                            .accessibilityIdentifier("hos-usb-status")
                        Button("Reconnect") { model.reconnect() }.accessibilityIdentifier("reconnect")
                        Button("Enable USB driver in Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }.accessibilityIdentifier("hos-driver-settings")
                        if let error = model.error { Text(error).foregroundStyle(.orange) }
                    }
                    Section {
                        Text("Enable the HOS USB driver in Settings, then connect one HOS board directly to the iPad using a USB-C data adapter or hub. The app connects automatically when HOS USB is selected.")
                        Text("Set the physical pieces to the starting position for a new recording. Display keeps the LEDs off; Analysis and Performance can guide moves with the board's lights.")
                        Text("Keep HOS Board in the foreground while recording. The USB connection pauses when the app enters the background.")
                    }
                } else {
                    chessUpConnectionSections
                }
#else
                chessUpConnectionSections
#endif
                Section("iPad support") {
#if HOS_USB_DRIVER
                    Text("Play on screen, record games, review PGN files, and merge your library with Dropbox. Direct HOS USB requires an M-series iPad and an enabled driver. Import ChessBase databases on the Mac, then transfer their games with PGN or Dropbox.")
#else
                    Text("Play on screen, record games, review PGN files, and merge your library with Dropbox. HOS USB boards and ChessBase imports remain available in the Mac app.")
#endif
                }
            }
            .navigationTitle("Board connection").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingConnection = false } } }
        }.presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var chessUpConnectionSections: some View {
        Section("ChessUp Bluetooth") {
            Toggle("Connect to ChessUp", isOn: Binding(get: { model.bluetoothEnabled }, set: model.setBluetoothEnabled))
                .accessibilityIdentifier("bluetooth-enabled")
            Text(model.status).foregroundStyle(.secondary)
            if model.bluetoothEnabled {
                Button("Reconnect") { model.reconnect() }.accessibilityIdentifier("reconnect")
            }
            if let error = model.error { Text(error).foregroundStyle(.orange) }
        }
        Section {
            Text("Start a game on ChessUp itself, then connect here to record moves. Close any other app connected to the board first.")
            Text("ChessUp guidance appears on the iPad screen. The app does not control ChessUp’s lights or reset its game.")
            Text("ChessUp disconnects while this app is in the background. Return to the app before continuing play; missed moves may need recovery.")
        }
    }
}
#endif
