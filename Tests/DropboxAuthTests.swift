import Foundation

private final class MemoryDropboxCredentials: DropboxCredentialStore {
    var value: DropboxStoredCredential?
    var failSave = false
    var failDelete = false
    init(_ value: DropboxStoredCredential? = nil) { self.value = value }
    func load() throws -> DropboxStoredCredential? { value }
    func save(_ credential: DropboxStoredCredential) throws {
        if failSave { throw DropboxAuthError.credentialsUnavailable }
        value = credential
    }
    func delete() throws {
        if failDelete { throw DropboxAuthError.credentialsUnavailable }
        value = nil
    }
}

private final class DropboxTokenProtocol: URLProtocol {
    static let lock = NSLock()
    static var handler: ((URLRequest) throws -> (Int, Data))?
    static var count = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.count += 1
        let handler = Self.handler
        Self.lock.unlock()
        do {
            let (status, data) = try handler!(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}

@main
@MainActor
struct DropboxAuthTests {
    static var checks = 0
    static func check(_ condition: Bool, _ message: String) {
        checks += 1
        if !condition { fatalError(message) }
    }

    static func expect(_ expected: DropboxAuthError, _ operation: () async throws -> Void) async {
        do {
            try await operation()
            check(false, "Expected \(expected)")
        } catch {
            check(error as? DropboxAuthError == expected, "Expected \(expected), received a different error")
        }
    }

    static func body(_ request: URLRequest) -> [String: String] {
        let data: Data
        if let body = request.httpBody { data = body }
        else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            var result = Data()
            while stream.hasBytesAvailable {
                let size = stream.read(&buffer, maxLength: buffer.count)
                if size <= 0 { break }
                result.append(contentsOf: buffer.prefix(size))
            }
            data = result
        } else { return [:] }
        var values: [String: String] = [:]
        for part in String(decoding: data, as: UTF8.self).split(separator: "&") {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2 {
                values[String(pair[0]).removingPercentEncoding!] = String(pair[1]).removingPercentEncoding!
            }
        }
        return values
    }

    static func response(access: String = "test-access", refresh: String? = nil,
                         expires: Double = 14_400) -> Data {
        var json: [String: Any] = ["access_token": access, "token_type": "bearer", "expires_in": expires,
                                  "account_id": "test-account"]
        if let refresh = refresh { json["refresh_token"] = refresh }
        return try! JSONSerialization.data(withJSONObject: json)
    }

    static func session(_ handler: @escaping (URLRequest) throws -> (Int, Data)) -> URLSession {
        DropboxTokenProtocol.lock.lock()
        DropboxTokenProtocol.count = 0
        DropboxTokenProtocol.handler = handler
        DropboxTokenProtocol.lock.unlock()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DropboxTokenProtocol.self]
        return URLSession(configuration: configuration)
    }

    static var requestCount: Int {
        DropboxTokenProtocol.lock.lock()
        defer { DropboxTokenProtocol.lock.unlock() }
        return DropboxTokenProtocol.count
    }

    static func main() async throws {
        try testPKCE()
        try testCallback()
        try testFormEncoding()
        let suite = "hos-dropbox-auth-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try await testSignIn(defaults)
        try await testRefresh(defaults)
        try await testFailures(defaults)
        try await testCancellation(defaults)
        print("Dropbox authorization tests passed (\(checks) checks).")
    }

