import Foundation

/// A break on the day's plan: grey on the timeline, tracking goes on break while it runs (spec 2026-12-15 §4.2).
/// Times are minutes from local midnight.
public struct PlanBreak: Codable, Equatable, Sendable {
    public var name: String, start: Int, minutes: Int
    public init(name: String, start: Int, minutes: Int) { self.name = name; self.start = start; self.minutes = minutes }
    public var end: Int { start + minutes }
}

/// A planned task. `task` is its id as a string, or within one reply a ref of a task that reply adds.
public struct PlanBlock: Equatable, Sendable {
    public var task: String, start: Int, minutes: Int
    public init(task: String, start: Int, minutes: Int) { self.task = task; self.start = start; self.minutes = minutes }
    public var end: Int { start + minutes }
}

/// The day's plan (spec §4): its hours, breaks and blocks, in minutes from local midnight.
public struct Plan: Equatable, Sendable {
    public var start: Int, end: Int
    public var breaks: [PlanBreak]
    public var blocks: [PlanBlock]
    public init(start: Int, end: Int, breaks: [PlanBreak] = [], blocks: [PlanBlock] = []) {
        self.start = start; self.end = end; self.breaks = breaks; self.blocks = blocks
    }

    /// Where planning starts (decision 43): the day's start, or once that has passed, the next 5 minutes from now.
    public static func firstStart(now: Int, dayStart: Int) -> Int { max(dayStart, (now + 4) / 5 * 5) }

    /// The first time from `from` where `minutes` fit between blocks and breaks: back to back (decision 36).
    public func free(minutes: Int, from: Int, skipping task: String? = nil) -> Int {
        let busy = blocks.filter { $0.task != task }.map { ($0.start, $0.end) } + breaks.map { ($0.start, $0.end) }
        var t = from
        while let hit = busy.filter({ $0.0 < t + minutes && $0.1 > t }).map(\.1).max() { t = hit }
        return t
    }

    /// Blocks that run past the day's end (decision 33).
    public var overrun: [PlanBlock] { blocks.filter { $0.end > end } }

    /// The plan after a reply's changes. Changes about tasks themselves (add, done, past time, offers) are the store's.
    /// `length`: a task's minutes when a change doesn't say (its estimate, its usual, else 30).
    public func applying(_ changes: [PlanChange], from: Int, length: (String) -> Int) -> Plan {
        var p = self
        for c in changes {
            switch c {
            case let .place(task, start, minutes):
                let m = minutes ?? p.blocks.first { $0.task == task }?.minutes ?? length(task)
                let s = start ?? p.free(minutes: m, from: from, skipping: task)
                p.blocks.removeAll { $0.task == task }
                p.blocks.append(PlanBlock(task: task, start: s, minutes: m))
            case let .setLength(task, minutes):
                if let i = p.blocks.firstIndex(where: { $0.task == task }) { p.blocks[i].minutes = minutes }
            case let .remove(task), let .done(task):
                p.blocks.removeAll { $0.task == task }
            case let .addBreak(name, start, minutes):
                p.breaks.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                p.breaks.append(PlanBreak(name: name, start: start, minutes: minutes))
            case let .removeBreak(name):
                p.breaks.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            case let .setDay(start, end):
                p.start = start; p.end = end
            case .addTask, .addPast, .removePast, .offerStart, .offerPicture:
                break
            }
        }
        p.blocks.sort { ($0.start, $0.task) < ($1.start, $1.task) }
        p.breaks.sort { $0.start < $1.start }
        return p
    }
}

/// One change in a `plan-day` reply (spec §4.2). Times of day are minutes from local midnight; spoken past ranges are
/// device-local "yyyy-MM-dd HH:mm".
public enum PlanChange: Equatable, Sendable {
    case addTask(ref: String, title: String, groupID: UUID?, newGroup: String?)
    case place(task: String, start: Int?, minutes: Int?)
    case setLength(task: String, minutes: Int)
    /// Back to Not planned.
    case remove(task: String)
    case done(task: String)
    case addBreak(name: String, start: Int, minutes: Int)
    case removeBreak(name: String)
    case setDay(start: Int, end: Int)
    /// Work already done (the old Speak's spoken past).
    case addPast(task: String, from: String, to: String)
    /// Recorded time that shouldn't count ("I forgot to stop it at 1").
    case removePast(from: String, to: String)
    /// "Start Invoice December now?" with Start and Not yet.
    case offerStart(task: String)
    /// Wind down ends by offering the day's picture.
    case offerPicture
}

