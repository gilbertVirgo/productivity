import SwiftUI
import SwiftData
import StintData

/// "Christian Heritage" → "CH". Used when a project has no icon.
func initials(_ name: String) -> String {
    String(name.split(separator: " ").prefix(2).compactMap(\.first)).uppercased()
}

/// A project's SF Symbol (or initials), in ink.
struct ProjectIcon: View {
    let name: String
    let icon: String?
    var size: CGFloat = 17

    var body: some View {
        Group {
            if let icon { Image(systemName: icon).font(.system(size: size, weight: .semibold)) }
            else { Text(initials(name)).font(.stintFixed(size * 0.85, .bold)) }
        }
        .foregroundStyle(Theme.ink)
        .accessibilityHidden(true)
    }
}

extension Project {
    /// Menu bar / chip name: the short name, else the name cut to 12 characters.
    var menuTitle: String {
        if let s = shortName?.trimmingCharacters(in: .whitespaces), !s.isEmpty { return s }
        return name.count > 12 ? String(name.prefix(11)) + "…" : name
    }

    /// A new project with the next default colour and share alias. The caller saves.
    static func makeNew(in ctx: ModelContext, now: Date = .now) -> Project {
        let total = (try? ctx.fetchCount(FetchDescriptor<Project>())) ?? 0
        let p = Project(name: "Untitled", shareAlias: "Project \(total + 1)", colorHex: ProjectColor.all[total % ProjectColor.all.count], now: now)
        ctx.insert(p)
        return p
    }
}