    static func testPKCE() throws {
        let rfc = DropboxPKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", state: "test-state")
        check(rfc.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", "RFC 7636 S256 vector")
        var verifiers = Set<String>()
        var states = Set<String>()
        for _ in 0..<20 {
            let pkce = try DropboxPKCE()
            check(pkce.verifier.count == 43 && pkce.state.count == 43, "256-bit verifier and state")
            check(pkce.verifier != pkce.state && !pkce.verifier.contains("="), "Independent URL-safe secrets")
            verifiers.insert(pkce.verifier)
            states.insert(pkce.state)
        }
        check(verifiers.count == 20 && states.count == 20, "Independent random authorization attempts")
        let url = try rfc.authorizationURL(appKey: " test-app-key ")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value!) })
        check(url.host == "www.dropbox.com" && url.scheme == "https", "Fixed HTTPS authorization endpoint")
        check(query["client_id"] == "test-app-key", "Public app key normalized")
        check(query["response_type"] == "code" && query["code_challenge_method"] == "S256", "Code flow with S256")
        check(query["redirect_uri"] == DropboxPKCE.redirectURI && query["state"] == rfc.state, "Exact redirect and state")
        check(query["token_access_type"] == "offline", "Refresh token requested")
        check(query["scope"] == "files.content.read files.content.write", "Only necessary file content scopes")
        check(query["client_secret"] == nil && query["code_verifier"] == nil, "No app secret or verifier in URL")
        for invalid in ["", " ", "app key", "https://bad", "key\ninjection", String(repeating: "a", count: 257)] {
            do { _ = try rfc.authorizationURL(appKey: invalid); check(false, "Invalid key rejected") }
            catch { check(error is DropboxAuthError, "App key error is sanitized") }
        }
    }

    static func testCallback() throws {
        let pkce = DropboxPKCE(verifier: "unused", state: "expected")
        let correct = URL(string: "\(DropboxPKCE.redirectURI)?state=expected&code=hello%2Bworld")!
        check(try pkce.authorizationCode(from: correct) == "hello+world", "Authorization code decoded")
        for url in [
            "https://oauth/callback?state=expected&code=a",
            "hosboard-dropbox://other/callback?state=expected&code=a",
            "hosboard-dropbox://oauth/other?state=expected&code=a",
            "hosboard-dropbox://user@oauth/callback?state=expected&code=a",
            "hosboard-dropbox://oauth:123/callback?state=expected&code=a",
            "\(DropboxPKCE.redirectURI)?state=expected&code=a#fragment",
            "\(DropboxPKCE.redirectURI)?state=wrong&code=a",
            "\(DropboxPKCE.redirectURI)?code=a",
            "\(DropboxPKCE.redirectURI)?state=expected",
            "\(DropboxPKCE.redirectURI)?state=expected&code=",
            "\(DropboxPKCE.redirectURI)?state=expected&code=a&code=b",
            "\(DropboxPKCE.redirectURI)?state=expected&state=expected&code=a",
            "\(DropboxPKCE.redirectURI)?state=expected&code=a&access_token=secret",
            "\(DropboxPKCE.redirectURI)?state=expected&code=a&refresh_token=secret",
            "\(DropboxPKCE.redirectURI)?state=expected&code=a&error=access_denied",
            "\(DropboxPKCE.redirectURI)?state=expected&code=%0A"
        ] {
            do { _ = try pkce.authorizationCode(from: URL(string: url)!); check(false, "Invalid callback rejected") }
            catch { check(error as? DropboxAuthError == .invalidCallback, "Invalid callback error sanitized") }
        }
        do {
            _ = try pkce.authorizationCode(from: URL(string: "\(DropboxPKCE.redirectURI)?state=expected&error=access_denied&error_description=secret")!)
            check(false, "Denied access must fail")
        } catch {
            check(error as? DropboxAuthError == .accessDenied, "Consent denial recognized")
            check(!error.localizedDescription.contains("secret"), "Provider descriptions never echoed")
        }
    }

    static func testFormEncoding() throws {
        let data = DropboxPKCE.formData([("code", "a+b&c=d /é"), ("empty", "")])
        check(String(decoding: data, as: UTF8.self) == "code=a%2Bb%26c%3Dd%20%2F%C3%A9&empty=", "Form reserves +, &, =, slash, Unicode")
    }

    static func testSignIn(_ defaults: UserDefaults) async throws {
        let store = MemoryDropboxCredentials()
        var challenge = ""
        let network = session { request in
            let values = body(request)
            guard request.url?.absoluteString == "https://api.dropboxapi.com/oauth2/token",
                  request.httpMethod == "POST",
                  request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded",
                  values["grant_type"] == "authorization_code", values["code"] == "test-code+plus",
                  values["client_id"] == "test-key", values["redirect_uri"] == DropboxPKCE.redirectURI,
                  let verifier = values["code_verifier"],
                  DropboxPKCE(verifier: verifier, state: "").challenge == challenge,
                  values["client_secret"] == nil else { throw DropboxAuthError.invalidTokenResponse }
            return (200, response(refresh: "test-refresh"))
        }
        defer { network.invalidateAndCancel() }
        let auth = DropboxAuth(store: store, session: network, defaults: defaults, bundledAppKey: "bundle-key",
                               authorize: { url in
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            challenge = query.first(where: { $0.name == "code_challenge" })!.value!
            let state = query.first(where: { $0.name == "state" })!.value!
            return URL(string: "\(DropboxPKCE.redirectURI)?code=test-code%2Bplus&state=\(state)")!
        })
        check(auth.configuredAppKey == "bundle-key", "Bundle key available without override")
        check(!auth.isConnected, "No stored token starts disconnected")
        try await auth.signIn(appKey: " test-key ")
        check(auth.isConnected && !auth.isSigningIn, "Successful sign-in connected")
        check(store.value == DropboxStoredCredential(appKey: "test-key", refreshToken: "test-refresh", accountID: "test-account"),
              "Only refresh credential persisted")
        check(defaults.string(forKey: "DropboxAppKey") == "test-key" && auth.configuredAppKey == "test-key", "Successful public key saved")
        check(try await auth.validAccessToken() == "test-access", "New access token available")
        check(requestCount == 1, "Cached token needs no additional request")
        try auth.disconnect()
        check(!auth.isConnected && store.value == nil, "Disconnect deletes local credential")
        await expect(.notConnected) { _ = try await auth.validAccessToken() }
    }

    static func testRefresh(_ defaults: UserDefaults) async throws {
        let saved = DropboxStoredCredential(appKey: "saved-key", refreshToken: "old-refresh", accountID: nil)
        let store = MemoryDropboxCredentials(saved)
        let network = session { request in
            let values = body(request)
            guard values["grant_type"] == "refresh_token", values["client_id"] == "saved-key",
                  values["refresh_token"] != nil, values["client_secret"] == nil,
                  values["redirect_uri"] == nil else { throw DropboxAuthError.invalidTokenResponse }
            Thread.sleep(forTimeInterval: 0.03)
            return (200, response(access: String(repeating: "a", count: 2048), refresh: "rotated-refresh"))
        }
        defer { network.invalidateAndCancel() }
        let auth = DropboxAuth(store: store, session: network, defaults: defaults)
        check(auth.isConnected, "Saved Keychain refresh credential restores connection")
        let tokens = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<12 { group.addTask { try await auth.validAccessToken() } }
            var result: [String] = []
            for try await token in group { result.append(token) }
            return result
        }
        check(tokens.count == 12 && tokens.allSatisfy { $0.count == 2048 }, "Opaque long tokens accepted")
        check(requestCount == 1, "Concurrent requests coalesce into one refresh")
        check(store.value?.refreshToken == "rotated-refresh", "Rotated refresh credential saved")
        auth.invalidateAccessToken()
        _ = try await auth.validAccessToken()
        check(requestCount == 2, "Invalidation fetches a new access token")
        store.failDelete = true
        await expect(.credentialsUnavailable) { try auth.disconnect() }
        check(auth.isConnected && store.value != nil, "Failed Keychain removal does not claim disconnection")
        store.failDelete = false
        try auth.disconnect()
    }

    static func testFailures(_ defaults: UserDefaults) async throws {
        let saved = DropboxStoredCredential(appKey: "saved-key", refreshToken: "saved-refresh", accountID: nil)
        for (status, data, expected, preserves) in [
            (503, Data("secret server content".utf8), DropboxAuthError.serverFailure(503), true),
            (400, Data(#"{"error":"invalid_grant","error_description":"secret"}"#.utf8), .tokenRejected, false),
            (200, Data("invalid JSON with secret".utf8), .invalidTokenResponse, true),
            (200, response(expires: 0), .invalidTokenResponse, true),
            (200, response(access: "bad\r\nheader"), .invalidTokenResponse, true),
            (302, Data(), .serverFailure(302), true)
        ] {
            let store = MemoryDropboxCredentials(saved)
            let network = session { _ in (status, data) }
            let auth = DropboxAuth(store: store, session: network, defaults: defaults)
            await expect(expected) { _ = try await auth.validAccessToken() }
            check(auth.isConnected == preserves && (store.value != nil) == preserves, "Transient failure preserves authorization; revoked grant disconnects")
            check(!auth.status.contains("secret"), "HTTP response contents never displayed")
            network.invalidateAndCancel()
        }
        let store = MemoryDropboxCredentials()
        store.failSave = true
        let network = session { _ in (200, response(refresh: "refresh")) }
        defer { network.invalidateAndCancel() }
        let auth = DropboxAuth(store: store, session: network, defaults: defaults, authorize: { url in
            let state = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first(where: { $0.name == "state" })!.value!
            return URL(string: "\(DropboxPKCE.redirectURI)?state=\(state)&code=code")!
        })
        await expect(.credentialsUnavailable) { try await auth.signIn(appKey: "key") }
        check(!auth.isConnected && store.value == nil, "Cannot report connected when secure persistence fails")
    }

    static func testCancellation(_ defaults: UserDefaults) async throws {
        let store = MemoryDropboxCredentials()
        let network = session { _ in (200, response(refresh: "refresh")) }
        defer { network.invalidateAndCancel() }
        var callback: CheckedContinuation<URL, Error>?
        var callbackURL: URL?
        let auth = DropboxAuth(store: store, session: network, defaults: defaults, authorize: { url in
            let state = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first(where: { $0.name == "state" })!.value!
            callbackURL = URL(string: "\(DropboxPKCE.redirectURI)?state=\(state)&code=code")
            return try await withCheckedThrowingContinuation { callback = $0 }
        })
        let task = Task { try await auth.signIn(appKey: "key") }
        while callback == nil { await Task.yield() }
        await expect(.authorizationInProgress) { try await auth.signIn(appKey: "key") }
        await expect(.authorizationInProgress) { _ = try await auth.validAccessToken() }
        try auth.disconnect()
        callback?.resume(returning: callbackURL!)
        await expect(.authorizationCancelled) { try await task.value }
        check(!auth.isConnected && !auth.isSigningIn && store.value == nil, "Late sign-in cannot reconnect after disconnect")
        check(requestCount == 0, "Stale authorization code never exchanged")
        try await testRefreshCancellation(defaults)
    }

    static func testRefreshCancellation(_ defaults: UserDefaults) async throws {
        let store = MemoryDropboxCredentials(DropboxStoredCredential(
            appKey: "saved-key", refreshToken: "saved-refresh", accountID: nil))
        let network = session { _ in
            Thread.sleep(forTimeInterval: 0.08)
            return (200, response(refresh: "late-refresh"))
        }
        defer { network.invalidateAndCancel() }
        let auth = DropboxAuth(store: store, session: network, defaults: defaults)
        let task = Task { try await auth.validAccessToken() }
        while requestCount == 0 { await Task.yield() }
        try auth.disconnect()
        await expect(.authorizationCancelled) { _ = try await task.value }
        check(!auth.isConnected && store.value == nil, "Late refresh cannot restore a disconnected account")
        await expect(.notConnected) { _ = try await auth.validAccessToken() }
    }
}
