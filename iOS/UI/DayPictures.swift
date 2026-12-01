import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Core
import StintData

/// The two shareable pictures (spec 2026-11-30 §6): fixed text sizes, 390 pt wide, as tall as the content.
struct DayPicture<Content: View>: View {
    let date: Date
    let ground: Color
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                Spacer()
                Text("Stint")
            }
            .font(.stintFixed(17, .semibold))
            content
        }
        .padding(24).frame(width: 390, alignment: .leading)
        .foregroundStyle(Theme.ink).background(ground)
        .environment(\.dynamicTypeSize, .large).environment(\.colorScheme, .light)
    }
}

/// A project on the left, its tasks on the right.
private struct PictureGroup: View {
    let name: String
    let tasks: [String]
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if !name.isEmpty { Text(name).font(.stintFixed(17, .bold)).frame(width: 110, alignment: .leading).padding(.trailing, 8) }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(tasks.enumerated()), id: \.offset) { Text($0.element).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.stintFixed(17)).padding(.vertical, 10)
        .overlay(alignment: .top) { Rule() }
    }
}

struct GoalsPicture: View {
    let date: Date
    let tasks: [TaskItem]
    let names: Bool

    /// Tasks by project, in plan order.
    private var groups: [(name: String, tasks: [String])] {
        let shown = tasks.prefix(Rundown.maxTasks)
        guard names else { return [("", shown.map(\.title))] }
        var out: [(name: String, tasks: [String])] = []
        for t in shown {
            let n = t.project?.name ?? ""
            if let i = out.firstIndex(where: { $0.name == n }) { out[i].tasks.append(t.title) } else { out.append((n, [t.title])) }
        }
        return out
    }

    var body: some View {
        DayPicture(date: date, ground: Theme.paper) {
            DialFigure(text: "\(tasks.count)", size: 200).padding(.top, 8)
            Text(tasks.count == 1 ? "task today" : "tasks today").font(.stintFixed(26, .bold)).padding(.bottom, 18)
            ForEach(Array(groups.enumerated()), id: \.offset) { PictureGroup(name: $0.element.name, tasks: $0.element.tasks) }
            if tasks.count > Rundown.maxTasks { PictureGroup(name: "", tasks: ["and \(tasks.count - Rundown.maxTasks) more"]) }
        }
    }
}

struct RundownPicture: View {
    let date: Date
    let rundown: Rundown
    let line: DayLine
    let names: Bool

    var body: some View {
        let count = "\(rundown.doneCount) \(rundown.doneCount == 1 ? "task" : "tasks") done"
        DayPicture(date: date, ground: Theme.signal) {
            DialFigure(text: rundown.showsTime ? spentText(rundown.totalSec) : "\(rundown.doneCount)", size: rundown.showsTime ? 128 : 200).padding(.top, 8)
            Text(rundown.showsTime ? "focused, \(count)" : count).font(.stintFixed(26, .bold)).padding(.bottom, 18)
            if rundown.showsTime { DayLineBar(line: line, height: 22, ticks: false).padding(.bottom, 24) }
            if names {
                ForEach(rundown.groups) { g in PictureGroup(name: g.sec >= 60 ? "\(g.name)\n\(spentText(g.sec))" : g.name, tasks: g.tasks) }
            } else if !rundown.titles.isEmpty {
                PictureGroup(name: "", tasks: rundown.titles)
            }
            if rundown.more > 0 { PictureGroup(name: "", tasks: ["and \(rundown.more) more"]) }
        }
    }
}

/// Preview, "Project names" switch and Share button, used by both ends of the day.
struct SharePicture<Picture: View>: View {
    let title: String
    /// Remembered separately for each picture.
    let namesKey: String
    let dismissTitle: String
    let close: () -> Void
    let picture: (Bool) -> Picture
    @AppStorage private var names: Bool

    init(title: String, namesKey: String, dismissTitle: String, close: @escaping () -> Void, @ViewBuilder picture: @escaping (Bool) -> Picture) {
        self.title = title; self.namesKey = namesKey; self.dismissTitle = dismissTitle; self.close = close; self.picture = picture
        _names = AppStorage(wrappedValue: true, namesKey)
    }

    var body: some View {
        let image = render()
        VStack(spacing: 0) {
            TopRow(title: title, leave: dismissTitle, close: close) { EmptyView() }
            ScrollView {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit().border(Theme.line)
                        .accessibilityLabel("Preview of the picture").padding(16)
                } else {
                    Text("Couldn’t make the picture. Close this and try again.").foregroundStyle(Theme.error).padding(16)
                }
            }
            VStack(spacing: 12) {
                Toggle("Project names", isOn: $names).tint(Theme.ink)
                Button("Share picture") { if let image { share(image) } }
                    .buttonStyle(BlockStyle(filled: true, height: 52)).disabled(image == nil)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Theme.paper).overlay(alignment: .top) { Rule() }
        }
        .background(Theme.paper.ignoresSafeArea())
    }

    /// Not `ShareLink`: it never says whether the picture was shared, and this screen closes once it was.
    @MainActor private func share(_ image: UIImage) {
        guard let png = image.pngData() else { return }
        let item = NSItemProvider()
        item.suggestedName = "Stint"
        item.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { $0(png, nil); return nil }
        let items = UIActivityItemsConfiguration(itemProviders: [item])
        items.metadataProvider = { [title] in $0 == .title ? title : nil }
        items.previewProvider = { _, _, _ in NSItemProvider(object: image) }
        let sheet = UIActivityViewController(activityItemsConfiguration: items)
        // Backing out of one app reports not completed: stay, so another can be picked.
        sheet.completionWithItemsHandler = { _, completed, _, _ in if completed { close() } }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var top = (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.keyWindow?.rootViewController
        while let next = top?.presentedViewController { top = next }
        top?.present(sheet, animated: true)
    }

    @MainActor private func render() -> UIImage? {
        let r = ImageRenderer(content: picture(names))
        r.scale = 3
        r.isOpaque = true
        return r.uiImage
    }
}
