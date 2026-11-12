#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif
import AuthenticationServices
import Combine
import CryptoKit
import Foundation
import Security

enum DropboxAuthError: LocalizedError, Equatable {
    case missingAppKey, invalidAppKey, authorizationInProgress, authorizationCancelled
    case browserUnavailable, invalidCallback, accessDenied, notConnected
    case credentialsUnavailable, invalidTokenResponse, tokenRejected, networkFailure
    case serverFailure(Int)

    var errorDescription: String? {
        switch self {
        case .missingAppKey: return "Enter the Dropbox app key to connect."
        case .invalidAppKey: return "The Dropbox app key is not valid."
        case .authorizationInProgress: return "Dropbox sign-in is already open."
        case .authorizationCancelled: return "Dropbox sign-in was cancelled."
        case .browserUnavailable: return "Could not open Dropbox sign-in. Try again."
        case .invalidCallback: return "Dropbox returned an invalid sign-in response. Please try again."
        case .accessDenied: return "Dropbox access was not approved."
        case .notConnected: return "Connect to Dropbox before merging games."
        case .credentialsUnavailable: return "Could not access the Dropbox credential in this device's Keychain."
        case .invalidTokenResponse: return "Dropbox returned an invalid authorization response."
        case .tokenRejected: return "Dropbox authorization has expired or was revoked. Connect again."
        case .networkFailure: return "Could not contact Dropbox. Check your internet connection and try again."
        case .serverFailure(let code): return "Dropbox authorization failed (HTTP \(code)). Please try again."
        }
    }
}

/// Only this refresh credential is persisted; access tokens remain in memory.
struct DropboxStoredCredential: Codable, Equatable {
    let appKey: String
    let refreshToken: String
    let accountID: String?
}

protocol DropboxCredentialStore {
    func load() throws -> DropboxStoredCredential?
    func save(_ credential: DropboxStoredCredential) throws
    func delete() throws
}

final class DropboxKeychainStore: DropboxCredentialStore {
    private let service: String
    init(service: String = (Bundle.main.bundleIdentifier ?? "com.merchant.hosboard") + ".dropbox") {
        self.service = service
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "refresh-credential",
         kSecAttrSynchronizable as String: false]
    }

    func load() throws -> DropboxStoredCredential? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let credential = try? JSONDecoder().decode(DropboxStoredCredential.self, from: data),
              !credential.appKey.isEmpty, !credential.refreshToken.isEmpty else {
            throw DropboxAuthError.credentialsUnavailable
        }
        return credential
    }

    func save(_ credential: DropboxStoredCredential) throws {
        guard let data = try? JSONEncoder().encode(credential) else {
            throw DropboxAuthError.credentialsUnavailable
        }
        let values: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
                throw DropboxAuthError.credentialsUnavailable
            }
        } else if status != errSecSuccess {
            throw DropboxAuthError.credentialsUnavailable
        }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw DropboxAuthError.credentialsUnavailable
        }
    }
}

struct DropboxPKCE {
    static let redirectURI = "hosboard-dropbox://oauth/callback"
    static let scopes = ["files.content.read", "files.content.write"]
    let verifier: String
    let state: String

    init() throws {
        verifier = try Self.randomValue()
        state = try Self.randomValue()
    }

    init(verifier: String, state: String) {
        self.verifier = verifier
        self.state = state
    }

    var challenge: String { Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }

