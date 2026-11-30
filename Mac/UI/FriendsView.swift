import SwiftUI
import StintData

/// Spec §6.10: one revocable link per friend. Links live on the server only (they need the account anyway).
struct FriendsView: View {
    @Environment(SyncCoordinator.self) private var sync
    @State private var links: [ShareLinkRow] = []
    @State private var label = ""
    @State private var error: String?
    @State private var busy = false
    @State private var revoking: ShareLinkRow?

    private var signedIn: Bool { if case .signedIn = sync.state { true } else { false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Friends").font(.stint(26, .bold)).accessibilityAddTraits(.isHeader)
            if !signedIn {
                Text("Sign in under Account to share your goals with friends.")
            } else {
                Text("Friends see only the projects you share, by the name you give them, with this week’s goals and last week’s results. Never project names, tasks, apps or websites.")
                    .foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 0) {
                    ForEach(Array(links.enumerated()), id: \.element.id) { i, link in
                        Row(i == 0 ? "Links" : "", opens: i == 0) {
                            Text(link.friendLabel.isEmpty ? "Unnamed link" : link.friendLabel)
                            Text("Made \(link.createdAt.formatted(date: .abbreviated, time: .omitted))").font(.stint(13)).foregroundStyle(Theme.soft)
                        } value: {
                            HStack(spacing: 14) {
                                if let url = sync.shareURL(link) {
                                    ShareLink(item: url) { Text("Share") }
                                    Button("Copy") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                                    }
                                }
                                Button("Revoke") { revoking = link }.buttonStyle(WordStyle(size: 15, color: Theme.error, height: 20))
                            }
                            .buttonStyle(WordStyle(size: 15, height: 20))
                        }
                    }
                    Row("New link", opens: true) {
                        TextField("Who is it for?", text: $label, prompt: Text("Who is it for? Only you see this").foregroundStyle(Theme.soft))
                            .onSubmit { Task { await create() } }
                    } value: {
                        Button("Make link") { Task { await create() } }.buttonStyle(WordStyle(size: 15, height: 20)).disabled(busy)
                    }
                }
                if let error { Text(error).foregroundStyle(Theme.error) }
            }
        }
        .task(id: signedIn) { await load() }
        .confirmationDialog("Revoke this link?", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
                            presenting: revoking) { link in
            Button("Revoke", role: .destructive) { Task { await revoke(link) } }
        } message: { _ in
            Text("Anyone with it will see \u{201C}This link isn’t active.\u{201D} You can make a new one later.")
        }
    }

    private func load() async {
        guard signedIn else { links = []; return }
        do { links = try await sync.shareLinks(); error = nil } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func create() async {
        busy = true; defer { busy = false }
        do { links.append(try await sync.createShareLink(label: label)); label = ""; error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func revoke(_ link: ShareLinkRow) async {
        do { try await sync.revokeShareLink(link); links.removeAll { $0.id == link.id }; error = nil }
        catch { self.error = error.localizedDescription }
    }
}
