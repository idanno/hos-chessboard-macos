import Foundation

private final class FakeDropboxHTTP: DropboxHTTPTransport {
    var requests: [URLRequest] = []
    var limits: [Int] = []
    var reply: (URLRequest) throws -> DropboxHTTPResponse
    init(_ reply: @escaping (URLRequest) throws -> DropboxHTTPResponse) { self.reply = reply }
    func send(_ request: URLRequest, maximumResponseBytes: Int) async throws -> DropboxHTTPResponse {
        requests.append(request)
        limits.append(maximumResponseBytes)
        return try reply(request)
    }
}

private final class FakeDropboxStore: DropboxRemoteStore {
    var data: Data?
    var revision = 100_000_000
    var downloads = 0
    var uploads = 0
    var revisions: [String?] = []
    var beforeDownload: (() throws -> Void)?
    var beforeUpload: (() throws -> Void)?
    var downloadError: Error?
    var uploadError: Error?

    init(_ snapshot: CloudLibrarySnapshot? = nil) throws { data = try snapshot?.encoded() }
    func download() async throws -> DropboxRemoteFile? {
        downloads += 1
        try beforeDownload?()
        if let downloadError { throw downloadError }
        return data.map { DropboxRemoteFile(data: $0, revision: String(revision)) }
    }
    func upload(_ data: Data, replacing revision: String?) async throws {
        uploads += 1
        revisions.append(revision)
        try beforeUpload?()
        if let uploadError { throw uploadError }
        guard self.data == nil ? revision == nil : revision == String(self.revision) else { throw DropboxAPIError.conflict }
        self.data = data
        self.revision += 1
    }
}

private final class FakeLocalLibrary {
    var snapshot: CloudLibrarySnapshot
    var imports = 0
    var reads = 0
    var importError: Error?
    var readErrorAfter: Int?
    init(_ snapshot: CloudLibrarySnapshot) { self.snapshot = snapshot }
    func read() async throws -> CloudLibrarySnapshot {
        reads += 1
        if let readErrorAfter, reads > readErrorAfter { throw TestFailure.expected }
        return snapshot
    }
    func merge(_ cloud: CloudLibrarySnapshot) async throws -> Int {
        imports += 1
        if let importError { throw importError }
        let count = snapshot.games.count
        snapshot = try snapshot.merged(with: cloud)
        return snapshot.games.count - count
    }
}

private enum TestFailure: Error { case expected }

