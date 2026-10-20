import Foundation

@main struct MetadataTests {
    static var checks = 0
    static func check(_ value: Bool, _ message: String) {
        checks += 1
        if !value { fatalError(message) }
    }
    static func main() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let db = temp.appendingPathComponent("games.sqlite")
        let source = "[White \"Old\"]\n[Date \"2020.??.??\"]\n[CustomTag \"Original\"]\n[Result \"*\"]\n\n1. e4 {Original annotation} e5 *"
        var library: GameLibrary? = GameLibrary(url: db)
        try library!.save(pgn: source)
        let id = library!.entries[0].id
        let original = try PGNGame.parse(library!.pgn(id: id))[0]
        var tags = original.tags
        tags.merge(["White": "Alice", "Black": "Bob", "Title": "Club final", "Date": "2026.10.17", "Event": "Autumn Open", "Site": "Sioux Falls", "Round": "3", "WhiteElo": "1800", "ECO": "C20", "Annotator": "Dan", "CustomTag": "Edited", "Result": "1-0"], uniquingKeysWith: { _, new in new })
        let edited = try library!.updateMetadata(id: id, tags: tags)
        check(edited.moves == original.moves && edited.states == original.states, "Metadata edit preserves moves and positions")
        check(library!.entries.count == 1 && library!.entries[0].id == id, "Edit updates original row")
        check(library!.entries[0].title == "Club final" && library!.entries[0].searchable.contains("Sioux Falls"), "Title and custom metadata searchable")
        check(try library!.pgn(id: id, originalImport: true) == source, "Original import and annotations retained")
        library = nil
        library = GameLibrary(url: db)
        let reopened = try PGNGame.parse(library!.pgn(id: id))[0]
        check(reopened.tags == tags && reopened.result == .whiteWins, "Every tag and result survive reopening")
        var removed = tags; removed.removeValue(forKey: "CustomTag")
        _ = try library!.updateMetadata(id: id, tags: removed)
        check(try PGNGame.metadata(in: library!.pgn(id: id))["CustomTag"] == nil, "Can remove custom tag")
        var conflicting = removed; conflicting["Title"] = "Other game"
        let other = try reopened.updatingMetadata(conflicting)
        try library!.save(pgn: other.pgn)
        do { _ = try library!.updateMetadata(id: id, tags: conflicting); fatalError("Duplicate edit accepted") } catch {}
        check(try PGNGame.metadata(in: library!.pgn(id: id))["Title"] == "Club final", "Conflict leaves original unchanged")
        var invalid = removed; invalid["Date"] = "tomorrow"
        do { _ = try library!.updateMetadata(id: id, tags: invalid); fatalError("Invalid date accepted") } catch {}
        invalid = removed; invalid["FEN"] = ChessState.initial.fen
        do { _ = try library!.updateMetadata(id: id, tags: invalid); fatalError("Structural edit accepted") } catch {}
        check(library!.entries.count == 2, "Rejected edits do not create rows")
        var fresh = GameRecorder()
        try fresh.updateMetadata(tags)
        check(try PGNGame.parse(fresh.pgn)[0].tags["Annotator"] == "Dan", "New games export all tags")
        check(try GameRecorder.restore(fresh.savedGame).metadata == fresh.metadata, "New game metadata and entered result restore")
        var live = GameRecorder(); live.setObservationOnly(true)
        _ = live.play(ChessMove(from: 12, to: 36))
        let before = live.state
        var liveTags = tags; liveTags["Result"] = "*"
        try live.updateMetadata(liveTags)
        let observed = try PGNGame.parse(live.pgn)[0]
        let changed = try observed.updatingMetadata(observed.tags.merging(["Event": "Edited observed game"], uniquingKeysWith: { _, new in new }))
        check(try PGNGame.parse(changed.pgn)[0].states.last == before, "Observed Display moves survive metadata editing")
        var oldJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(GameMetadata())) as! [String: Any]
        oldJSON.removeValue(forKey: "extraTags")
        check(try JSONDecoder().decode(GameMetadata.self, from: JSONSerialization.data(withJSONObject: oldJSON)).extraTags == nil, "Old autosaves remain compatible")
        let session = GameSession()
        var sessionTags = session.recorder.metadata.tags(result: .ongoing)
        sessionTags["Event"] = "Session event"; sessionTags["TimeControl"] = "600+5"
        try session.updateMetadata(sessionTags)
        let restored = GameSession()
        check(restored.recorder.metadata.event == "Session event" && restored.recorder.metadata.extraTags?["TimeControl"] == "600+5", "Recording details autosave across restart")
        print("Metadata tests passed: \(checks) checks")
    }
}
