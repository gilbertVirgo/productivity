import SwiftUI

enum Cover: String, Identifiable { case plan, windDown; var id: String { rawValue } }

/// One main screen (spec 2026-11-27 §5): the board. Progress and Settings are sheets; planning and wind-down are
/// full-screen covers.
struct RootView: View {
    @Environment(PhoneSync.self) private var sync
    @Environment(Pings.self) private var pings
    @State private var cover: Cover?
    @State private var sheet: BoardSheet?
    private var signedIn: Bool { if case .signedIn = sync.state { true } else { false } }
    /// A ping waits while someone is dictating, or mid-project.
    private var waits: Bool { pings.busy || sheet == .dictate || sheet == .newProject }

    var body: some View {
        content
            .onChange(of: signedIn, initial: true) { was, now in
                // Launch starts signed out until the session resumes: only a real sign-out clears the pings.
                if now { pings.start() } else if was { pings.stop(); cover = nil; sheet = nil }
            }
            .task(id: Trigger(route: pings.route, ready: signedIn && !waits)) { await follow() }
    }

    private struct Trigger: Equatable { var route: Ping?; var ready: Bool }

    private func follow() async {
        guard let ping = pings.route, signedIn, !waits else { return }
        let want: Cover = ping == .morning ? .plan : .windDown
        if cover != want {
            if cover != nil || sheet != nil {
                cover = nil; sheet = nil
                // ponytail: SwiftUI drops a presentation made mid-dismissal; a fixed wait outlasts the animation
                try? await Task.sleep(for: .milliseconds(800))
                guard !Task.isCancelled else { return }
            }
            cover = want
        }
        pings.route = nil
    }

    @ViewBuilder private var content: some View {
        if signedIn {
            BoardView(cover: $cover, sheet: $sheet)
                .fullScreenCover(item: $cover) { c in
                    switch c {
                    case .plan: PlanDayView(close: { cover = nil })
                    case .windDown: WindDownView(close: { cover = nil })
                    }
                }
        } else { SignInView() }
    }
}
