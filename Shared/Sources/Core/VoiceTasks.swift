import Foundation

/// Thrown when voice parsing is attempted without a signed-in user.
public struct NotSignedIn: LocalizedError {
    public init() {}
    public var errorDescription: String? { "Sign in to sort tasks automatically." }
}

/// One task as `parse-tasks` returns it.
public struct ParsedTask: Codable, Equatable, Sendable {
    public var title: String
    public var projectID: UUID?
    /// Suggested name for a project the speaker named that doesn't exist yet.
    public var newProject: String?
    public var estimateMin: Int?
    public var estimateGuessed: Bool
    /// The board card the speaker meant. Only when the request sent a board (spec 2026-11-30 §4).
    public var taskID: UUID?
    /// A spoken past range, device-local "YYYY-MM-DD HH:mm" (spec 2026-12-03). Only when the request sent `now`.
    public var pastFrom: String?
    public var pastTo: String?
    public var pastGuessed: Bool?
    public init(title: String, projectID: UUID?, newProject: String? = nil, estimateMin: Int?, estimateGuessed: Bool, taskID: UUID? = nil,
                pastFrom: String? = nil, pastTo: String? = nil, pastGuessed: Bool? = nil) {
        self.taskID = taskID; self.title = title; self.projectID = projectID; self.newProject = newProject
        self.estimateMin = estimateMin; self.estimateGuessed = estimateGuessed
        self.pastFrom = pastFrom; self.pastTo = pastTo; self.pastGuessed = pastGuessed
    }
    enum CodingKeys: String, CodingKey {
        case title, projectID = "project_id", newProject = "new_project", estimateMin = "estimate_min", estimateGuessed = "estimate_guessed", taskID = "task_id"
        case pastFrom = "past_from", pastTo = "past_to", pastGuessed = "past_guessed"
    }
}

/// A row on the confirm screen.
public struct DraftTask: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var projectID: UUID?
    /// Name of a project to create on save. Used only while `projectID` is nil.
    public var newProject: String?
    public var estimateMin: Int?
    public var estimateGuessed: Bool
    public var checked: Bool
    /// An existing card this row stands for; nil creates a new one.
    public var taskID: UUID?
    /// Work already done: saved as a done task, its time added (spec 2026-12-03).
    public var past: DateInterval?
    /// The speaker gave no clear range.
    public var pastGuessed: Bool
    public init(title: String, projectID: UUID?, newProject: String? = nil, estimateMin: Int?, estimateGuessed: Bool, checked: Bool = true, taskID: UUID? = nil,
                past: DateInterval? = nil, pastGuessed: Bool = false) {
        id = UUID(); self.taskID = taskID; self.title = title; self.projectID = projectID; self.newProject = newProject
        self.estimateMin = estimateMin; self.estimateGuessed = estimateGuessed; self.checked = checked
        self.past = past; self.pastGuessed = past != nil && pastGuessed
    }
}

/// Spec §6.8: voice → confirm → save.
public enum VoiceTasks {
    public static let maxTranscript = 4000 // Unicode scalars; parse-tasks counts the same way
    public enum TranscriptError: Error, Equatable { case empty, tooLong }

    public static func check(_ s: String) -> Result<String, TranscriptError> {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return .failure(.empty) }
        if t.unicodeScalars.count > maxTranscript { return .failure(.tooLong) }
        return .success(t)
    }

    /// Projects the phone or Mac doesn't know become "Choose project", or the suggested new project.
    public static func drafts(_ parsed: [ParsedTask], projectIDs: Set<UUID>, calendar: Calendar = .current) -> [DraftTask] {
        parsed.compactMap { p in
            let range = past(p.pastFrom, p.pastTo, calendar: calendar)
            let title = p.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            let pid = p.projectID.flatMap { projectIDs.contains($0) ? $0 : nil }
            let np = p.newProject?.trimmingCharacters(in: .whitespacesAndNewlines)
            return DraftTask(title: title, projectID: pid, newProject: pid == nil && np?.isEmpty == false ? np : nil,
                             estimateMin: range == nil ? p.estimateMin : nil, estimateGuessed: range == nil && p.estimateMin != nil && p.estimateGuessed,
                             taskID: p.taskID, past: range, pastGuessed: p.pastGuessed == true)
        }
    }

    private static func wireFormat(_ cal: Calendar) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = Calendar(identifier: .gregorian); f.timeZone = cal.timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"; f.isLenient = false
        return f
    }

    /// The device's local time, as `parse-tasks` reads spoken times against it.
    public static func wireNow(_ d: Date, calendar: Calendar = .current) -> String { wireFormat(calendar).string(from: d) }

    /// A spoken past range, or nil unless both ends read and the end is later.
    public static func past(_ from: String?, _ to: String?, calendar: Calendar = .current) -> DateInterval? {
        let f = wireFormat(calendar)
        guard let a = from.flatMap(f.date(from:)), let b = to.flatMap(f.date(from:)), b > a else { return nil }
        return DateInterval(start: a, end: b)
    }

    /// The new project a row will create on save, or nil.
    public static func newProjectName(_ d: DraftTask) -> String? {
        guard d.projectID == nil, let n = d.newProject?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty else { return nil }
        return n
    }

    /// Network/AI failure: the transcript becomes one editable task.
    public static func fallback(_ transcript: String) -> [DraftTask] {
        let t = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        return [DraftTask(title: String(t.prefix(200)), projectID: nil, estimateMin: nil, estimateGuessed: false)]
    }

    public static func checkedCount(_ drafts: [DraftTask]) -> Int { drafts.filter(\.checked).count }

    public static func canSave(_ drafts: [DraftTask]) -> Bool {
        let checked = drafts.filter(\.checked)
        return !checked.isEmpty && checked.allSatisfy {
            ($0.projectID != nil || newProjectName($0) != nil) && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}
