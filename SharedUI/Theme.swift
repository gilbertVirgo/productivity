import SwiftUI

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        let v = UInt64(s, radix: 16) ?? 0
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

/// DESIGN.md. Light only.
enum Theme {
    static let ink = Color(hex: "#1B1A12")
    static let paper = Color(hex: "#FFFFFF")
    /// Yellow means tracking. Nothing else in the app uses it.
    static let signal = Color(hex: "#F5CB00")
    static let grey = Color(hex: "#E7E5DA")
    static let line = Color(hex: "#D5D2BD")
    /// Second text colour. Never on `signal`.
    static let soft = Color(hex: "#5A5843")
    static let error = Color(hex: "#B3261E")
    static let labelWidth: CGFloat = 92
}

extension Font {
    /// Archivo at one of the steps 13, 15, 17, 21, 26. Scales with Dynamic Type.
    static func stint(_ size: CGFloat = 17, _ weight: Font.Weight = .regular) -> Font {
        let style: Font.TextStyle = size < 15 ? .footnote : size < 17 ? .subheadline : size < 21 ? .body : size < 26 ? .title3 : .title2
        return .custom(stintFace(weight), size: size, relativeTo: style).monospacedDigit()
    }

    /// Fixed size, for pictures and the lock screen.
    static func stintFixed(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom(stintFace(weight), fixedSize: size).monospacedDigit()
    }

    /// The dial's figures. Fixed: the dial scales to its width only.
    static func dial(_ size: CGFloat) -> Font { .custom("ArchivoExtraCondensed-Bold", fixedSize: size).monospacedDigit() }

    private static func stintFace(_ w: Font.Weight) -> String {
        w == .bold ? "Archivo-Bold" : w == .semibold ? "Archivo-SemiBold" : "Archivo-Regular"
    }
}

/// Default project colours. Stored and synced, no longer shown.
enum ProjectColor {
    static let all = ["#0F7B6C", "#B7671F", "#6E56CF", "#2F6FB5", "#B5476A"]
}

/// A running clock: "37:10", "1:02:10".
func runningText(_ sec: Int) -> String {
    let s = max(0, sec)
    return s < 3600 ? String(format: "%d:%02d", s / 60, s % 60) : String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
}

/// Finished time: "1h 42m", "37m".
func spentText(_ sec: Int) -> String {
    let m = max(0, sec) / 60
    return m < 60 ? "\(m)m" : String(format: "%dh %02dm", m / 60, m % 60)
}

/// A goal: "16h", "1h 30m".
func goalText(_ sec: Int) -> String { sec % 3600 == 0 ? "\(sec / 3600)h" : spentText(sec) }

func clockText(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }
