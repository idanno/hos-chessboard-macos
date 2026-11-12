import SwiftUI

@MainActor
struct DropboxLibraryPane: View {
    @ObservedObject var library: GameLibrary
    @ObservedObject var auth: DropboxAuth
    @ObservedObject var sync: DropboxSync
    @Environment(\.dismiss) private var dismiss
    @ViewState private var appKey: String
    @ViewState private var showingSetup: Bool
    @ViewState private var connectionError: String?

    init(library: GameLibrary, auth: DropboxAuth, sync: DropboxSync) {
        self.library = library
        self.auth = auth
        self.sync = sync
        _appKey = ViewState(initialValue: auth.configuredAppKey)
        _showingSetup = ViewState(initialValue: auth.configuredAppKey.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Label("Dropbox game library", systemImage: "cloud")
                    .font(.system(size: 23, weight: .semibold, design: .serif))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Keep a shared copy of your saved games across your devices using the same Dropbox account.")
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Image(systemName: auth.isConnected ? "checkmark.circle.fill" : "person.crop.circle")
                    .foregroundStyle(auth.isConnected ? Color.green : Color.secondary)
                Text(auth.isConnected ? "Dropbox connected" : "Dropbox not connected").fontWeight(.medium)
                Spacer()
                if auth.isConnected {
                    Button("Disconnect") {
                        connectionError = nil
                        do { try auth.disconnect() }
                        catch { connectionError = error.localizedDescription }
                    }.disabled(sync.isMerging)
                } else {
                    Button(auth.isSigningIn ? "Connecting…" : "Connect Dropbox…") {
                        connectionError = nil
                        Task {
                            do { try await auth.signIn(appKey: appKey) }
                            catch { connectionError = error.localizedDescription }
                        }
                    }
                    .disabled(sync.isMerging || auth.isSigningIn || appKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("dropbox-connect")
                }
            }
            if auth.isSigningIn {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(auth.status).font(.callout).foregroundStyle(.secondary)
                }
            }
            if !auth.isConnected {
                DisclosureGroup("Dropbox app setup", isExpanded: $showingSetup) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Use the same Dropbox app key on each device. Sign-in opens Dropbox in your browser.")
                            .font(.callout).foregroundStyle(.secondary)
                        TextField("Dropbox app key", text: $appKey)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("dropbox-app-key")
                        Text("For a new Dropbox app, choose App folder access and enable files.content.read and files.content.write. Register this redirect URI:")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(DropboxPKCE.redirectURI)
                            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        Link("Open Dropbox App Console", destination: URL(string: "https://www.dropbox.com/developers/apps")!)
                    }.padding(.top, 8)
                }.disabled(auth.isSigningIn || sync.isMerging)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("\(library.entries.count) saved games on this device").fontWeight(.medium)
                Text("Merge adds games in both directions, skips exact duplicates, and keeps differing versions. Existing games and original PGN imports are preserved.")
                Text("Save your current recording to the game library first to include it.")
                    .font(.callout).foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Merge with Dropbox") { sync.startMerge() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!auth.isConnected || sync.isMerging || auth.isSigningIn || library.importing)
                    .accessibilityIdentifier("dropbox-merge")
                if sync.isMerging {
                    ProgressView().controlSize(.small)
                    Button("Cancel merge") { sync.cancel() }
                }
                Spacer()
            }
            if auth.isConnected || sync.isMerging {
                Text(sync.status).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if let error = connectionError ?? sync.error {
                Text(error).font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .padding(24)
        #if os(macOS)
        .frame(width: 570)
        #else
        .frame(maxWidth: .infinity)
        #endif
        .foregroundStyle(boardInk)
    }
}
