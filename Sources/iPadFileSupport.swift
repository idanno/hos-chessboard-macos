#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

struct PGNDocument: FileDocument {
    static let pgnType = UTType(exportedAs: "com.merchant.hosboard.pgn", conformingTo: .plainText)
    static var readableContentTypes: [UTType] { [pgnType, .plainText] }
    var pgn: String

    init(pgn: String) { self.pgn = pgn }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        pgn = text
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(pgn.utf8))
    }
}

/// Place the picker on the visible sheet, or on the main view when no sheet is open.
struct iPadLibraryFiles: ViewModifier {
    @ObservedObject var model: AppModel
    var active = true

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: Binding(get: { active && model.showingImporter }, set: { model.showingImporter = $0 }),
                          allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first { model.importPGN(from: url) }
                case .failure(let error):
                    model.library.error = error.localizedDescription
                    model.error = error.localizedDescription
                }
            }
            .fileExporter(isPresented: Binding(get: { active && model.showingExporter }, set: { model.showingExporter = $0 }),
                          document: model.exportDocument, contentType: PGNDocument.pgnType,
                          defaultFilename: model.exportFilename) { result in
                switch result {
                case .success(let url): model.library.message = "Exported \(url.lastPathComponent)"
                case .failure(let error):
                    model.library.error = error.localizedDescription
                    model.error = error.localizedDescription
                }
                model.exportDocument = nil
            }
    }
}

struct iPadRecordingFiles: ViewModifier {
    @ObservedObject var session: GameSession
    var active = true
    @State private var request: PGNExportRequest?
    @State private var showingExporter = false

    func body(content: Content) -> some View {
        content
            .onChange(of: session.exportRequest) { value in
                guard active, let value else { return }
                request = value
                showingExporter = true
            }
            .fileExporter(isPresented: $showingExporter,
                          document: request.map { PGNDocument(pgn: $0.pgn) },
                          contentType: PGNDocument.pgnType,
                          defaultFilename: request?.filename ?? "HOS game.pgn") { result in
                guard let request else { return }
                session.completePGNExport(result, request: request)
                self.request = nil
            }
            .onChange(of: showingExporter) { showing in
                if !showing, session.exportRequest?.id == request?.id { session.exportRequest = nil }
            }
    }
}
#endif
