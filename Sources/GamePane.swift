import SwiftUI

/// Recording controls are deliberately separate from the player-facing display.
/// No check, legal-move, draw-claim, or correction advice is shown here.
struct GamePane: View {
    @ObservedObject var session: GameSession
    @Environment(\.dismiss) private var dismiss
    @ViewState private var showNewGame = false
    @ViewState private var editMetadata = false
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Game recording").font(.system(size: 24, weight: .semibold, design: .serif))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("Display and live Analysis record your game. Loaded PGN review and Performance pause this recording.")
                .font(.system(size: 12)).foregroundStyle(boardMuted)
            HStack(spacing: 16) {
                playerField("White", white: true)
                playerField("Black", white: false)
            }
            Button("Edit game details…") { editMetadata = true }.accessibilityIdentifier("recording-edit-metadata")
            Text("\(session.recorder.history.count) half-moves recorded").font(.system(size: 12))
            HStack {
                Button("Copy PGN") { session.copyPGN() }.accessibilityIdentifier("copy-pgn")
                Button("Save to library") { session.saveToLibrary() }.accessibilityIdentifier("save-library")
                Spacer()
                Button("New game…") { showNewGame = true }.accessibilityIdentifier("new-game")
            }
            HStack {
                Button("Undo") { session.undo() }.disabled(!session.recorder.canUndo)
                    .help(session.recorder.undoDescription).accessibilityIdentifier("recording-undo")
                Button("Redo") { session.redo() }.disabled(!session.recorder.canRedo)
                    .help("Restore the last undone entry, then match the physical pieces.")
                    .accessibilityIdentifier("recording-redo")
                Spacer()
                Menu("Enter result") {
                    Button("White wins · 1–0") { session.finish(.whiteWins) }
                    Button("Black wins · 0–1") { session.finish(.blackWins) }
                    Button("Draw · ½–½") { session.finish(.draw) }
                }.fixedSize().disabled(!session.recorder.isArmed || session.recorder.result != .ongoing)
            }
            Button("Record completed move") { session.confirmMove() }
                .disabled(!session.canConfirm)
                .help("Confirm a completed move that is waiting for manual recording.")
            Text("After review, restore the recorded position before continuing, or start a new game. Copies of recordings can be opened in Analysis.")
                .font(.system(size: 11)).foregroundStyle(boardMuted)
            if let message = session.exportMessage { Text(message).font(.system(size: 11)).foregroundStyle(boardMuted) }
            if let error = session.storageError { Text(error).font(.system(size: 11)).foregroundStyle(.orange) }
        }.foregroundStyle(boardInk)
            #if os(iOS)
            .modifier(iPadRecordingFiles(session: session))
            #endif
            .sheet(isPresented: $editMetadata) {
                MetadataEditor(title: "Recording details", tags: session.recorder.metadata.tags(result: session.recorder.result), save: session.updateMetadata)
            }
            .confirmationDialog("Start a new game?", isPresented: $showNewGame, titleVisibility: .visible) {
                Button("Archive and start new game") { session.newGame() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("The current recording will be saved to the local PGN archive. Set up the standard starting position for the next game.") }
    }
    private func playerField(_ label: String, white: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 11)).foregroundStyle(boardMuted)
            TextField(label, text: Binding(
                get: { white ? session.recorder.metadata.white : session.recorder.metadata.black },
                set: { session.updatePlayer($0, white: white) }))
                .textFieldStyle(.roundedBorder).accessibilityIdentifier(white ? "white-player" : "black-player")
        }
    }
}

/// Explicit repair when the board position alone cannot establish move order.
struct MissingMovesEditor: View {
    @ObservedObject var session: GameSession
    @Environment(\.dismiss) private var dismiss
    @ViewState private var moves = ""
    @ViewState private var message: String?

