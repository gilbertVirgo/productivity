import SwiftUI
import UIKit
import CoreTransferable
import UniformTypeIdentifiers
import Core
import StintData

/// The two shareable pictures (spec 2026-11-30 §6): fixed dark look and text sizes, 390 pt wide, as tall as the content.
struct DayPicture<Content: View>: View {
    let date: Date
    @ViewBuilder let content: Content
    static var soft: Color { Color(hex: "#C5D3E5") }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text(date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                Spacer()
                Text("Stint").bold()
            }
            .font(.system(size: 15)).foregroundStyle(Self.soft)
            content
        }
        .padding(24).frame(width: 390, alignment: .leading)
        .foregroundStyle(.white).background(Color(hex: "#0B2545"))
        .environment(\.dynamicTypeSize, .large).environment(\.colorScheme, .dark)
    }
}

private func onDark(_ hex: String) -> Color { Color(hex: PictureColor.readable(hex)) }

struct GoalsPicture: View {
    let date: Date
    let tasks: [TaskItem]
    let names: Bool

    var body: some View {
        let shown = tasks.prefix(Rundown.maxTasks)
        DayPicture(date: date) {
            Text("Today I’m doing \(tasks.count) \(tasks.count == 1 ? "thing" : "things")").font(.system(size: 40, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 14) {
                ForEach(shown) { t in
                    let c = names ? onDark(t.project?.colorHex ?? "#FFFFFF") : DayPicture<EmptyView>.soft
                    HStack(alignment: .top, spacing: 12) {
                        Circle().strokeBorder(c, lineWidth: 2).frame(width: 18, height: 18).padding(.top, 2)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.title).font(.system(size: 17)).fixedSize(horizontal: false, vertical: true)
                            if names, let n = t.project?.name { Text(n).font(.system(size: 13)).foregroundStyle(c) }
                        }
                    }
                }
                if tasks.count > shown.count { Text("and \(tasks.count - shown.count) more").font(.system(size: 17)).foregroundStyle(DayPicture<EmptyView>.soft) }
            }
        }
    }
}

struct RundownPicture: View {
    let date: Date
    let rundown: Rundown
    let names: Bool

    var body: some View {
        let count = "\(rundown.doneCount) \(rundown.doneCount == 1 ? "task" : "tasks") done"
        DayPicture(date: date) {
            VStack(alignment: .leading, spacing: 0) {
                Text(rundown.showsTime ? spokenTime(rundown.totalSec) : count).font(.system(size: rundown.showsTime ? 56 : 40, weight: .bold))
                if rundown.showsTime { Text("focused, \(count)").font(.system(size: 17)).foregroundStyle(DayPicture<EmptyView>.soft) }
            }
            if rundown.showsTime { bar }
            VStack(alignment: .leading, spacing: 12) {
                if names {
                    ForEach(rundown.groups) { g in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(g.sec >= 60 ? "\(g.name), \(spokenTime(g.sec))" : g.name).bold().foregroundStyle(onDark(g.colorHex))
                            ForEach(Array(g.tasks.enumerated()), id: \.offset) { Text($0.element).fixedSize(horizontal: false, vertical: true) }
                        }
                    }
                } else {
                    ForEach(Array(rundown.titles.enumerated()), id: \.offset) { Text($0.element).fixedSize(horizontal: false, vertical: true) }
                }
                if rundown.more > 0 { Text("and \(rundown.more) more").foregroundStyle(DayPicture<EmptyView>.soft) }
            }
            .font(.system(size: 16))
        }
    }

    private var bar: some View {
        let parts = rundown.groups.filter { $0.sec >= 60 }
        let total = CGFloat(max(1, parts.reduce(0) { $0 + $1.sec }))
        let room = 342 - 3 * CGFloat(max(0, parts.count - 1))
        return HStack(spacing: 3) {
            ForEach(parts) { g in
                RoundedRectangle(cornerRadius: 4).fill(onDark(g.colorHex)).frame(width: max(1, room * CGFloat(g.sec) / total), height: 14)
            }
        }
    }
}

struct PNGFile: Transferable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { $0.data }.suggestedFileName("Stint.png")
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
    @Environment(\.displayScale) private var scale

    init(title: String, namesKey: String, dismissTitle: String, close: @escaping () -> Void, @ViewBuilder picture: @escaping (Bool) -> Picture) {
        self.title = title; self.namesKey = namesKey; self.dismissTitle = dismissTitle; self.close = close; self.picture = picture
        _names = AppStorage(wrappedValue: true, namesKey)
    }

    var body: some View {
        let image = render()
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 20))
                            .accessibilityLabel("Preview of the picture")
                    } else {
                        Text("Couldn’t make the picture. Close this and try again.").foregroundStyle(Theme.warn)
                    }
                    Toggle("Project names", isOn: $names)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(title)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 4) {
                    let file = PNGFile(data: image?.pngData() ?? Data())
                    ShareLink(item: file, preview: SharePreview(title, image: file)) {
                        Text("Share picture").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.borderedProminent).disabled(image == nil)
                    Button(dismissTitle, action: close).frame(minHeight: 44)
                }
                .padding(.horizontal, 16).padding(.top, 8).background(.bar)
            }
        }
    }

    @MainActor private func render() -> UIImage? {
        let r = ImageRenderer(content: picture(names))
        r.scale = 3
        r.isOpaque = true
        return r.uiImage
    }
}
