import SwiftUI

/// The one large thing on a screen (DESIGN.md). Ground says the state; the words always say it too.
struct Dial<Actions: View>: View {
    enum Tone {
        case signal, paper, grey, ink
        var ground: Color { switch self { case .signal: Theme.signal; case .paper: Theme.paper; case .grey: Theme.grey; case .ink: Theme.ink } }
        var figure: Color { self == .ink ? Theme.signal : Theme.ink }
    }

    let tone: Tone
    let left: String
    let right: String
    let figure: String
    let task: String
    var note: String?
    /// What pressing `right` does.
    var onRight: (() -> Void)?
    var size: CGFloat = 176
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(left).lineLimit(1)
                Spacer(minLength: 0)
                if let onRight {
                    Button(action: onRight) { Text(right).underline().lineLimit(1) }.buttonStyle(.plain).layoutPriority(1)
                        .contentShape(Rectangle().inset(by: -12)).accessibilityHint("Change when this stint started")
                } else { Text(right).lineLimit(1).layoutPriority(1) }
            }
            .font(.stint(17, .semibold))
            DialFigure(text: figure, size: size)
            Text(task).font(.stint(21, .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            if let note { Text(note).font(.stint(15)).padding(.top, 4).fixedSize(horizontal: false, vertical: true) }
            if Actions.self != EmptyView.self { HStack(spacing: 8) { actions }.padding(.top, 12) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(tone.figure)
        .background(tone.ground, ignoresSafeAreaEdges: [])
        .overlay(alignment: .bottom) { if tone == .paper { Rule() } }
        .environment(\.dialTone, DialColors(figure: tone.figure, ground: tone.ground))
        .animation(.easeOut(duration: 0.12), value: left)
        .accessibilityElement(children: .contain)
    }
}

extension Dial where Actions == EmptyView {
    init(tone: Tone, left: String, right: String, figure: String, task: String, note: String? = nil, size: CGFloat = 124) {
        self.init(tone: tone, left: left, right: right, figure: figure, task: task, note: note, size: size) { EmptyView() }
    }
}

/// One line of figures that shrinks to its width, with the face's empty space above and below taken out.
struct DialFigure: View {
    let text: String
    let size: CGFloat
    var body: some View {
        Text(text).font(.dial(size)).tracking(size * -0.02)
            .lineLimit(1).minimumScaleFactor(0.3)
            .frame(height: size * 1.12)
            .padding(.vertical, size * -0.1)
            .padding(.leading, size * -0.02)
            .frame(maxWidth: .infinity, alignment: .leading)
            .transaction { $0.animation = nil }
    }
}

struct DialColors: Equatable { var figure = Theme.ink, ground = Theme.paper }
private struct DialToneKey: EnvironmentKey { static let defaultValue = DialColors() }
extension EnvironmentValues { var dialTone: DialColors { get { self[DialToneKey.self] } set { self[DialToneKey.self] = newValue } } }

/// Square button, ink fill or 2 pt outline, as wide as it's given. Takes the dial's colours when it's on one.
struct BlockStyle: ButtonStyle {
    var filled = false
    var fills = true
    #if os(macOS)
    var height: CGFloat = 34
    #else
    var height: CGFloat = 48
    #endif

    func makeBody(configuration: Configuration) -> some View { Face(style: self, configuration: configuration) }

    private struct Face: View {
        let style: BlockStyle
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @Environment(\.dialTone) private var tone
        var body: some View {
            configuration.label
                .font(.stint(style.height < 44 ? 15 : 17, .semibold)).lineLimit(1).minimumScaleFactor(0.6)
                .padding(.horizontal, 10)
                .frame(maxWidth: style.fills ? .infinity : nil, minHeight: style.height)
                .foregroundStyle(!enabled && style.filled ? Theme.soft : style.filled ? tone.ground : tone.figure)
                .background(!enabled && style.filled ? Theme.grey : style.filled ? tone.figure : .clear)
                .overlay(Rectangle().strokeBorder(!enabled && style.filled ? Theme.soft : tone.figure, lineWidth: 2))
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.7 : enabled || style.filled ? 1 : 0.4)
        }
    }
}

/// How a pressable thing shows it can be pressed (DESIGN.md, "If it can be pressed, it shows it").
enum Cue {
    /// Does something: the word is underlined.
    case underline
    /// Offers a choice: up and down chevrons after the value.
    case choice
    /// Opens a screen or pane: a right chevron.
    case opens
    /// The current-section switches (Day, Week): bold says which is current.
    case none

    var symbol: String? {
        switch self {
        case .choice: "chevron.up.chevron.down"
        case .opens: "chevron.right"
        case .underline, .none: nil
        }
    }
}

/// The chevron after a value. Decoration: VoiceOver reads the control, not this.
struct Chevron: View {
    let symbol: String
    var size: CGFloat = 15
    var color = Theme.ink
    init(_ symbol: String, size: CGFloat = 15, color: Color = Theme.ink) { self.symbol = symbol; self.size = size; self.color = color }
    /// Shows or hides rows: down while they are hidden, up while they show.
    static func more(_ open: Bool, size: CGFloat = 15) -> Chevron { Chevron(open ? "chevron.up" : "chevron.down", size: size) }
    static func opens(size: CGFloat = 15) -> Chevron { Chevron(Cue.opens.symbol!, size: size) }
    static func choice(size: CGFloat = 15, color: Color = Theme.ink) -> Chevron { Chevron(Cue.choice.symbol!, size: size, color: color) }