    private func recover() {
        if session.recoverMissingMoves(moves) { dismiss() }
        else { message = session.exportMessage }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Restore missing moves").font(.system(size: 24, weight: .semibold, design: .serif))
            if let last = session.recorder.history.last {
                Text("Continue after \(last.moveNumber)\(last.isWhite ? "." : "…") \(last.san)")
                    .font(.system(size: 13, weight: .semibold))
            }
            Text("Enter the missing moves in the order they were played. They will be added only if every move is legal and the final position matches your connected board.")
                .font(.system(size: 12)).foregroundStyle(boardMuted)
            TextField("Example: Nf3 Nf6 c3 e6", text: $moves)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("missing-moves-text")
                .onSubmit(recover)
            if let message { Text(message).font(.system(size: 12)).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add moves", action: recover).keyboardShortcut(.defaultAction)
                    .disabled(moves.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !session.canRecoverMissedMoves)
                    .accessibilityIdentifier("add-missing-moves")
            }
        }.padding(24)
        #if os(macOS)
        .frame(width: 440)
        #else
        .frame(maxWidth: .infinity)
        #endif
        .foregroundStyle(boardInk)
    }
}

/// Reads the same recorder used for autosave and export, including undo/redo.
struct LivePGNPane: View {
    @ObservedObject var session: GameSession

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            GameInfoHeader(tags: session.recorder.metadata.tags(result: session.recorder.result))
            Scoresheet(records: session.recorder.history, result: session.recorder.result.rawValue,
                       selectedPly: nil, live: true, hideRuleMarkers: session.recorder.observationOnly, select: nil)
            HStack {
                Button("Copy PGN") { session.copyPGN() }.accessibilityIdentifier("live-copy-pgn")
                Button("Save to library") { session.saveToLibrary() }.accessibilityIdentifier("live-save-library")
                Button("Export…") { session.savePGN() }.accessibilityIdentifier("live-save-pgn")
            }
            if let message = session.exportMessage {
                Text(message).font(.system(size: 11)).foregroundStyle(boardMuted)
            }
            if let error = session.storageError {
                Text(error).font(.system(size: 11)).foregroundStyle(.orange)
            }
        }.foregroundStyle(boardInk)
    }
}

struct StudyPane: View {
    @ObservedObject var model: AppModel
    @ObservedObject var study: GameStudy
    private var performance: Bool { model.mode == .performance }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Button("Import games…") { model.openPGN() }.disabled(model.library.importing).accessibilityIdentifier("load-pgn")
                Menu {
                    Button("Current recording") { model.loadCurrentGame() }
                    Button("Game library…") { model.showingLibrary = true }
                    Button("Save this analysis") { model.saveStudyToLibrary() }.disabled(study.selectedGame == nil)
                } label: { Text("Open") }.fixedSize()
                Spacer()
            }
            if !study.games.isEmpty {
                Picker("Game", selection: Binding(get: { study.selectedID }, set: { if let id = $0 { study.select(id) } })) {
                    ForEach(study.games) { game in Text(game.title).tag(Optional(game.id)) }
                }.labelsHidden().accessibilityIdentifier("memory-game")
            }
            if let game = study.selectedGame {
                GameInfoHeader(tags: game.tags)
                if performance {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(study.statusText).font(.system(size: 10)).foregroundStyle(boardMuted)
                            .lineLimit(2).help(study.statusText).accessibilityIdentifier("study-status")
                        HStack {
                            if let next = study.nextRecord {
                                Text("Next: \(next.moveNumber)\(next.isWhite ? "." : "…") \(next.san)")
                                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                                    .help(moveInstruction(game.moves[study.cursor], state: game.states[study.cursor]))
                                    .accessibilityIdentifier("next-recorded-move")
                            }
                            Spacer()
                            Button(study.isRunning ? "Pause guidance" : "Start guidance") {
                                if study.isRunning { study.pause() } else { study.resume() }
                            }.disabled(!study.connected || study.isAtEnd).controlSize(.small)
                                .accessibilityIdentifier("toggle-guidance")
                        }
                    }.padding(9).background(boardInk.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                }
                HStack(spacing: 14) {
                    navButton("backward.end.fill", label: "First position", disabled: study.isAtStart, action: study.start)
                    navButton("chevron.left", label: "Previous move", disabled: study.isAtStart, action: study.previous)
                    Spacer(minLength: 0)
                    Text("\(study.cursor) / \(game.moves.count)").font(.system(size: 12, design: .monospaced)).foregroundStyle(boardMuted)
                    Spacer(minLength: 0)
                    navButton("chevron.right", label: "Next move", disabled: study.isAtEnd, action: study.next)
                    navButton("forward.end.fill", label: "Last position", disabled: study.isAtEnd, action: study.end)
                }.buttonStyle(.bordered).controlSize(.small)
                Scoresheet(records: game.records, result: game.result.rawValue,
                           selectedPly: study.cursor, live: false, select: study.seek)
                    .id(game.id)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(performance ? "Play through a saved game." : "A closer look at every move.")
                        .font(.system(size: 21, weight: .medium, design: .serif))
                    Text("Load a PGN file, open a saved game, or take a copy of the current recording. Multiple games in one PGN are listed here.")
                        .font(.system(size: 13)).foregroundStyle(boardMuted)
                }.padding(.vertical, 28)
                Spacer()
            }
            if let message = model.importMessage {
                ScrollView { Text(message).font(.system(size: 11)).foregroundStyle(boardMuted).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 52).accessibilityIdentifier("import-message")
            }
        }.foregroundStyle(boardInk)
    }
    private func navButton(_ icon: String, label: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon) }.disabled(disabled).help(label)
            .accessibilityLabel(label).accessibilityIdentifier(label.lowercased().replacingOccurrences(of: " ", with: "-"))
    }
    private func moveInstruction(_ move: ChessMove, state: ChessState) -> String {
        let piece = BoardPosition(codes: state.codes)[move.from]
        var text = "\(piece?.name ?? "Piece"): \(BoardPosition.squareName(move.from)) → \(BoardPosition.squareName(move.to))."
        if piece?.kind == .king && abs(move.to - move.from) == 2 { text += " Move the rook too." }
        if piece?.kind == .pawn && move.from % 8 != move.to % 8 && state.codes[move.to] == 0 { text += " Remove the captured pawn." }
        if let promotion = move.promotion { text += " Replace the pawn with a \(promotion.rawValue)." }
        return text
    }
}

