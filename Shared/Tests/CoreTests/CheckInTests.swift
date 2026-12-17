import Foundation
import Testing
@testable import Core

@Suite struct CheckInTests {
    let day = Date(timeIntervalSince1970: 1_797_408_000) // a midnight, UTC
    func at(_ minute: Int) -> Date { day.addingTimeInterval(Double(minute) * 60) }
    func clock(_ d: Date) -> String { let m = Int(d.timeIntervalSince(day) / 60); return String(format: "%02d:%02d", m / 60, m % 60) }
    let a = UUID(), b = UUID(), c = UUID()
    var blocks: [(task: UUID, title: String, start: Date, minutes: Int)] {
        [(a, "Invoice December", at(540), 60), (b, "Write the outline", at(600), 30), (c, "Tidy receipts", at(660), 30)]
    }

    @Test func eachFutureBlockNudgesOnceAtItsStart() {
        let x = CheckIn.alerts(blocks, running: nil, now: at(550), clock: clock)
        #expect(x.map(\.kind) == [.nudge, .nudge]) // a began before now: none
        #expect(x[0] == PlanAlert(kind: .nudge, task: b, at: at(600), title: "Write the outline, planned for now", body: "10:00 to 10:30"))
        #expect(Set(x.map(\.id)).count == 2)
        #expect(CheckIn.alerts(blocks, running: nil, now: at(600), clock: clock).map(\.task) == [c]) // starting now: none
    }

    @Test func movingABlockMovesItsNudge() {
        var moved = blocks; moved[1].start = at(620)
        let x = CheckIn.alerts(moved, running: nil, now: at(550), clock: clock)
        #expect(x.first { $0.task == b }?.at == at(620))
        #expect(x.map(\.id) == CheckIn.alerts(blocks, running: nil, now: at(550), clock: clock).map(\.id))
    }

    @Test func theRunningBlockChecksInAtItsEnd() {
        let x = CheckIn.alerts(blocks, running: a, now: at(545), clock: clock)
        #expect(x.first == PlanAlert(kind: .checkIn, task: a, at: at(600), title: "Invoice December’s time is up", body: "Write the outline is next, at 10:00. If you don’t answer by 10:10, it stops at 10:00."))
        #expect(x.filter { $0.kind == .nudge }.map(\.task) == [c]) // b starts as a ends: the check-in says so
        // The last block: nothing is next. Already over: nothing.
        #expect(CheckIn.alerts(blocks, running: c, now: at(670), clock: clock).first?.body == "If you don’t answer by 11:40, it stops at 11:30.")
        #expect(CheckIn.alerts(blocks, running: a, now: at(605), clock: clock).allSatisfy { $0.kind == .nudge })
    }

    let plan = Plan(start: 540, end: 1020, blocks: [PlanBlock(task: "a", start: 540, minutes: 45), PlanBlock(task: "b", start: 585, minutes: 30),
                                                    PlanBlock(task: "c", start: 615, minutes: 30)])

    @Test func doneStartsTheNextBlock() {
        let r = CheckIn.answer(.done, task: "a", plan: plan)
        #expect(r.next == PlanBlock(task: "b", start: 585, minutes: 30))
        #expect(r.plan.blocks.map(\.task) == ["b", "c"])
        #expect(CheckIn.answer(.done, task: "c", plan: plan).next == nil)
    }

    @Test func fifteenMoreStretchesOnlyThisBlock() {
        let r = CheckIn.answer(.more, task: "a", plan: plan)
        #expect(r.plan.blocks == [PlanBlock(task: "a", start: 540, minutes: 60), plan.blocks[1], plan.blocks[2]])
        #expect(r.next == nil)
    }

    @Test func talkOpensWithHowMuchLonger() {
        #expect(CheckIn.opener(next: ("Write the outline", at(600)), now: at(600), clock: clock)
                == "How much longer? 20 minutes means Write the outline starts at 10:20, or we can shorten it.")
        #expect(CheckIn.opener(next: nil, now: at(600), clock: clock) == "How much longer?")
    }
}
