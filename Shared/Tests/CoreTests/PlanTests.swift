import Foundation
import Testing
@testable import Core

@Suite struct PlanTests {
    let lunch = PlanBreak(name: "Lunch", start: 750, minutes: 45) // 12:30 to 13:15
    func len(_: String) -> Int { 30 }

    @Test func placesBackToBackFromTheStart() {
        let p = Plan(start: 540, end: 1020).applying([.place(task: "a", start: nil, minutes: 60), .place(task: "b", start: nil, minutes: nil)], from: 540, length: len)
        #expect(p.blocks == [PlanBlock(task: "a", start: 540, minutes: 60), PlanBlock(task: "b", start: 600, minutes: 30)])
    }

    @Test func aBlockThatWontFitBeforeLunchGoesAfterIt() {
        let p = Plan(start: 540, end: 1020, breaks: [lunch], blocks: [PlanBlock(task: "a", start: 540, minutes: 180)])
            .applying([.place(task: "b", start: nil, minutes: 60)], from: 540, length: len)
        #expect(p.blocks.last == PlanBlock(task: "b", start: 795, minutes: 60))
    }

    @Test func placingAgainMovesAndKeepsItsLength() {
        let p = Plan(start: 540, end: 1020, blocks: [PlanBlock(task: "a", start: 540, minutes: 50)])
            .applying([.place(task: "a", start: 600, minutes: nil)], from: 540, length: len)
        #expect(p.blocks == [PlanBlock(task: "a", start: 600, minutes: 50)])
        // Without a start it stays put: its own time is free for it.
        #expect(p.applying([.place(task: "a", start: nil, minutes: 60)], from: 600, length: len).blocks == [PlanBlock(task: "a", start: 600, minutes: 60)])
    }

    @Test func lengthRemoveAndDone() {
        let p = Plan(start: 540, end: 1020, blocks: [PlanBlock(task: "a", start: 540, minutes: 30), PlanBlock(task: "b", start: 570, minutes: 30)])
        #expect(p.applying([.setLength(task: "a", minutes: 60)], from: 540, length: len).blocks[0].minutes == 60)
        #expect(p.applying([.setLength(task: "zzz", minutes: 60)], from: 540, length: len) == p)
        #expect(p.applying([.remove(task: "a"), .done(task: "b")], from: 540, length: len).blocks.isEmpty)
    }

    @Test func breaksAddMoveAndGo() {
        let p = Plan(start: 540, end: 1020).applying([.addBreak(name: "Lunch", start: 720, minutes: 45)], from: 540, length: len)
        #expect(p.breaks == [PlanBreak(name: "Lunch", start: 720, minutes: 45)])
        let moved = p.applying([.addBreak(name: "lunch", start: 750, minutes: 30)], from: 540, length: len)
        #expect(moved.breaks == [PlanBreak(name: "lunch", start: 750, minutes: 30)])
        #expect(moved.applying([.removeBreak(name: "LUNCH")], from: 540, length: len).breaks.isEmpty)
    }

    @Test func setDayAndOverrun() {
        let p = Plan(start: 540, end: 1020, blocks: [PlanBlock(task: "a", start: 960, minutes: 105)])
        #expect(p.overrun.map(\.task) == ["a"])
        let later = p.applying([.setDay(start: 540, end: 1080)], from: 540, length: len)
        #expect(later.end == 1080 && later.overrun.isEmpty)
    }

    @Test func firstStart() {
        #expect(Plan.firstStart(now: 8 * 60 + 12, dayStart: 540) == 540)
        #expect(Plan.firstStart(now: 10 * 60 + 12, dayStart: 540) == 615)
        #expect(Plan.firstStart(now: 615, dayStart: 540) == 615)
    }

    @Test func missedBlocksGoBack() {
        let now = Date(timeIntervalSince1970: 10_000_000), a = UUID(), b = UUID(), c = UUID()
        let blocks = [(id: a, start: now - 3600, minutes: 60), (id: b, start: now - 3600, minutes: 30), (id: c, start: now - 600, minutes: 30)]
        #expect(Planned.missed(blocks, running: nil, now: now) == [a, b])
        #expect(Planned.missed(blocks, running: b, now: now) == [a])
    }

    @Test func replySkipsWhatItDoesntKnow() throws {
        let json = #"{"say":"An hour?","changes":[{"type":"place","task":"x","start":540,"minutes":60},{"type":"juggle"},{"type":"set_length","task":"x"},{"type":"offer_picture"}]}"#
        let r = try JSONDecoder().decode(PlanReply.self, from: Data(json.utf8))
        #expect(r == PlanReply(say: "An hour?", changes: [.place(task: "x", start: 540, minutes: 60), .offerPicture]))
    }

    @Test func openers() {
        #expect(Talk.opener(.plan, unfinished: [], morning: true).hasPrefix("Morning."))
        #expect(Talk.opener(.plan, unfinished: [], morning: false) == "What’s changed?")
        #expect(Talk.opener(.windDown, unfinished: ["Invoice December", "Tidy receipts"], morning: false)
                == "Invoice December and Tidy receipts aren’t finished. Leave them for another day, or are any done?")
        #expect(Talk.opener(.windDown, unfinished: ["A"], morning: false).hasPrefix("A isn’t finished."))
    }

    @Test func echoIsStintsOwnWordsInOrder() {
        let said = "Invoice December runs until eleven, lunch for forty five minutes. Leave them"
        #expect(Talk.isEcho("invoice december runs until", said: said))
        #expect(Talk.isEcho("runs Until 11", said: said)) // the recogniser writes digits
        #expect(Talk.isEcho("lunch for 45 minutes", said: said))
        #expect(Talk.isEcho("invoice december rums until 11", said: said)) // one misheard word in three
        #expect(Talk.isEcho("Until 11", said: said)) // under three words: too soon to tell
        #expect(Talk.isEcho("stop", said: said))
        #expect(!Talk.isEcho("move the client call to four", said: said))
        #expect(!Talk.isEcho("invoice is done now", said: said))
        #expect(Talk.isEcho("Invoices until until 11", said: said)) // heard on the Mac's speakers: plural, repeated
        #expect(!Talk.isEcho("leave them alone please", said: "Invoice December")) // not spoken yet
    }

    @Test func pastRanges() {
        let cal = Calendar(identifier: .gregorian)
        #expect(Planned.past("2026-12-16 13:30", "2026-12-16 14:10", calendar: cal)?.duration == 2400)
        #expect(Planned.past("2026-12-16 14:10", "2026-12-16 13:30", calendar: cal) == nil)
    }

    @Test func plannedBreaksStartAndEndTracking() {
        let t = Date(timeIntervalSince1970: 10_000_000), lunch = [(start: t, minutes: 45)]
        #expect(Planned.breakEdge(lunch, after: t - 1, now: t) == .start)
        #expect(Planned.breakEdge(lunch, after: t, now: t + 60) == nil)
        #expect(Planned.breakEdge(lunch, after: t + 2699, now: t + 2700) == .end)
        #expect(Planned.breakEdge(lunch, after: t - 60, now: t + 3600) == nil) // slept through it
    }
}
