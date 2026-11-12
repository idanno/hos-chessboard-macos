import SwiftUI

/// A draft is committed only by Save; Cancel leaves the recording/database intact.
struct MetadataEditor: View {
    let title: String
    let save: ([String: String]) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var tags: [String: String]
    @ViewState private var newTag = ""
    @ViewState private var error: String?
    private static let fields: [(String, String)] = [
        ("Title", "Game name"), ("White", "White player"), ("Black", "Black player"),
        ("Date", "Date · YYYY.MM.DD"), ("Event", "Event"), ("Site", "Site / location"),
        ("Round", "Round"), ("WhiteElo", "White rating"), ("BlackElo", "Black rating"),
        ("ECO", "ECO code"), ("Opening", "Opening"), ("Variation", "Opening variation"),
        ("TimeControl", "Time control"), ("Annotator", "Annotator"), ("EventDate", "Event date"),
        ("UTCDate", "UTC date"), ("UTCTime", "UTC time"), ("Termination", "Termination"), ("Source", "Source")
    ]
    init(title: String, tags: [String: String], save: @escaping ([String: String]) throws -> Void) {
        self.title = title; self.save = save
        _tags = ViewState(initialValue: tags)
    }
    private var customKeys: [String] {
        tags.keys.filter { key in key != "Result" && !PGNMetadata.protectedTags.contains(key) && !Self.fields.contains(where: { $0.0 == key }) }.sorted()
    }
    private func field(_ key: String, _ label: String) -> some View {
        HStack {
            Text(label).frame(width: 155, alignment: .leading)
            TextField(key == "Date" ? "????.??.??" : "", text: Binding(get: { tags[key] ?? "" }, set: { tags[key] = $0 }))
                .textFieldStyle(.roundedBorder).accessibilityIdentifier("metadata-" + key)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title2)
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(Self.fields, id: \.0) { key, label in field(key, label) }
                    HStack {
                        Text("Result").frame(width: 155, alignment: .leading)
                        Picker("Result", selection: Binding(get: { tags["Result"] ?? "*" }, set: { tags["Result"] = $0 })) {
                            Text("Unfinished / unknown · *").tag("*")
                            Text("White wins · 1–0").tag("1-0")
                            Text("Black wins · 0–1").tag("0-1")
                            Text("Draw · ½–½").tag("1/2-1/2")
                        }.labelsHidden().accessibilityIdentifier("metadata-Result")
                        Spacer()
                    }
                    Divider()
                    ForEach(customKeys, id: \.self) { key in
                        HStack { field(key, key); Button("Remove") { tags.removeValue(forKey: key) } }
                    }
                    HStack {
                        TextField("Additional PGN tag name", text: $newTag).textFieldStyle(.roundedBorder)
                        Button("Add tag") {
                            let key = newTag.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !key.isEmpty, !PGNMetadata.protectedTags.contains(key), tags[key] == nil,
                                  key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else {
                                error = "Use a unique PGN tag name containing letters, numbers, or underscores."; return
                            }
                            tags[key] = ""; newTag = ""; error = nil
                        }
                    }
                    Text("Unknown dates can use ? digits, such as 2026.??.??. Starting positions and recorded moves are preserved automatically.")
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }.padding(4)
            }
            if let error { Text(error).foregroundStyle(.orange).font(.caption).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save details") {
                    do {
                        var cleaned = tags.filter { !$0.value.isEmpty || PGNMetadata.protectedTags.contains($0.key) }
                        for key in PGNMetadata.roster where cleaned[key] == nil { cleaned[key] = key == "Date" ? "????.??.??" : key == "Result" ? "*" : "?" }
                        try PGNMetadata.validate(cleaned)
                        try save(cleaned)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).accessibilityIdentifier("metadata-save")
            }
        }.padding(24)
        #if os(macOS)
        .frame(width: 620, height: 650)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #endif
    }
}