struct EnginePane: View {
    @ObservedObject var engine: EngineAnalysis
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Engine evaluation", systemImage: "chart.bar.xaxis")
                    .font(.headline)
                Spacer()
                if engine.searching {
                    ProgressView().controlSize(.small).accessibilityLabel("Engine is analyzing")
                }
            }
            HStack(alignment: .center, spacing: 16) {
                if let best = engine.lines.first(where: { $0.rank == 1 }) {
                    Text(best.score)
                        .font(.system(size: 32, weight: .semibold, design: .rounded))
                        .monospacedDigit().fixedSize()
                        .accessibilityLabel("Evaluation, White's perspective")
                        .accessibilityValue(best.score).accessibilityIdentifier("engine-evaluation")
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(engine.name).font(.subheadline.weight(.semibold))
                    Text(engine.status).font(.caption).foregroundStyle(boardMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("engine-status")
                }
                Spacer(minLength: 0)
            }
            ForEach(engine.lines) { line in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        Circle().fill(line.rank == 1 ? Color.green : Color.red)
                            .frame(width: 7, height: 7).accessibilityHidden(true)
                        Text(line.rank == 1 ? "Best line" : "Alternative")
                            .fontWeight(.semibold)
                        Text(line.score).monospacedDigit()
                        Spacer(minLength: 4)
                        Text("Depth \(line.depth)").foregroundStyle(boardMuted)
                    }.font(.caption)
                    Text(line.notation)
                        .font(.system(.subheadline, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("engine-variation-\(line.rank)")
                }.padding(10)
                    .background(Color.white.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("engine-line-\(line.rank)")
            }
            if !engine.lines.isEmpty {
                Text("Positive favors White · Negative favors Black · M = mate")
                    .font(.caption2).foregroundStyle(boardMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(boardInk.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(boardInk.opacity(0.1)))
            .foregroundStyle(boardInk)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("engine-pane")
    }
}

/// The playing surface shows only the requested PGN identity fields.
struct GameInfoHeader: View {
    let tags: [String: String]
    private func value(_ key: String) -> String {
        guard let text = tags[key], !text.isEmpty, text != "?" else { return "—" }
        return text
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 18) {
                player("White", rating: "WhiteElo", white: true)
                Rectangle().fill(boardInk.opacity(0.1)).frame(width: 1, height: 44)
                player("Black", rating: "BlackElo", white: false)
            }
            Divider()
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("EVENT").font(.system(size: 9, weight: .semibold)).tracking(1).foregroundStyle(boardMuted)
                Text(value("Event")).font(.system(size: 12)).lineLimit(2).help(value("Event"))
            }.accessibilityIdentifier("game-event")
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.7), in: RoundedRectangle(cornerRadius: 10))
    }
    private func player(_ color: String, rating: String, white: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Circle().fill(white ? Color.white : boardInk).overlay(Circle().stroke(boardInk.opacity(0.3), lineWidth: 1)).frame(width: 9, height: 9)
                Text(color.uppercased()).tracking(1)
                Spacer(minLength: 2)
                Text(value(rating)).monospacedDigit().accessibilityLabel("\(color) rating: \(value(rating))")
            }.font(.system(size: 10, weight: .medium)).foregroundStyle(boardMuted)
            Text(value(color)).font(.system(size: 16, weight: .semibold, design: .serif))
                .lineLimit(2).help(value(color)).accessibilityIdentifier("game-player-" + color.lowercased())
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Scoresheet: View {
    let records: [RecordedMove]
    let result: String
    let selectedPly: Int?
    let live: Bool
    var hideRuleMarkers = false
    let select: ((Int) -> Void)?
    private struct Row: Identifiable {
        let id: Int
        let number: Int
        var white: RecordedMove?
        var black: RecordedMove?
    }
    private var rows: [Row] {
        var output: [Row] = []
        for record in records {
            if !record.isWhite, let last = output.last, last.number == record.moveNumber, last.black == nil {
                output[output.count - 1].black = record
            } else {
                output.append(Row(id: record.ply, number: record.moveNumber,
                                  white: record.isWhite ? record : nil, black: record.isWhite ? nil : record))
            }
        }
        return output
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("MOVES").font(.system(size: 10, weight: .semibold)).tracking(1.5)
                Spacer()
                Text("White").frame(maxWidth: .infinity)
                Text("Black").frame(maxWidth: .infinity)
            }.font(.system(size: 10)).foregroundStyle(boardMuted).padding(12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if let select {
                            Button("Starting position") { select(0) }.buttonStyle(.plain)
                                .font(.system(size: 11)).foregroundStyle(boardMuted)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(12).id(0)
                        }
                        if records.isEmpty {
                            Text("Moves will appear here as you play.").font(.system(size: 13)).foregroundStyle(boardMuted).padding(20)
                        }
                        ForEach(rows) { row in
                            HStack(spacing: 4) {
                                Text("\(row.number).").font(.system(size: 12, design: .monospaced)).foregroundStyle(boardMuted).frame(width: 42, alignment: .leading)
                                cell(row.white)
                                cell(row.black)
                            }.padding(.horizontal, 12).padding(.vertical, 3)
                                .background(row.id % 4 < 2 ? boardInk.opacity(0.025) : .clear)
                        }
                        Text(result).font(.system(size: 13, design: .monospaced)).foregroundStyle(boardMuted).padding(14).id("end")
                    }
                }.onAppear { if live { proxy.scrollTo("end", anchor: .bottom) } else { proxy.scrollTo(selectedPly ?? 0, anchor: .center) } }
                    .onChange(of: records) { _ in if live { proxy.scrollTo("end", anchor: .bottom) } }
                    .onChange(of: selectedPly) { ply in if let ply { proxy.scrollTo(ply, anchor: .center) } }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 10))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(boardInk.opacity(0.10), lineWidth: 1))
            .accessibilityIdentifier(live ? "live-pgn-notation" : "study-moves")
    }
    @ViewBuilder private func cell(_ record: RecordedMove?) -> some View {
        if let record {
            let text = hideRuleMarkers ? record.san.replacingOccurrences(of: "+", with: "").replacingOccurrences(of: "#", with: "") : record.san
            Button { select?(record.ply) } label: {
                Text(text).font(.system(size: 17, weight: selectedPly == record.ply ? .semibold : .regular, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 7)
                    .background(selectedPly == record.ply ? boardInk.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).id(record.ply).accessibilityIdentifier("study-ply-\(record.ply)")
        } else { Color.clear.frame(maxWidth: .infinity).frame(height: 34) }
    }
}