    static func normalizedAppKey(_ value: String) throws -> String {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw DropboxAuthError.missingAppKey }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        guard key.utf8.count <= 256, key.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            throw DropboxAuthError.invalidAppKey
        }
        return key
    }

    func authorizationURL(appKey: String) throws -> URL {
        let key = try Self.normalizedAppKey(appKey)
        var components = URLComponents(string: "https://www.dropbox.com/oauth2/authorize")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: key),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "token_access_type", value: "offline"),
            URLQueryItem(name: "scope", value: Self.scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state)
        ]
        return components.url!
    }

    /// Validate the entire redirect and state before exposing the code to exchange.
    func authorizationCode(from url: URL) throws -> String {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "hosboard-dropbox",
              parts.host?.lowercased() == "oauth", parts.path == "/callback",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.fragment == nil else { throw DropboxAuthError.invalidCallback }
        let items = parts.queryItems ?? []
        guard Set(items.map(\.name)).count == items.count,
              items.first(where: { $0.name == "state" })?.value == state,
              !items.contains(where: { $0.name == "access_token" || $0.name == "refresh_token" }) else {
            throw DropboxAuthError.invalidCallback
        }
        if let error = items.first(where: { $0.name == "error" })?.value {
            guard !items.contains(where: { $0.name == "code" }) else { throw DropboxAuthError.invalidCallback }
            throw error == "access_denied" ? DropboxAuthError.accessDenied : DropboxAuthError.invalidCallback
        }
        guard let code = items.first(where: { $0.name == "code" })?.value,
              !code.isEmpty, code.utf8.count <= 4096,
              !code.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw DropboxAuthError.invalidCallback
        }
        return code
    }

    static func formData(_ values: [(String, String)]) -> Data {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let string = values.map {
            "\($0.0.addingPercentEncoding(withAllowedCharacters: allowed)!)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed)!)"
        }.joined(separator: "&")
        return Data(string.utf8)
    }

    private static func randomValue() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw DropboxAuthError.invalidTokenResponse
        }
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// Never send a token request body to an HTTP redirect destination.
private final class DropboxAuthSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class DropboxAuth: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published private(set) var isConnected = false
    @Published private(set) var isSigningIn = false
    @Published private(set) var status = "Connect Dropbox to merge your games."
    var accountLabel: String? { isConnected ? "Dropbox connected" : nil }
    var configuredAppKey: String {
        let override = defaults.string(forKey: "DropboxAppKey")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return override.isEmpty ? bundledAppKey : override
    }

    typealias AuthorizationProvider = @MainActor (URL) async throws -> URL
    private let store: DropboxCredentialStore
    private let session: URLSession
    private let defaults: UserDefaults
    private let bundledAppKey: String
    private let authorize: AuthorizationProvider?
    private var credential: DropboxStoredCredential?
    private var accessToken: String?
    private var expiresAt = Date.distantPast
    private var generation = 0
    private var refreshTask: Task<String, Error>?
    private var refreshID: UUID?
    private var browserSession: ASWebAuthenticationSession?
    private var browserContinuation: CheckedContinuation<URL, Error>?
    private var browserID: UUID?

    init(store: DropboxCredentialStore = DropboxKeychainStore(), session: URLSession? = nil,
         defaults: UserDefaults = .standard,
         bundledAppKey: String = Bundle.main.object(forInfoDictionaryKey: "DropboxAppKey") as? String ?? "",
         authorize: AuthorizationProvider? = nil) {
        self.store = store
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        self.session = session ?? URLSession(configuration: configuration,
                                             delegate: DropboxAuthSessionDelegate(), delegateQueue: nil)
        self.defaults = defaults
        self.bundledAppKey = bundledAppKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.authorize = authorize
        super.init()
        do {
            credential = try store.load()
            isConnected = credential != nil
            if isConnected { status = "Dropbox connected." }
        } catch {
            status = DropboxAuthError.credentialsUnavailable.localizedDescription
        }
    }

    func signIn(appKey: String) async throws {
        guard !isSigningIn else { throw DropboxAuthError.authorizationInProgress }
        let key = try DropboxPKCE.normalizedAppKey(appKey)
        let pkce = try DropboxPKCE()
        generation += 1
        let current = generation
        refreshTask?.cancel()
        refreshTask = nil
        refreshID = nil
        isSigningIn = true
        status = "Complete sign-in in your browser…"
        defer { if generation == current { isSigningIn = false } }
        do {
            let url = try pkce.authorizationURL(appKey: key)
            let callback: URL
            if let authorize = authorize { callback = try await authorize(url) }
            else { callback = try await openBrowser(url) }
            try checkGeneration(current)
            let code = try pkce.authorizationCode(from: callback)
            let token = try await tokenRequest([
                ("grant_type", "authorization_code"), ("client_id", key),
                ("code", code), ("code_verifier", pkce.verifier),
                ("redirect_uri", DropboxPKCE.redirectURI)
            ])
            try checkGeneration(current)
            guard let refresh = token.refreshToken, Self.validToken(refresh) else {
                throw DropboxAuthError.invalidTokenResponse
            }
            let next = DropboxStoredCredential(appKey: key, refreshToken: refresh, accountID: token.accountID)
            do { try store.save(next) } catch { throw DropboxAuthError.credentialsUnavailable }
            credential = next
            defaults.set(key, forKey: "DropboxAppKey")
            accept(token)
            isConnected = true
            status = "Dropbox connected."
        } catch {
            let safe = Self.safeError(error)
            if generation == current { status = safe.localizedDescription }
            throw safe
        }
    }

    func validAccessToken() async throws -> String {
        // A refresh for the old account must not race a replacement sign-in.
        guard !isSigningIn else { throw DropboxAuthError.authorizationInProgress }
        guard let credential = credential else { throw DropboxAuthError.notConnected }
        if let accessToken = accessToken, expiresAt.timeIntervalSinceNow > 60 { return accessToken }
        if let refreshTask = refreshTask { return try await refreshTask.value }
        let current = generation
        let id = UUID()
        let task = Task { [self] () throws -> String in
            do {
                let token = try await tokenRequest([
                    ("grant_type", "refresh_token"), ("client_id", credential.appKey),
                    ("refresh_token", credential.refreshToken)
                ])
                try checkGeneration(current)
                // Dropbox normally retains the refresh token. Preserve a rotated one if supplied.
                if let refresh = token.refreshToken, refresh != credential.refreshToken {
                    guard Self.validToken(refresh) else { throw DropboxAuthError.invalidTokenResponse }
                    let next = DropboxStoredCredential(appKey: credential.appKey, refreshToken: refresh,
                                                       accountID: token.accountID ?? credential.accountID)
                    do { try store.save(next) } catch { throw DropboxAuthError.credentialsUnavailable }
                    self.credential = next
                }
                accept(token)
                status = "Dropbox connected."
                return token.accessToken
            } catch {
                let safe = Self.safeError(error)
                if generation == current {
                    if safe == .tokenRejected {
                        try? store.delete()
                        self.credential = nil
                        accessToken = nil
                        isConnected = false
                    }
                    status = safe.localizedDescription
                }
                throw safe
            }
        }
        refreshTask = task
        refreshID = id
        defer {
            if refreshID == id { refreshTask = nil; refreshID = nil }
        }
        return try await task.value
    }

    func invalidateAccessToken() {
        accessToken = nil
        expiresAt = .distantPast
    }

    /// Disconnect this device without deleting games or revoking other devices' sessions.
    func disconnect() throws {
        do { try store.delete() } catch {
            status = DropboxAuthError.credentialsUnavailable.localizedDescription
            throw DropboxAuthError.credentialsUnavailable
        }
        generation += 1
        refreshTask?.cancel()
        refreshTask = nil
        refreshID = nil
        cancelBrowser()
        credential = nil
        invalidateAccessToken()
        isConnected = false
        isSigningIn = false
        status = "Dropbox disconnected. Your games are preserved."
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if os(macOS)
        NSApplication.shared.keyWindow ?? NSApplication.shared.mainWindow ?? ASPresentationAnchor()
        #elseif os(iOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let foreground = scenes.filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
        return foreground.flatMap(\.windows).first(where: \.isKeyWindow)
            ?? foreground.flatMap(\.windows).first
            ?? ASPresentationAnchor()
        #endif
    }

    private func openBrowser(_ url: URL) async throws -> URL {
        let id = UUID()
        return try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                browserID = id
                browserContinuation = continuation
                let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "hosboard-dropbox") {
                    [weak self] callback, error in
                    Task { @MainActor in
                        guard let self = self else { return }
                        if let callback = callback { self.finishBrowser(.success(callback), id: id) }
                        else {
                            let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                            self.finishBrowser(.failure(cancelled ? DropboxAuthError.authorizationCancelled
                                                                  : DropboxAuthError.browserUnavailable), id: id)
                        }
                    }
                }
                session.presentationContextProvider = self
                browserSession = session
                if !session.start() { finishBrowser(.failure(DropboxAuthError.browserUnavailable), id: id) }
            }
        }, onCancel: { [weak self] in
            Task { @MainActor in self?.cancelBrowser(id: id) }
        })
    }

    private func finishBrowser(_ result: Result<URL, Error>, id: UUID) {
        guard browserID == id else { return }
        let continuation = browserContinuation
        browserContinuation = nil
        browserSession = nil
        browserID = nil
        continuation?.resume(with: result)
    }

    private func cancelBrowser(id: UUID? = nil) {
        guard let current = browserID, id == nil || id == current else { return }
        let session = browserSession
        finishBrowser(.failure(DropboxAuthError.authorizationCancelled), id: current)
        session?.cancel()
    }

    private struct TokenResponse: Decodable {
        let accessToken: String
        let tokenType: String
        let expiresIn: Double
        let refreshToken: String?
        let accountID: String?
        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token", tokenType = "token_type", expiresIn = "expires_in"
            case refreshToken = "refresh_token", accountID = "account_id"
        }
    }

    private func tokenRequest(_ fields: [(String, String)]) async throws -> TokenResponse {
        var request = URLRequest(url: URL(string: "https://api.dropboxapi.com/oauth2/token")!)
        request.httpMethod = "POST"
        request.httpBody = DropboxPKCE.formData(fields)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch { throw Self.safeError(error) }
        guard let http = response as? HTTPURLResponse, data.count <= 65_536 else {
            throw DropboxAuthError.invalidTokenResponse
        }
        guard http.statusCode == 200 else {
            if http.statusCode == 400,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               json["error"] as? String == "invalid_grant" {
                throw DropboxAuthError.tokenRejected
            }
            throw DropboxAuthError.serverFailure(http.statusCode)
        }
        guard let token = try? JSONDecoder().decode(TokenResponse.self, from: data),
              Self.validToken(token.accessToken), token.tokenType.lowercased() == "bearer",
              token.expiresIn.isFinite, token.expiresIn > 0, token.expiresIn <= 31_622_400 else {
            throw DropboxAuthError.invalidTokenResponse
        }
        return token
    }

    private func accept(_ token: TokenResponse) {
        accessToken = token.accessToken
        expiresAt = Date().addingTimeInterval(token.expiresIn)
    }

    private func checkGeneration(_ current: Int) throws {
        guard !Task.isCancelled, generation == current else {
            throw DropboxAuthError.authorizationCancelled
        }
    }

    private static func validToken(_ token: String) -> Bool {
        !token.isEmpty && !token.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }

    private static func safeError(_ error: Error) -> DropboxAuthError {
        if let known = error as? DropboxAuthError { return known }
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
            return .authorizationCancelled
        }
        return .networkFailure
    }
}
