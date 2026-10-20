import Foundation
import CryptoKit

enum DropboxAPIError: Error, LocalizedError, Equatable {
    case unauthorized
    case permissionDenied
    case conflict
    case rateLimited(Int?)
    case tooLarge
    case invalidResponse
    case integrityMismatch
    case requestFailed(Int)
    case unavailable

    var errorDescription: String? {
        switch self {
        case .unauthorized: return "Dropbox authorization expired or was revoked. Disconnect and connect Dropbox again."
        case .permissionDenied: return "Dropbox denied access to the game repository. Check the app’s file permissions and your account."
        case .conflict: return "The Dropbox repository changed while it was being merged. Try Merge again."
        case .rateLimited(let seconds):
            return seconds.map { "Dropbox is busy. Try again in \($0) seconds." } ?? "Dropbox is busy. Wait a moment, then try again."
        case .tooLarge: return "The Dropbox game repository exceeds the 50 MiB limit."
        case .invalidResponse: return "Dropbox returned an invalid response. Your local games have not been replaced."
        case .integrityMismatch: return "The Dropbox file did not pass its integrity check. Try again."
        case .requestFailed(let status): return "Dropbox could not complete the request (HTTP \(status)). Try again later."
        case .unavailable: return "Could not reach Dropbox. Check your connection and try again."
        }
    }
}

struct DropboxHTTPResponse {
    let data: Data
    let response: HTTPURLResponse
}

protocol DropboxHTTPTransport {
    func send(_ request: URLRequest, maximumResponseBytes: Int) async throws -> DropboxHTTPResponse
}

/// A request owns its session so cancellation cannot interrupt a different merge.
/// The delegate rejects redirects and bounds data before buffering it.
struct DropboxURLSessionTransport: DropboxHTTPTransport {
    private let configuration: URLSessionConfiguration

    init(configuration: URLSessionConfiguration = .ephemeral) {
        self.configuration = configuration
    }

    func send(_ request: URLRequest, maximumResponseBytes: Int) async throws -> DropboxHTTPResponse {
        let transaction = DropboxHTTPTransaction()
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation {
                transaction.start(request, maximumBytes: maximumResponseBytes,
                                  configuration: configuration, continuation: $0)
            }
        }, onCancel: { transaction.cancel() })
    }
}

private final class DropboxHTTPTransaction: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var continuation: CheckedContinuation<DropboxHTTPResponse, Error>?
    private var task: URLSessionDataTask?
    private var session: URLSession?
    // Delegate callbacks run serially; only lifecycle state above uses the lock.
    private var response: HTTPURLResponse?
    private var buffer = Data()
    private var maximumBytes = 0

    func start(_ request: URLRequest, maximumBytes: Int,
               configuration: URLSessionConfiguration,
               continuation: CheckedContinuation<DropboxHTTPResponse, Error>) {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.maximumBytes = maximumBytes
        self.continuation = continuation
        let configuration = configuration.copy() as! URLSessionConfiguration
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 120
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        self.session = session
        let task = session.dataTask(with: request)
        self.task = task
        lock.unlock()
        task.resume()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }

    private func finish(_ result: Result<DropboxHTTPResponse, Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let session = self.session
        self.session = nil
        task = nil
        lock.unlock()
        session?.finishTasksAndInvalidate()
        continuation?.resume(with: result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // Never forward bearer credentials or uploaded games to another URL.
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            finish(.failure(DropboxAPIError.invalidResponse))
            completionHandler(.cancel)
            return
        }
        self.response = http
        if !(200..<300).contains(http.statusCode) { maximumBytes = min(maximumBytes, 256 * 1024) }
        guard response.expectedContentLength <= Int64(maximumBytes) else {
            finish(.failure(DropboxAPIError.tooLarge))
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard data.count <= maximumBytes - buffer.count else {
            finish(.failure(DropboxAPIError.tooLarge))
            dataTask.cancel()
            return
        }
        buffer.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            if (error as? URLError)?.code == .cancelled { finish(.failure(CancellationError())) }
            else { finish(.failure(DropboxAPIError.unavailable)) }
        } else if let response {
            finish(.success(DropboxHTTPResponse(data: buffer, response: response)))
        } else {
            finish(.failure(DropboxAPIError.invalidResponse))
        }
    }
}

struct DropboxRemoteFile {
    let data: Data
    let revision: String
}

protocol DropboxRemoteStore {
    func download() async throws -> DropboxRemoteFile?
    func upload(_ data: Data, replacing revision: String?) async throws
}

/// Uses only the app-folder content scopes; SQLite and its WAL are never uploaded.
final class DropboxClient: DropboxRemoteStore {
    static let repositoryPath = "/games-library-v1.json"
    private let tokenProvider: @MainActor () async throws -> String
    private let transport: any DropboxHTTPTransport

    init(tokenProvider: @escaping @MainActor () async throws -> String,
         transport: any DropboxHTTPTransport = DropboxURLSessionTransport()) {
        self.tokenProvider = tokenProvider
        self.transport = transport
    }

