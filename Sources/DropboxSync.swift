import Foundation
import Combine

struct DropboxMergeResult {
    let addedLocally: Int
    let addedToCloud: Int
    let totalCloudGames: Int
    let cloudCreated: Bool
    let localChangesPending: Bool

    var message: String {
        let summary = "Merged: \(addedLocally) game(s) added here, \(addedToCloud) added to Dropbox. \(totalCloudGames) game(s) in Dropbox."
        return localChangesPending ? summary + " Local games changed during the merge; merge again to include those changes." : summary
    }
}

enum DropboxMergeError: Error, LocalizedError {
    case busyRepository
    case cloudSavedLocalFailed(String)
    case cloudSavedLocalVerificationFailed(String)

    var errorDescription: String? {
        switch self {
        case .busyRepository:
            return "The Dropbox repository changed during three merge attempts. No local games were replaced. Try again."
        case .cloudSavedLocalFailed(let reason):
            return "Dropbox has the merged games, but adding them to this Mac failed: \(reason) Merge again to finish."
        case .cloudSavedLocalVerificationFailed(let reason):
            return "Games were merged, but the final local check failed: \(reason) Merge again to check for newer local changes."
        }
    }
}

/// Compare-and-swap prevents another Mac's additions from being overwritten.
/// On conflict, retain everything already observed and merge the latest copies.
enum DropboxMergeOperation {
    static func run(
        remote: any DropboxRemoteStore,
        localSnapshot: () async throws -> CloudLibrarySnapshot,
        localMerge: (CloudLibrarySnapshot) async throws -> Int,
        progress: (String) async -> Void = { _ in }
    ) async throws -> DropboxMergeResult {
        try Task.checkCancellation()
        var accumulated = try await localSnapshot()
        _ = try accumulated.encoded() // Reject an invalid local export before any cloud write.
        for attempt in 0..<3 {
            try Task.checkCancellation()
            await progress(attempt == 0 ? "Reading the Dropbox game repository…" : "Dropbox changed; merging the latest games…")
            let downloaded = try await remote.download()
            try Task.checkCancellation()
            let cloud = try downloaded.map { try CloudLibrarySnapshot.decode($0.data) } ?? CloudLibrarySnapshot()
            // Include games saved or edited while the download was in flight.
            let local = try await localSnapshot()
            if accumulated != local { accumulated = try accumulated.merged(with: local) }
            if accumulated != cloud { accumulated = try accumulated.merged(with: cloud) }
            let requiresUpload = downloaded == nil || accumulated != cloud
            if requiresUpload {
                let payload = try accumulated.encoded()
                try Task.checkCancellation()
                await progress("Saving merged games to Dropbox…")
                do { try await remote.upload(payload, replacing: downloaded?.revision) }
                catch DropboxAPIError.conflict {
                    if attempt == 2 { throw DropboxMergeError.busyRepository }
                    continue
                }
            } else {
                try Task.checkCancellation()
            }

            // Once Dropbox accepted the union, complete the additive local
            // transaction even if the user cancelled just after the response.
            await progress("Adding Dropbox games to this Mac…")
            let addedLocally: Int
            do { addedLocally = try await localMerge(accumulated) }
            catch { throw DropboxMergeError.cloudSavedLocalFailed(error.localizedDescription) }
            let current: CloudLibrarySnapshot
            do { current = try await localSnapshot() }
            catch { throw DropboxMergeError.cloudSavedLocalVerificationFailed(error.localizedDescription) }
            let cloudIDs = Set(accumulated.games.map(\.fingerprint))
            let previousCloudIDs = Set(cloud.games.map(\.fingerprint))
            let hasPendingChanges = !Set(current.games.map(\.fingerprint)).isSubset(of: cloudIDs)
                || !Set(current.imports.map(\.id)).isSubset(of: Set(accumulated.imports.map(\.id)))
            return DropboxMergeResult(
                addedLocally: addedLocally,
                addedToCloud: cloudIDs.subtracting(previousCloudIDs).count,
                totalCloudGames: cloudIDs.count,
                cloudCreated: downloaded == nil,
                localChangesPending: hasPendingChanges
            )
        }
        throw DropboxMergeError.busyRepository
    }
}

@MainActor
final class DropboxSync: ObservableObject {
    @Published private(set) var isMerging = false
    @Published private(set) var status = "Merge this Mac’s saved games with your Dropbox repository."
    @Published private(set) var error: String?
    @Published private(set) var lastResult: DropboxMergeResult?
    private let library: GameLibrary
    private let remote: any DropboxRemoteStore
    private var mergeTask: Task<Void, Never>?

    init(library: GameLibrary, tokenProvider: @escaping @MainActor () async throws -> String) {
        self.library = library
        self.remote = DropboxClient(tokenProvider: tokenProvider)
    }

    init(library: GameLibrary, remote: any DropboxRemoteStore) {
        self.library = library
        self.remote = remote
    }

    func startMerge() {
        guard !isMerging else { return }
        isMerging = true
        error = nil
        lastResult = nil
        status = "Preparing local games…"
        let library = self.library
        let remote = self.remote
        mergeTask = Task {
            defer { isMerging = false; mergeTask = nil }
            do {
                let result = try await DropboxMergeOperation.run(
                    remote: remote,
                    localSnapshot: {
                        try await Task.detached(priority: .userInitiated) { try library.cloudSnapshot() }.value
                    },
                    localMerge: { snapshot in
                        try await Task.detached(priority: .userInitiated) { try library.mergeCloudSnapshot(snapshot) }.value
                    },
                    progress: { [weak self] text in await MainActor.run { self?.status = text } }
                )
                lastResult = result
                status = result.message
            } catch is CancellationError {
                status = "Merge cancelled. Games already saved to Dropbox are kept; merge again to reconcile."
            } catch {
                self.error = error.localizedDescription
                status = "Merge needs attention."
            }
        }
    }

    func cancel() {
        guard isMerging else { return }
        status = "Stopping the merge…"
        mergeTask?.cancel()
    }
}
