import SwiftUI

enum ProjectSymbols {
    /// Spec 2026-11-26 §6.4.
    static let all = ["building.columns", "briefcase", "book", "hammer", "paintbrush", "laptopcomputer", "music.note", "cross",
                      "house", "graduationcap", "camera", "chart.bar", "doc.text", "envelope", "globe", "heart", "leaf",
                      "lightbulb", "megaphone", "person.2", "star", "terminal", "timer", "wrench"]
}

struct IconPicker: View {
    @Binding var selection: String?
    #if os(macOS)
    private let cellSize: CGFloat = 36
    #else
    private let cellSize: CGFloat = 48
    #endif

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: cellSize), spacing: 8)], alignment: .leading, spacing: 8) {
            cell(nil)
            ForEach(ProjectSymbols.all, id: \.self) { cell($0) }
        }
    }

    private func cell(_ name: String?) -> some View {
        let on = selection == name
        return Button { selection = name } label: {
            Group {
                if let name { Image(systemName: name).font(.system(size: 17, weight: .medium)) } else { Text("Aa").font(.stintFixed(15, .bold)) }
            }
            .frame(maxWidth: .infinity, minHeight: cellSize)
            .foregroundStyle(on ? Theme.paper : Theme.ink)
            .background(on ? Theme.ink : Theme.paper)
            .overlay(Rectangle().strokeBorder(on ? Theme.ink : Theme.line, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name ?? "Initials").accessibilityAddTraits(on ? .isSelected : [])
    }
}