    func download() async throws -> DropboxRemoteFile? {
        let request = try await request(endpoint: "download", arguments: ["path": Self.repositoryPath])
        let result = try await transport.send(request, maximumResponseBytes: CloudLibrarySnapshot.maximumBytes)
        try Task.checkCancellation()
        if result.response.statusCode == 409, Self.isMissingFile(result.data) { return nil }
        try Self.checkStatus(result)
        guard result.data.count <= CloudLibrarySnapshot.maximumBytes else { throw DropboxAPIError.tooLarge }
        guard let header = result.response.value(forHTTPHeaderField: "Dropbox-API-Result"),
              let metadata = header.data(using: .utf8) else { throw DropboxAPIError.invalidResponse }
        let revision = try Self.validateMetadata(metadata, content: result.data)
        return DropboxRemoteFile(data: result.data, revision: revision)
    }

    func upload(_ data: Data, replacing revision: String?) async throws {
        guard data.count <= CloudLibrarySnapshot.maximumBytes else { throw DropboxAPIError.tooLarge }
        if let revision, !Self.isRevision(revision) { throw DropboxAPIError.invalidResponse }
        let mode: Any = revision.map { [".tag": "update", "update": $0] } ?? "add"
        var request = try await request(endpoint: "upload", arguments: [
            "path": Self.repositoryPath, "mode": mode, "autorename": false,
            "strict_conflict": true, "mute": true, "content_hash": Self.contentHash(data)
        ])
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        let result = try await transport.send(request, maximumResponseBytes: 256 * 1024)
        // A returned success means the cloud commit happened even if cancellation
        // arrived just afterwards. The merge layer still finishes its local import.
        if result.response.statusCode == 409, Self.isRevisionConflict(result.data) {
            throw DropboxAPIError.conflict
        }
        try Self.checkStatus(result)
        _ = try Self.validateMetadata(result.data, content: data)
    }

    private func request(endpoint: String, arguments: [String: Any]) async throws -> URLRequest {
        try Task.checkCancellation()
        let token = try await tokenProvider()
        try Task.checkCancellation()
        guard !token.isEmpty, !token.utf8.contains(13), !token.utf8.contains(10) else { throw DropboxAPIError.unauthorized }
        var request = URLRequest(url: URL(string: "https://content.dropboxapi.com/2/files/\(endpoint)")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(String(decoding: try JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys]), as: UTF8.self),
                         forHTTPHeaderField: "Dropbox-API-Arg")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return request
    }

    static func contentHash(_ data: Data) -> String {
        var aggregate = SHA256()
        let blockSize = 4 * 1024 * 1024
        for start in stride(from: 0, to: data.count, by: blockSize) {
            aggregate.update(data: Data(SHA256.hash(data: data[start..<min(start + blockSize, data.count)])))
        }
        return aggregate.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func isRevision(_ value: String) -> Bool {
        value.count >= 9 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func validateMetadata(_ data: Data, content: Data) throws -> String {
        guard let metadata = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let revision = metadata["rev"] as? String, isRevision(revision),
              let size = metadata["size"] as? NSNumber,
              CFGetTypeID(size) != CFBooleanGetTypeID(), size.int64Value == Int64(content.count),
              size.doubleValue == Double(content.count),
              metadata[".tag"] == nil || metadata[".tag"] as? String == "file"
        else { throw DropboxAPIError.invalidResponse }
        if let hash = metadata["content_hash"] {
            guard let hash = hash as? String, hash == contentHash(content) else { throw DropboxAPIError.integrityMismatch }
        }
        return revision
    }

    private static func errorObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? [String: Any]
    }

    private static func isMissingFile(_ data: Data) -> Bool {
        guard let error = errorObject(data), error[".tag"] as? String == "path",
              let path = error["path"] as? [String: Any] else { return false }
        return path[".tag"] as? String == "not_found"
    }

    private static func isRevisionConflict(_ data: Data) -> Bool {
        guard let error = errorObject(data), error[".tag"] as? String == "path",
              let path = error["path"] as? [String: Any],
              let reason = path["reason"] as? [String: Any],
              reason[".tag"] as? String == "conflict",
              let conflict = reason["conflict"] as? [String: Any] else { return false }
        // A folder (or file ancestor) cannot be reconciled by downloading again.
        return conflict[".tag"] as? String == "file"
    }

    private static func checkStatus(_ result: DropboxHTTPResponse) throws {
        switch result.response.statusCode {
        case 200: return
        case 401: throw DropboxAPIError.unauthorized
        case 403: throw DropboxAPIError.permissionDenied
        case 429:
            let raw = result.response.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            throw DropboxAPIError.rateLimited(raw.flatMap { $0 >= 0 ? $0 : nil })
        default: throw DropboxAPIError.requestFailed(result.response.statusCode)
        }
    }
}
