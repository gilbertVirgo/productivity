import SwiftUI

struct AccountView: View {
    @Environment(SyncCoordinator.self) private var sync
    @State private var email = ""
    @State private var code = ""
    @AppStorage("displayName") private var displayName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Account").font(.stint(26, .bold)).accessibilityAddTraits(.isHeader)
            if !sync.configured {
                Text("Sync not configured").foregroundStyle(Theme.soft)
            } else {
                switch sync.state {
                case .signedOut:
                    VStack(spacing: 0) {
                        Row("Email", opens: true) { TextField("Email", text: $email, prompt: Text("you@example.com").foregroundStyle(Theme.soft)) }
                    }
                    Button("Send code") { Task { await sync.sendCode(email: email) } }
                        .buttonStyle(BlockStyle(fills: false)).disabled(email.isEmpty)
                case .signingIn:
                    VStack(spacing: 0) {
                        Row("Email", opens: true) { Text(email) }
                        Row("Code", bold: true) { TextField("Code", text: $code) }
                    }
                    HStack(spacing: 16) {
                        Button("Sign in") { Task { await sync.verify(email: email, code: code) } }
                            .buttonStyle(BlockStyle(filled: true, fills: false)).disabled(code.isEmpty)
                        Button("Use a different email") { code = ""; sync.cancelSignIn() }.buttonStyle(WordStyle(size: 15))
                    }
                case let .signedIn(mail):
                    VStack(spacing: 0) {
                        Row("Email", opens: true, bold: false) { Text(mail) }
                        Row(sync.lastError == nil ? "Synced" : "Not synced") {
                            if let e = sync.lastError { Text(e).foregroundStyle(Theme.error) }
                            else if let t = sync.lastSync { Text(t, style: .relative) + Text(" ago") }
                            else { Text("Not yet") }
                        } value: {
                            Button("Sync now") { Task { await sync.syncNow() } }.buttonStyle(WordStyle(size: 15, height: 20))
                        }
                        Row("Your name") {
                            TextField("Name friends see", text: Binding(
                                get: { displayName },
                                set: { displayName = $0; UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: "profileUpdatedAt") }),
                                      prompt: Text("Name friends see").foregroundStyle(Theme.soft))
                        }
                    }
                    Button("Sign out") { code = ""; Task { await sync.signOut() } }.buttonStyle(WordStyle(size: 15, color: Theme.error))
                }
                if case .signedIn = sync.state {} else {
                    if let e = sync.lastError { Text(e).foregroundStyle(Theme.error) }
                    #if DEBUG
                    Text("Local dev: the code is in Mailpit at http://127.0.0.1:54324").font(.stint(13)).foregroundStyle(Theme.soft)
                    #endif
                }
            }
        }
    }
}