/// Exercises the real bounded delegate without contacting Dropbox.
private final class CappedResponseProtocol: URLProtocol {
    static var responseHeaders: [String: String] = [:]
    static var chunks: [Data] = []
    static var starts = 0
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "dropbox-sync.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.starts += 1
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: Self.responseHeaders)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in Self.chunks { client?.urlProtocol(self, didLoad: chunk) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main struct DropboxSyncTests {
    static var checks = 0
    static func check(_ condition: Bool, _ label: String) {
        checks += 1
        if !condition { fatalError(label) }
    }
    static func expect(_ expected: DropboxAPIError, _ label: String,
                       _ action: () async throws -> Void) async {
        do { try await action(); fatalError("Expected error: \(label)") }
        catch { check(error as? DropboxAPIError == expected, label) }
    }
    static func snapshot(_ names: [String]) throws -> CloudLibrarySnapshot {
        let games = try names.map { name -> CloudGame in
            let pgn = try PGNGame.parse("[White \"\(name)\"]\n1. e4 *")[0].pgn
            return CloudGame(fingerprint: CloudLibrarySnapshot.fingerprint(pgn), pgn: pgn, source: "Test")
        }
        return CloudLibrarySnapshot(games: games)
    }
    static func response(_ status: Int, data: Data = Data(), headers: [String: String] = [:]) -> DropboxHTTPResponse {
        DropboxHTTPResponse(data: data, response: HTTPURLResponse(
            url: URL(string: "https://content.dropboxapi.com/2/files/download")!,
            statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!)
    }
    static func metadata(_ data: Data, revision: String = "123456789") throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "rev": revision, "size": data.count, "content_hash": DropboxClient.contentHash(data)
        ])
    }
    static func apiError(_ value: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["error": value])
    }
    private static func merge(_ remote: FakeDropboxStore, _ local: FakeLocalLibrary) async throws -> DropboxMergeResult {
        try await DropboxMergeOperation.run(remote: remote, localSnapshot: local.read, localMerge: local.merge)
    }

    static func main() async throws {
        try await clientTests()
        try await mergeTests()
        try await databaseIntegrationTest()
        try await delegateTests()
        print("Dropbox API/merge tests passed: \(checks) checks")
    }

    static func clientTests() async throws {
        let body = try snapshot(["A"]).encoded()
        let metadata = try metadata(body)
        let http = FakeDropboxHTTP { _ in response(200, data: body, headers: [
            "Dropbox-API-Result": String(decoding: metadata, as: UTF8.self)
        ]) }
        let client = DropboxClient(tokenProvider: { "test-token" }, transport: http)
        let downloaded = try await client.download()
        check(downloaded?.data == body && downloaded?.revision == "123456789", "Download returns bytes and the exact revision")
        check(http.requests[0].url?.absoluteString == "https://content.dropboxapi.com/2/files/download", "Content API has a fixed HTTPS endpoint")
        check(http.requests[0].httpMethod == "POST", "Download uses POST")
        check(http.requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer test-token", "Bearer authorization is a header")
        let downloadArgs = try JSONSerialization.jsonObject(with: Data(http.requests[0].value(forHTTPHeaderField: "Dropbox-API-Arg")!.utf8)) as! [String: Any]
        check(downloadArgs["path"] as? String == "/games-library-v1.json", "File path is app-folder relative")
        check(http.limits[0] == CloudLibrarySnapshot.maximumBytes, "Download enforces repository size limit")
        check(DropboxClient.contentHash(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "Dropbox empty-file content hash")

        http.reply = { _ in response(409, data: try apiError([".tag": "path", "path": [".tag": "not_found"]])) }
        check(try await client.download() == nil, "Only a missing-file error creates a new repository")
        for pathError in ["not_file", "restricted_content", "locked", "malformed_path"] {
            http.reply = { _ in response(409, data: try apiError([".tag": "path", "path": [".tag": pathError]])) }
            await expect(.requestFailed(409), "Download \(pathError) is not missing") { _ = try await client.download() }
        }
        for status in [401, 403, 500, 302] {
            http.reply = { _ in response(status, data: Data("{\"error_summary\":\"path/not_found/\"}".utf8)) }
            let error: DropboxAPIError = status == 401 ? .unauthorized : status == 403 ? .permissionDenied : .requestFailed(status)
            await expect(error, "HTTP \(status) never turns into a missing file") { _ = try await client.download() }
        }
        http.reply = { _ in response(429, headers: ["Retry-After": "42"]) }
        await expect(.rateLimited(42), "Rate limit delay is reported without immediate retry") { _ = try await client.download() }
        http.reply = { _ in response(200, data: body) }
        await expect(.invalidResponse, "Missing revision header rejects download") { _ = try await client.download() }
        http.reply = { _ in response(200, data: body, headers: ["Dropbox-API-Result": "{\"rev\":\"bad\",\"size\":\(body.count)}"]) }
        await expect(.invalidResponse, "Malformed revision rejects download") { _ = try await client.download() }
        http.reply = { _ in response(200, data: body, headers: ["Dropbox-API-Result": "{\"rev\":\"123456789\",\"size\":0}"]) }
        await expect(.invalidResponse, "Mismatched file length rejects download") { _ = try await client.download() }
        http.reply = { _ in response(200, data: body, headers: ["Dropbox-API-Result": "{\"rev\":\"123456789\",\"size\":\(body.count),\"content_hash\":\"wrong\"}"]) }
        await expect(.integrityMismatch, "Corrupt Dropbox content hash rejects download") { _ = try await client.download() }

        http.reply = { request in response(200, data: try Self.metadata(request.httpBody!)) }
        try await client.upload(body, replacing: nil)
        let addRequest = http.requests.last!
        let addArgs = try JSONSerialization.jsonObject(with: Data(addRequest.value(forHTTPHeaderField: "Dropbox-API-Arg")!.utf8)) as! [String: Any]
        check(addRequest.url?.lastPathComponent == "upload" && addRequest.httpBody == body, "Upload sends the portable document")
        check(addArgs["mode"] as? String == "add", "Missing repository uses add, never overwrite")
        check(addArgs["autorename"] as? Bool == false && addArgs["strict_conflict"] as? Bool == true, "Creation cannot silently rename or overwrite")
        check(addArgs["content_hash"] as? String == DropboxClient.contentHash(body), "Upload supplies the Dropbox content hash")
        try await client.upload(body, replacing: "987654321")
        let updateArgs = try JSONSerialization.jsonObject(with: Data(http.requests.last!.value(forHTTPHeaderField: "Dropbox-API-Arg")!.utf8)) as! [String: Any]
        let mode = updateArgs["mode"] as? [String: String]
        check(mode?[".tag"] == "update" && mode?["update"] == "987654321", "Existing repository uses compare-and-swap revision")
        check(http.limits.last == 256 * 1024, "Upload metadata is bounded separately")
        let requestCount = http.requests.count
        await expect(.invalidResponse, "Malformed local revision never becomes an upload") { try await client.upload(body, replacing: "unsafe") }
        check(http.requests.count == requestCount, "Invalid revision does not contact Dropbox")

        http.reply = { _ in response(409, data: try apiError([
            ".tag": "path", "path": ["reason": [".tag": "conflict", "conflict": [".tag": "file"]], "upload_session_id": "test"]
        ])) }
        await expect(.conflict, "Nested file conflict permits bounded reconciliation") { try await client.upload(body, replacing: "123456789") }
        for conflict in ["folder", "file_ancestor"] {
            http.reply = { _ in response(409, data: try apiError([
                ".tag": "path", "path": ["reason": [".tag": "conflict", "conflict": [".tag": conflict]]]
            ])) }
            await expect(.requestFailed(409), "Non-file conflict \(conflict) cannot be retried as a revision race") { try await client.upload(body, replacing: nil) }
        }
        http.reply = { _ in response(409, data: try apiError([".tag": "path", "path": ["reason": [".tag": "no_write_permission"]]])) }
        await expect(.requestFailed(409), "Write permission failure is not a revision conflict") { try await client.upload(body, replacing: nil) }
        http.reply = { _ in response(409, data: Data("{\"error_summary\":\"path/conflict/file/...\"}".utf8)) }
        await expect(.requestFailed(409), "Malformed 409 is not trusted based on summary text") { try await client.upload(body, replacing: nil) }
        let invalidTokenClient = DropboxClient(tokenProvider: { "bad\r\ntoken" }, transport: http)
        await expect(.unauthorized, "Header injection in a token is rejected") { _ = try await invalidTokenClient.download() }
    }

    static func mergeTests() async throws {
        let a = try snapshot(["A"])
        let b = try snapshot(["B"])
        let c = try snapshot(["C"])
        let d = try snapshot(["D"])
        let remote = try FakeDropboxStore()
        let local = FakeLocalLibrary(a)
        let created = try await merge(remote, local)
        check(created.cloudCreated && created.addedToCloud == 1 && created.addedLocally == 0, "Initial merge creates repository from local games")
        check(remote.revisions.count == 1 && remote.revisions[0] == nil, "Initial creation is conditional add")
        check(try CloudLibrarySnapshot.decode(remote.data!).games == a.games, "Created cloud contains all local games")
        let unchanged = try await merge(remote, local)
        check(unchanged.addedToCloud == 0 && unchanged.addedLocally == 0, "Identical merge is idempotent")
        check(remote.uploads == 1, "Identical document is not uploaded again")

        let remoteB = try FakeDropboxStore(b)
        let localA = FakeLocalLibrary(a)
        let united = try await merge(remoteB, localA)
        check(united.addedLocally == 1 && united.addedToCloud == 1 && united.totalCloudGames == 2, "Two-way union counts unique additions")
        check(try localA.snapshot.games.count == 2 && CloudLibrarySnapshot.decode(remoteB.data!).games.count == 2, "Both repositories receive the union")
        check(remoteB.revisions[0] == "100000000", "Union updates only the downloaded revision")

        let racingRemote = try FakeDropboxStore(b)
        let racingLocal = FakeLocalLibrary(a)
        racingRemote.beforeUpload = {
            racingRemote.beforeUpload = nil
            racingRemote.data = try b.merged(with: c).encoded()
            racingRemote.revision += 1
            racingLocal.snapshot = try racingLocal.snapshot.merged(with: d)
        }
        let raced = try await merge(racingRemote, racingLocal)
        check(racingRemote.uploads == 2 && racingRemote.downloads == 2, "A second Mac's write triggers a fresh download")
        check(raced.totalCloudGames == 4 && racingLocal.snapshot.games.count == 4, "Conflict retry keeps both Macs' games plus changes during the request")
        check(try CloudLibrarySnapshot.decode(racingRemote.data!).games.count == 4, "No additions are lost from Dropbox on a revision race")
        check(racingLocal.imports == 1, "Failed CAS never partially imports locally")

        let removalRace = try FakeDropboxStore(b)
        let removalLocal = FakeLocalLibrary(a)
        removalRace.beforeUpload = {
            removalRace.beforeUpload = nil
            removalRace.data = try c.encoded()
            removalRace.revision += 1
        }
        _ = try await merge(removalRace, removalLocal)
        check(removalLocal.snapshot.games.count == 3, "Conflict retry also retains remote games already observed")

        let duringDownload = try FakeDropboxStore(b)
        let changingLocal = FakeLocalLibrary(a)
        duringDownload.beforeDownload = { changingLocal.snapshot = try changingLocal.snapshot.merged(with: c) }
        let changedDuringRead = try await merge(duringDownload, changingLocal)
        check(changedDuringRead.totalCloudGames == 3 && !changedDuringRead.localChangesPending, "Local saves during download are included immediately")

        let duringUpload = try FakeDropboxStore(b)
        let lateLocal = FakeLocalLibrary(a)
        duringUpload.beforeUpload = {
            duringUpload.beforeUpload = nil
            lateLocal.snapshot = try lateLocal.snapshot.merged(with: c)
        }
        let late = try await merge(duringUpload, lateLocal)
        check(late.localChangesPending && lateLocal.snapshot.games.count == 3, "Local edit during upload survives and reports a pending merge")
        check(try CloudLibrarySnapshot.decode(duringUpload.data!).games.count == 2, "Result accurately reports the cloud's accepted snapshot")
        let caughtUp = try await merge(duringUpload, lateLocal)
        check(!caughtUp.localChangesPending && caughtUp.totalCloudGames == 3, "Next merge includes the late local edit")

        for failure in [DropboxAPIError.unauthorized, .permissionDenied, .rateLimited(1), .unavailable] {
            let failedRemote = try FakeDropboxStore(b)
            failedRemote.downloadError = failure
            let unchangedLocal = FakeLocalLibrary(a)
            await expect(failure, "Download failure preserves both databases") { _ = try await merge(failedRemote, unchangedLocal) }
            check(failedRemote.uploads == 0 && unchangedLocal.imports == 0 && unchangedLocal.snapshot == a, "Failed read cannot write either repository")
        }
        let malformedRemote = try FakeDropboxStore(b)
        malformedRemote.data = Data("{broken".utf8)
        let validLocal = FakeLocalLibrary(a)
        do { _ = try await merge(malformedRemote, validLocal); fatalError("Invalid remote accepted") }
        catch { check(error is CloudLibraryError, "Malformed cloud document rejected") }
        check(malformedRemote.uploads == 0 && validLocal.imports == 0, "Invalid remote is never overwritten or imported")

        let validRemote = try FakeDropboxStore(b)
        let invalidLocal = FakeLocalLibrary(CloudLibrarySnapshot(version: 999))
        do { _ = try await merge(validRemote, invalidLocal); fatalError("Invalid local accepted") }
        catch { check(error is CloudLibraryError, "Invalid local export rejected") }
        check(validRemote.uploads == 0 && validRemote.downloads == 0 && invalidLocal.imports == 0, "Bad local database cannot alter the cloud")

        let perpetualRace = try FakeDropboxStore(b)
        perpetualRace.uploadError = DropboxAPIError.conflict
        let untouched = FakeLocalLibrary(a)
        do { _ = try await merge(perpetualRace, untouched); fatalError("Conflict loop did not stop") }
        catch DropboxMergeError.busyRepository { check(true, "Conflict retries stop with a clear error") }
        check(perpetualRace.uploads == 3 && perpetualRace.downloads == 3 && untouched.imports == 0, "Exactly three merge attempts; no partial local changes")

        let failedWrite = try FakeDropboxStore(b)
        failedWrite.uploadError = DropboxAPIError.permissionDenied
        let notImported = FakeLocalLibrary(a)
        await expect(.permissionDenied, "Upload failure preserves local") { _ = try await merge(failedWrite, notImported) }
        check(try notImported.imports == 0 && failedWrite.data == b.encoded(), "Remote import waits for successful cloud commit")

        let partialRemote = try FakeDropboxStore(b)
        let brokenLocal = FakeLocalLibrary(a)
        brokenLocal.importError = TestFailure.expected
        do { _ = try await merge(partialRemote, brokenLocal); fatalError("Local transaction failure ignored") }
        catch DropboxMergeError.cloudSavedLocalFailed {
            check(try CloudLibrarySnapshot.decode(partialRemote.data!).games.count == 2, "Partial success reports the already-saved cloud union")
        }
        brokenLocal.importError = nil
        let repaired = try await merge(partialRemote, brokenLocal)
        check(repaired.addedLocally == 1 && partialRemote.uploads == 1, "Retry safely completes local import after partial success")

        let cancelledRemote = try FakeDropboxStore(b)
        let cancelledLocal = FakeLocalLibrary(a)
        cancelledRemote.beforeDownload = { withUnsafeCurrentTask { $0?.cancel() } }
        let cancelledTask = Task { try await merge(cancelledRemote, cancelledLocal) }
        do { _ = try await cancelledTask.value; fatalError("Cancellation ignored before upload") }
        catch is CancellationError { check(cancelledRemote.uploads == 0 && cancelledLocal.imports == 0, "Cancellation after download causes no writes") }

        let committedRemote = try FakeDropboxStore(b)
        let committedLocal = FakeLocalLibrary(a)
        committedRemote.beforeUpload = { withUnsafeCurrentTask { $0?.cancel() } }
        let committedTask = Task { try await merge(committedRemote, committedLocal) }
        let committed = try await committedTask.value
        check(committed.addedLocally == 1 && committedLocal.snapshot.games.count == 2, "Cancellation after confirmed upload finishes additive local import")

        let verificationRemote = try FakeDropboxStore(b)
        let verificationLocal = FakeLocalLibrary(a)
        verificationLocal.readErrorAfter = 2
        do { _ = try await merge(verificationRemote, verificationLocal); fatalError("Final verification failure ignored") }
        catch DropboxMergeError.cloudSavedLocalVerificationFailed {
            check(verificationLocal.snapshot.games.count == 2, "Post-merge verification failure reports the saved union separately")
        }
    }

    static func databaseIntegrationTest() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hos-dropbox-merge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("games.sqlite")
        let library = GameLibrary(url: path)
        try library.save(pgn: "[White \"Initial local\"]\n1. d4 *")
        let first = try library.cloudSnapshot().games[0].fingerprint
        let remote = try FakeDropboxStore(snapshot(["Cloud game"]))
        remote.beforeUpload = {
            try library.save(pgn: "[White \"Saved during upload\"]\n1. c4 *")
            remote.beforeUpload = nil
        }
        let result = try await DropboxMergeOperation.run(
            remote: remote,
            localSnapshot: { try library.cloudSnapshot() },
            localMerge: { try library.mergeCloudSnapshot($0) }
        )
        check(result.addedLocally == 1 && result.localChangesPending, "Actual SQLite merge reports a game saved during the upload")
        let reopened = GameLibrary(url: path)
        let persisted = try reopened.cloudSnapshot()
        check(persisted.games.count == 3 && persisted.games.contains { $0.fingerprint == first }, "SQLite keeps old, newly saved, and cloud games after reopening")
        check(persisted.imports.count == 2, "Original local imports survive a cloud merge")
        check(try CloudLibrarySnapshot.decode(remote.data!).games.count == 2, "Cloud stores the exact union committed before the late local save")
    }

    static func delegateTests() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CappedResponseProtocol.self]
        let transport = DropboxURLSessionTransport(configuration: configuration)
        let request = URLRequest(url: URL(string: "https://dropbox-sync.test/file")!)
        CappedResponseProtocol.responseHeaders = [:]
        CappedResponseProtocol.chunks = [Data(repeating: 1, count: 4), Data(repeating: 2, count: 4)]
        let response = try await transport.send(request, maximumResponseBytes: 8)
        check(response.data.count == 8 && response.data.last == 2, "Real delegate accepts data exactly at the byte limit")
        CappedResponseProtocol.chunks = [Data(repeating: 1, count: 5), Data(repeating: 2, count: 4)]
        await expect(.tooLarge, "Chunked response is stopped before exceeding the buffer limit") { _ = try await transport.send(request, maximumResponseBytes: 8) }
        CappedResponseProtocol.responseHeaders = ["Content-Length": "9"]
        CappedResponseProtocol.chunks = []
        await expect(.tooLarge, "Oversized Content-Length is rejected before body download") { _ = try await transport.send(request, maximumResponseBytes: 8) }
        let starts = CappedResponseProtocol.starts
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await transport.send(request, maximumResponseBytes: 8)
        }
        do { _ = try await cancelled.value; fatalError("Already-cancelled request started") }
        catch is CancellationError { check(CappedResponseProtocol.starts == starts, "Pre-cancelled task never starts its URLSession request") }
    }
}