    var body: some View {
        Image(systemName: symbol).font(.stint(size, .semibold)).imageScale(.small).foregroundStyle(color).accessibilityHidden(true)
    }
}

/// A word you can press: no box, full touch height. Underlined by default; `cue` puts a chevron after it instead,
/// or nothing for the section switches.
struct WordStyle: ButtonStyle {
    var weight = Font.Weight.semibold
    var size: CGFloat = 17
    var color = Theme.ink
    #if os(macOS)
    var height: CGFloat = 32
    #else
    var height: CGFloat = 44
    #endif
    var cue = Cue.underline
    func makeBody(configuration: Configuration) -> some View { Face(style: self, configuration: configuration) }

    private struct Face: View {
        let style: WordStyle
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                configuration.label.underline(style.cue == .underline)
                if let s = style.cue.symbol { Chevron(s, size: style.size, color: style.color) }
            }
            .font(.stint(style.size, style.weight)).foregroundStyle(style.color)
            .frame(minHeight: style.height).contentShape(Rectangle())
            .opacity(enabled ? configuration.isPressed ? 0.6 : 1 : 0.4)
        }
    }
}

/// 2 pt ink opens a group.
struct Rule: View {
    var body: some View { Theme.ink.frame(height: 2).accessibilityHidden(true) }
}

struct Heading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.stint(21, .bold)).padding(.bottom, 6).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The two columns everything shares: a 92 pt label, then content, then an optional value on the right.
/// `opens` draws the group's 2 pt line, or with `thin` a full-width 1 pt line (the phone's Day list);
/// other rows get a 1 pt line under the content column only.
struct Row<Content: View, Value: View>: View {
    let label: String
    var opens = false
    var thin = false
    var bold: Bool
    #if os(macOS)
    var size: CGFloat = 15
    var pad: CGFloat = 7
    #else
    var size: CGFloat = 17
    var pad: CGFloat = 10
    #endif
    @ViewBuilder var content: Content
    @ViewBuilder var value: Value
    @Environment(\.dynamicTypeSize) private var type

    init(_ label: String = "", opens: Bool = false, thin: Bool = false, bold: Bool? = nil, size: CGFloat? = nil,
         @ViewBuilder content: () -> Content, @ViewBuilder value: () -> Value) {
        self.label = label; self.opens = opens; self.thin = thin; self.bold = bold ?? opens
        self.content = content(); self.value = value()
        if let size { self.size = size }
    }

    var body: some View {
        let wide = type.isAccessibilitySize
        let layout = wide ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 0))
        layout {
            if !wide || !label.isEmpty {
                Text(label).font(.stint(size, bold ? .bold : .regular)).lineLimit(wide ? nil : 2).minimumScaleFactor(0.8)
                    .frame(width: wide ? nil : Theme.labelWidth - 8, alignment: .leading).padding(.trailing, 8)
            }
            VStack(alignment: .leading, spacing: 0) { content }.font(.stint(size)).frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, wide ? 0 : 12)
            value.font(.stint(size - 2)).foregroundStyle(Theme.soft).lineLimit(1)
        }
        .foregroundStyle(Theme.ink)
        .padding(.vertical, pad)
        .overlay(alignment: .top) {
            if opens { if thin { Theme.line.frame(height: 1) } else { Rule() } } else { Theme.line.frame(height: 1).padding(.leading, wide ? 0 : Theme.labelWidth) }
        }
    }
}

extension Row where Value == EmptyView {
    init(_ label: String = "", opens: Bool = false, thin: Bool = false, bold: Bool? = nil, size: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.init(label, opens: opens, thin: thin, bold: bold, size: size, content: content) { EmptyView() }
    }
}

/// Hours against a weekly goal: the same bar on a baseline as the day line.
struct GoalBar: View {
    let name: String
    let sec: Int
    let goalSec: Int?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).font(.stint(17, .bold)).lineLimit(1)
                Spacer(minLength: 12)
                Text(goalSec.map { "\(spentText(sec)) of \(goalText($0))" } ?? spentText(sec)).font(.stint(17)).lineLimit(1).layoutPriority(1)
            }
            if let g = goalSec, g > 0 { Baseline(fraction: Double(sec) / Double(g)) }
        }
        .foregroundStyle(Theme.ink)
        .accessibilityElement(children: .combine)
    }
}

struct Baseline: View {
    let fraction: Double
    var height: CGFloat = 14
    var body: some View {
        GeometryReader { g in
            Theme.ink.frame(width: g.size.width * min(1, max(0, fraction)))
        }
        .frame(height: height)
        .overlay(alignment: .trailing) { Theme.ink.frame(width: 2) }
        .padding(.bottom, 2)
        .overlay(alignment: .bottom) { Rule() }
        .accessibilityHidden(true)
    }
}