extension PlanChange: Decodable {
    private enum K: String, CodingKey { case type, task, ref, title, groupID = "group_id", newGroup = "new_group", start, minutes, end, name, from, to }
    struct Unknown: Error {}
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        func s(_ k: K) throws -> String { try c.decode(String.self, forKey: k) }
        func i(_ k: K) throws -> Int { try c.decode(Int.self, forKey: k) }
        switch try s(.type) {
        case "add_task":
            self = .addTask(ref: try s(.ref), title: try s(.title), groupID: try c.decodeIfPresent(UUID.self, forKey: .groupID),
                            newGroup: try c.decodeIfPresent(String.self, forKey: .newGroup))
        case "place": self = .place(task: try s(.task), start: try c.decodeIfPresent(Int.self, forKey: .start), minutes: try c.decodeIfPresent(Int.self, forKey: .minutes))
        case "set_length": self = .setLength(task: try s(.task), minutes: try i(.minutes))
        case "remove": self = .remove(task: try s(.task))
        case "done": self = .done(task: try s(.task))
        case "add_break": self = .addBreak(name: try s(.name), start: try i(.start), minutes: try i(.minutes))
        case "remove_break": self = .removeBreak(name: try s(.name))
        case "set_day": self = .setDay(start: try i(.start), end: try i(.end))
        case "add_past": self = .addPast(task: try s(.task), from: try s(.from), to: try s(.to))
        case "remove_past": self = .removePast(from: try s(.from), to: try s(.to))
        case "offer_start": self = .offerStart(task: try s(.task))
        case "offer_picture": self = .offerPicture
        default: throw Unknown()
        }
    }
}

/// What `plan-day` answers: words to say and the changes to make. A change this build doesn't know is skipped.
public struct PlanReply: Decodable, Equatable, Sendable {
    public var say: String
    public var changes: [PlanChange]
    public init(say: String, changes: [PlanChange]) { self.say = say; self.changes = changes }
    private enum K: String, CodingKey { case say, changes }
    private struct Skip: Decodable {}
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        say = try c.decode(String.self, forKey: .say)
        var list = try c.nestedUnkeyedContainer(forKey: .changes), out: [PlanChange] = []
        while !list.isAtEnd {
            if let x = try? list.decode(PlanChange.self) { out.append(x) } else { _ = try list.decode(Skip.self) }
        }
        changes = out
    }
}

/// Thrown when planning by talking is tried without a signed-in user.
public struct NotSignedIn: LocalizedError {
    public init() {}
    public var errorDescription: String? { "Sign in to plan by talking." }
}

public enum Planned {
    /// Blocks whose time has passed, except the running task's: they go back to Not planned (decision 21).
    public static func missed(_ blocks: [(id: UUID, start: Date, minutes: Int)], running: UUID?, now: Date) -> [UUID] {
        blocks.filter { $0.id != running && $0.start.addingTimeInterval(Double($0.minutes) * 60) <= now }.map(\.id)
    }

    public enum BreakEdge: Sendable { case start, end }
    /// A planned break that began or ended since `after`: tracking goes on break, or comes back (spec §4.2). One slept
    /// through whole does nothing.
    public static func breakEdge(_ breaks: [(start: Date, minutes: Int)], after: Date, now: Date) -> BreakEdge? {
        let within = { (d: Date) in d > after && d <= now }
        if breaks.contains(where: { within($0.start) && $0.start.addingTimeInterval(Double($0.minutes) * 60) > now }) { return .start }
        return breaks.contains(where: { within($0.start.addingTimeInterval(Double($0.minutes) * 60)) && !within($0.start) }) ? .end : nil
    }

    /// Minutes from midnight of `d`'s day, and back.
    public static func minute(_ d: Date, calendar: Calendar = .current) -> Int {
        Int(d.timeIntervalSince(calendar.startOfDay(for: d)) / 60)
    }
    public static func date(_ minute: Int, day: Date, calendar: Calendar = .current) -> Date {
        calendar.startOfDay(for: day).addingTimeInterval(Double(minute) * 60)
    }

