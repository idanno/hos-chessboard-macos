import SwiftUI

@MainActor
struct LibraryPane: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: GameLibrary
    @Environment(\.dismiss) private var dismiss
    @ViewState private var query = ""
    @ViewState private var selectedID: String?
    @ViewState private var showingDropbox = false
    private struct EditDraft: Identifiable {
        let id: String
        let tags: [String: String]
        let isNew: Bool
    }
    @ViewState private var draft: EditDraft?
    private var filtered: [LibraryEntry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? library.entries : library.entries.filter { $0.searchable.localizedCaseInsensitiveContains(term) }
    }
    private var selected: LibraryEntry? { filtered.first { $0.id == selectedID } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Game library").font(.system(size: 25, weight: .semibold, design: .serif))
                Text("\(library.entries.count) games").foregroundStyle(boardMuted)
                Spacer()
                Button {
                    showingDropbox = true
                } label: {
                    Label("Dropbox…", systemImage: "cloud")
                }.accessibilityIdentifier("library-dropbox")
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                TextField("Search game details", text: $query)
                    .textFieldStyle(.roundedBorder).accessibilityIdentifier("library-search")
                Button("Import games…") { model.openPGN() }.disabled(library.importing).accessibilityIdentifier("library-import")
                Button("New game…") {
                    let recorder = GameRecorder()
                    draft = EditDraft(id: UUID().uuidString, tags: recorder.metadata.tags(result: .ongoing), isNew: true)
                }
                if library.importing { ProgressView().controlSize(.small) }
            }
            Text("Import PGN or classic ChessBase CBH with its companion files. CBV, CBF, 2CBH, and 2CBV need conversion to PGN or CBH in ChessBase first.")
                .font(.system(size: 11)).foregroundStyle(boardMuted)
            List(selection: $selectedID) {
                ForEach(filtered) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(entry.title).font(.system(size: 15, weight: .medium))
                            Spacer()
                            Text(entry.result).font(.system(size: 13, design: .monospaced))
                        }
                        Text("\(entry.event) · \(entry.date) · \(entry.plies) half-moves")
                            .font(.system(size: 12)).foregroundStyle(boardMuted)
                        Text("\(entry.white) — \(entry.black) · \(entry.tags["Site"] ?? "?") · Round \(entry.tags["Round"] ?? "?")")
                            .font(.system(size: 11)).foregroundStyle(boardMuted)
                        Text(entry.source).font(.system(size: 10)).foregroundStyle(boardMuted)
                    }.padding(.vertical, 4).tag(entry.id)
                }
            }.overlay {
                if filtered.isEmpty {
                    Text(library.entries.isEmpty ? "Save a recording or import games to begin.\nYour library stays here after restarting the app." : "No matching games.")
                        .multilineTextAlignment(.center).foregroundStyle(boardMuted).allowsHitTesting(false)
                }
            }
            HStack {
                Button("Analyze") { if let selected { model.openLibraryGame(selected, mode: .analysis) } }
                    .disabled(selected == nil).accessibilityIdentifier("library-analyze")
                Button("Perform") { if let selected { model.openLibraryGame(selected, mode: .performance) } }.disabled(selected == nil)
                Button("Edit details…") {
                    guard let selected else { return }
                    do { draft = EditDraft(id: selected.id, tags: try PGNGame.parse(library.pgn(id: selected.id))[0].tags, isNew: false) }
                    catch { library.error = error.localizedDescription }
                }.disabled(selected == nil).accessibilityIdentifier("library-edit-metadata")
                Menu("Export PGN") {
                    Button("Selected game") { if let selected { model.exportLibraryGame(selected) } }
                    Button("Original import (all games and PGN annotations)") { if let selected { model.exportLibraryGame(selected, original: true) } }
                }.disabled(selected == nil)
                Spacer()
                Button("Save current recording") { model.game.saveToLibrary() }
            }
            if let message = library.message { Text(message).font(.system(size: 11)).foregroundStyle(boardMuted).textSelection(.enabled) }
            if let error = library.error { Text(error).font(.system(size: 12)).foregroundStyle(.orange).textSelection(.enabled) }
        }.padding(24).frame(width: 800, height: 590).foregroundStyle(boardInk)
            .sheet(isPresented: $showingDropbox) {
                DropboxLibraryPane(library: library, auth: model.dropboxAuth, sync: model.dropboxSync)
            }
            .sheet(item: $draft) { draft in
                MetadataEditor(title: draft.isNew ? "New game details" : "Edit game details", tags: draft.tags) { tags in
                    if draft.isNew {
                        var recorder = GameRecorder()
                        try recorder.updateMetadata(tags)
                        try library.save(pgn: recorder.pgn, source: "Created in library")
                    } else {
                        let edited = try library.updateMetadata(id: draft.id, tags: tags)
                        model.study.updateMetadata(id: UUID(uuidString: draft.id), from: edited)
                    }
                }
            }
    }
}
