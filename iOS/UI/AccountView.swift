import SwiftUI

/// Settings › Account.
struct AccountSection: View {
    @Environment(PhoneSync.self) private var sync
    @State private var confirmSignOut = false
    @State private var unsynced = 0

    var body: some View {
        VStack(spacing: 0) {
            Heading("Account")
            if case .signedIn(let email) = sync.state {
                Row("Email", opens: true, bold: false) { Text(email).lineLimit(1).truncationMode(.middle) } value: {
                    Button("Sign out") { Task { unsynced = await sync.flushForSignOut(); confirmSignOut = true } }
                        .buttonStyle(WordStyle(color: Theme.error, height: 24))
                }
            }
            Row(sync.lastError == nil ? "Synced" : "Not synced") {
                if let e = sync.lastError { Text(e).font(.stint(15)).foregroundStyle(Theme.error) }
                else { Text(sync.lastSync.map { Date.now.timeIntervalSince($0) < 60 ? "Just now" : $0.formatted(.relative(presentation: .named)) } ?? "Not yet") }
            } value: {
                Button("Sync now") { Task { await sync.refresh() } }.buttonStyle(WordStyle(height: 24))
            }
        }
        .confirmationDialog(unsynced > 0 ? "\(unsynced) changes haven’t synced yet and will be lost. Sign out anyway?"
                                       : "Signing out removes Stint data from this iPhone. It stays in your account.",
                            isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await sync.signOut() } }
        }
    }
}