    private static func wireFormat(_ cal: Calendar) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = Calendar(identifier: .gregorian); f.timeZone = cal.timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"; f.isLenient = false
        return f
    }

    /// The device's local time, as `plan-day` reads spoken times against it.
    public static func wireNow(_ d: Date, calendar: Calendar = .current) -> String { wireFormat(calendar).string(from: d) }

    /// A spoken past range, or nil unless both ends read and the end is later.
    public static func past(_ from: String, _ to: String, calendar: Calendar = .current) -> DateInterval? {
        let f = wireFormat(calendar)
        guard let a = f.date(from: from), let b = f.date(from: to), b > a else { return nil }
        return DateInterval(start: a, end: b)
    }
}

/// Planning by conversation (spec §4.2): to plan the day, or to wind it down (decision 56).
public enum TalkMode: String, Sendable { case plan, windDown = "wind_down" }

public enum Talk {
    /// Stint's first words. `morning`: nothing is planned yet and it is before noon.
    public static func opener(_ mode: TalkMode, unfinished: [String], morning: Bool) -> String {
        switch mode {
        case .plan: return morning ? "Morning. What do you want to get done today? Ramble, I’m listening." : "What’s changed?"
        case .windDown:
            guard let last = unfinished.last else { return "Everything’s done. Anything to add before you stop?" }
            if unfinished.count == 1 { return "\(last) isn’t finished. Leave it for another day, or is it done?" }
            return "\(unfinished.dropLast().joined(separator: ", ")) and \(last) aren’t finished. Leave them for another day, or are any done?"
        }
    }

    /// Where you cut in, in words the mic heard while Stint talked (`said`: what it has said so far): the index of your first
    /// word among `heard`'s space-separated words, or nil while it is all (or may still be) Stint's own voice. You need three
    /// words of your own, with at most one of Stint's per three of yours, since the Mac's mic mishears its voice from the
    /// speakers and the recogniser repeats and revises words; small words (the, to, it…) count for neither. "Stop" or
    /// "wait" said last cuts in alone.
    public static func cutIn(_ heard: String, said: String) -> Int? {
        let s = Set(words(said))
        // Per token: nil a small word, true yours, false Stint's.
        let mine: [Bool?] = heard.split(whereSeparator: \.isWhitespace).map { t in
            let w = words(String(t)).filter { !small.contains($0) }
            return w.isEmpty ? nil : w.contains { !s.contains($0) }
        }
        if let last = heard.split(whereSeparator: \.isWhitespace).last, ["stop", "wait"].contains(words(String(last)).first ?? ""),
           !s.contains(words(String(last))[0]) { return mine.count - 1 }
        var yours = 0, stints = 0, from: Int?
        for i in mine.indices.reversed() {
            guard let m = mine[i] else { continue }
            if m { yours += 1 } else { stints += 1 }
            if yours >= 3, stints * 3 <= yours { from = i }
        }
        guard var i = from else { return nil }
        while i < mine.count, mine[i] != true { i += 1 } // start at your first own word
        return i
    }

    /// Words that end a sentence mid-thought ("…and", "um"): Stint waits longer for the rest.
    public static func trailsOff(_ heard: String) -> Bool {
        guard let last = words(heard).last else { return false }
        return ["and", "but", "so", "then", "because", "or", "um", "uh", "er", "erm", "like", "also", "with", "to", "the", "a",
                "maybe", "until", "for", "at", "if", "which"].contains(last)
    }

    private static let small: Set<String> = ["the", "a", "an", "to", "at", "and", "or", "i", "it", "is", "of", "for", "on", "in",
                                             "you", "that", "this", "my", "me", "we", "so", "be", "them", "um", "uh", "s"]

    /// Lowercased words, numbers spelled out ("11" → "eleven", as the recogniser writes digits where Stint's text has
    /// words), plurals singular ("invoices" → "invoice").
    private static func words(_ s: String) -> [String] {
        let spell = NumberFormatter(); spell.numberStyle = .spellOut; spell.locale = Locale(identifier: "en")
        return s.lowercased().split { !$0.isLetter && !$0.isNumber }.flatMap { w -> [String] in
            guard let n = Int(w), let t = spell.string(from: n as NSNumber) else { return [w.count > 3 && w.hasSuffix("s") ? String(w.dropLast()) : String(w)] }
            return t.split { !$0.isLetter }.map(String.init)
        }
    }
}
