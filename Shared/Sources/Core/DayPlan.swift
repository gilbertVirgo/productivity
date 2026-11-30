import Foundation

/// Today's plan (spec 2026-11-30 §3). Phone-only: it says which cards were planned, the cards themselves sync.
public struct DayPlan: Codable, Equatable, Sendable {
    public var day: String
    public var taskIDs: [UUID]
    public var skipped: Bool
    public var finished: Bool

    public init(day: String, taskIDs: [UUID] = [], skipped: Bool = false, finished: Bool = false) {
        self.day = day; self.taskIDs = taskIDs; self.skipped = skipped; self.finished = finished
    }

    public static let defaultsKey = "dayPlan"

    /// Local `yyyy-MM-dd`.
    public static func key(_ now: Date, calendar: PeriodCalendar) -> String {
        let c = calendar.calendar.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    /// The stored plan if it is for `now`'s day, else a blank one.
    public static func today(_ stored: DayPlan?, now: Date, calendar: PeriodCalendar) -> DayPlan {
        let k = key(now, calendar: calendar)
        return stored?.day == k ? stored! : DayPlan(day: k)
    }

    public var isPlanned: Bool { !taskIDs.isEmpty }
    /// The board asks for a plan until there is one, it was skipped, or the day is wrapped up.
    public var asks: Bool { !isPlanned && !skipped && !finished }
}

/// Colours on the pictures' dark ground (spec §6).
public enum PictureColor {
    public static let ground: UInt32 = 0x0B2545

    static func luminance(_ c: UInt32) -> Double {
        func ch(_ s: UInt32) -> Double {
            let v = Double((c >> s) & 0xFF) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * ch(16) + 0.7152 * ch(8) + 0.0722 * ch(0)
    }

    static func contrast(_ c: UInt32) -> Double {
        let a = luminance(c), b = luminance(ground)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// `hex` mixed towards white until it reaches 4.5:1 on the ground.
    public static func readable(_ hex: String) -> String {
        var s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        let base = UInt32(s, radix: 16) ?? 0xFFFFFF
        var out = base
        for step in 0...20 {
            let t = Double(step) / 20
            out = [16, 8, 0].reduce(UInt32(0)) { acc, shift in
                let v = Double((base >> UInt32(shift)) & 0xFF)
                return acc | UInt32((v + (255 - v) * t).rounded()) << UInt32(shift)
            }
            if contrast(out) >= 4.5 { break }
        }
        return String(format: "#%06X", out)
    }
}
