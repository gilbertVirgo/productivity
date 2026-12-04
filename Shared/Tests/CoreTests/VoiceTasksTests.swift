import Testing
import Foundation
@testable import Core

@Suite struct VoiceTasksTests {
    let a = UUID(), b = UUID()

    @Test func checkTrimsAndLimitsByScalars() {
        #expect(VoiceTasks.check("  call bank \n") == .success("call bank"))
        #expect(VoiceTasks.check("   ") == .failure(.empty))
        #expect(VoiceTasks.check(String(repeating: "é", count: 4000)) == .success(String(repeating: "é", count: 4000)))
        #expect(VoiceTasks.check(String(repeating: "a", count: 4001)) == .failure(.tooLong))
    }

    @Test func decodesWireShape() throws {
        let json = #"[{"title":"Send invoice","project_id":"\#(a.uuidString)","estimate_min":15,"estimate_guessed":false},{"title":"Call bank","project_id":null,"estimate_min":null,"estimate_guessed":false}]"#
        let p = try JSONDecoder().decode([ParsedTask].self, from: Data(json.utf8))
        #expect(p == [ParsedTask(title: "Send invoice", projectID: a, estimateMin: 15, estimateGuessed: false),
                      ParsedTask(title: "Call bank", projectID: nil, estimateMin: nil, estimateGuessed: false)])
    }

    @Test func draftsAreCheckedAndDropUnknownProjectsAndEmptyTitles() {
        let d = VoiceTasks.drafts([
            ParsedTask(title: "A", projectID: a, estimateMin: 30, estimateGuessed: true),
            ParsedTask(title: " ", projectID: a, estimateMin: nil, estimateGuessed: false),
            ParsedTask(title: "B", projectID: UUID(), estimateMin: nil, estimateGuessed: false),
        ], projectIDs: [a, b])
        #expect(d.map(\.title) == ["A", "B"])
        #expect(d.map(\.projectID) == [a, nil])
        #expect(d.allSatisfy { $0.checked })
        #expect(d[0].estimateMin == 30 && d[0].estimateGuessed)
    }

    @Test func fallbackIsOneUncheckedProjectTask() {
        let d = VoiceTasks.fallback("  email Sam about the logo  ")
        #expect(d.count == 1)
        #expect(d[0].title == "email Sam about the logo" && d[0].projectID == nil && d[0].checked && d[0].estimateMin == nil)
        #expect(VoiceTasks.fallback(String(repeating: "x", count: 500))[0].title.count == 200)
    }

    @Test func canSaveNeedsACheckedTaskAndProjectsOnEveryCheckedTask() {
        var d = VoiceTasks.drafts([ParsedTask(title: "A", projectID: a, estimateMin: nil, estimateGuessed: false),
                                   ParsedTask(title: "B", projectID: nil, estimateMin: nil, estimateGuessed: false)], projectIDs: [a])
        #expect(!VoiceTasks.canSave(d))              // B has no project
        d[1].checked = false
        #expect(VoiceTasks.canSave(d) && VoiceTasks.checkedCount(d) == 1)
        d[0].title = "  "
        #expect(!VoiceTasks.canSave(d))              // empty title
        d[0].checked = false
        #expect(!VoiceTasks.canSave(d))              // nothing checked
    }

    @Test func newProjectSuggestionOnlyWithoutKnownProjectAndCountsForSave() throws {
        let json = #"{"title":"Draft logo","project_id":null,"new_project":" Acme ","estimate_min":null,"estimate_guessed":false}"#
        let p = try JSONDecoder().decode(ParsedTask.self, from: Data(json.utf8))
        var d = VoiceTasks.drafts([p, ParsedTask(title: "B", projectID: a, newProject: "Ignored", estimateMin: nil, estimateGuessed: false)],
                                  projectIDs: [a])
        #expect(d.map(\.newProject) == ["Acme", nil])
        #expect(VoiceTasks.canSave(d))
        d[0].newProject = "  "
        #expect(!VoiceTasks.canSave(d))
    }

    func london() -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/London")!; return c }

    @Test func readsPastRangesInTheDevicesZone() throws {
        let cal = london()
        let json = #"[{"title":"Pick up gazebo","project_id":null,"estimate_min":null,"estimate_guessed":false,"past_from":"2026-12-03 13:30","past_to":"2026-12-03 14:10","past_guessed":true}]"#
        let p = try JSONDecoder().decode([ParsedTask].self, from: Data(json.utf8))
        let d = VoiceTasks.drafts(p, projectIDs: [], calendar: cal)[0]
        let from = cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 13, minute: 30))!
        #expect(d.past == DateInterval(start: from, duration: 40 * 60) && d.pastGuessed && d.estimateMin == nil)
        #expect(VoiceTasks.wireNow(from, calendar: cal) == "2026-12-03 13:30")
    }

    @Test func badOrMissingPastIsNil() throws {
        let cal = london()
        #expect(VoiceTasks.past(nil, "2026-12-03 14:10", calendar: cal) == nil)
        #expect(VoiceTasks.past("2026-12-03 14:10", "2026-12-03 13:30", calendar: cal) == nil)
        #expect(VoiceTasks.past("1:30", "2:10", calendar: cal) == nil)
        let old = try JSONDecoder().decode(ParsedTask.self, from: Data(#"{"title":"A","project_id":null,"estimate_min":5,"estimate_guessed":false}"#.utf8))
        let d = VoiceTasks.drafts([old], projectIDs: [])[0]
        #expect(d.past == nil && !d.pastGuessed && d.estimateMin == 5)
    }

    @Test func clockChangeDayStillReadsLocalTime() {
        // Clocks go back at 02:00 BST on 2026-10-25: 00:30 to 02:30 local is three hours.
        #expect(VoiceTasks.past("2026-10-25 00:30", "2026-10-25 02:30", calendar: london())?.duration == TimeInterval(3 * 3600))
    }
}
