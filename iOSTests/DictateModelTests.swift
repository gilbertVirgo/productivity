import Foundation
import Testing
import SwiftData
import Core
import StintData
@testable import Stint

@MainActor final class FakeParse {
    var calls: [String] = []
    var hold: Set<String> = []
    var fail: (any Error)?
    private var waiting: [String: CheckedContinuation<Void, Never>] = [:]

    /// One task per sentence ("A. B" → A, B).
    func run(_ text: String, _ projects: [Project]) async throws -> [ParsedTask] {
        calls.append(text)
        if hold.contains(text) { await withCheckedContinuation { waiting[text] = $0 } }
        if let fail { throw fail }
        return text.split(separator: ".").map {
            ParsedTask(title: $0.trimmingCharacters(in: .whitespaces), projectID: nil, estimateMin: 10, estimateGuessed: true)
        }
    }
    func release(_ text: String) { waiting.removeValue(forKey: text)?.resume() }
}

@MainActor @Suite struct DictateModelTests {
    let fake = FakeParse()
    let model: DictateModel

    init() {
        let fake = fake
        model = DictateModel(parse: { try await fake.run($0, $1) }, pause: .zero)
        model.phase = .listening
    }

    func titles() -> [String] { model.rows.map(\.title) }

    @Test func pauseShowsRows() async {
        model.heard("Buy milk. Call Bob")
        await model.settled()
        #expect(titles() == ["Buy milk", "Call Bob"])
        #expect(model.phase == .listening)
    }

    @Test func laterPauseReplacesRowsAndSameTextIsNotResent() async {
        model.heard("A"); await model.settled()
        model.heard("A"); await model.settled()
        #expect(fake.calls == ["A"])
        let firstID = model.rows[0].id
        model.heard("A. B"); await model.settled()
        #expect(titles() == ["A", "B"])
        #expect(model.rows[0].id == firstID) // stable ids, no flicker
    }

    @Test func staleAnswerIsIgnored() async {
        fake.hold = ["Slow"]
        model.heard("Slow"); await model.settledTimer()
        let slow = model.pending
        model.heard("Fast. Done"); await model.settled()
        fake.release("Slow"); await slow?.value
        #expect(titles() == ["Fast", "Done"])
        #expect(!model.sorting)
    }

    @Test func stopRunsFinalSortThenReview() async {
        model.heard("A"); await model.settled()
        model.speechEnded(); await model.settled()
        #expect(fake.calls == ["A", "A"])
        #expect(model.phase == .review)
    }

    @Test func failedFinalWithNoRowsFallsBack() async {
        fake.fail = URLError(.notConnectedToInternet)
        model.transcript = "Buy milk"
        model.speechEnded(); await model.settled()
        #expect(titles() == ["Buy milk"])
        #expect(model.phase == .review)
        #expect(model.message != nil)
    }

    @Test func failedLiveSortKeepsRows() async {
        model.heard("A"); await model.settled()
        fake.fail = URLError(.timedOut)
        model.heard("A. B"); await model.settled()
        #expect(titles() == ["A"])
        #expect(model.message == "Couldn't sort, will retry when you pause.")
    }

    @Test func signedOutStopsLiveSorting() async {
        fake.fail = NotSignedIn()
        model.heard("A"); await model.settled()
        model.heard("A. B"); await model.settled()
        #expect(fake.calls == ["A"])
        model.speechEnded(); await model.settled()
        #expect(titles() == ["A. B"]) // fallback row
    }

    @Test func sayingMoreKeepsHandEdits() async {
        model.heard("A. B"); await model.settled()
        model.speechEnded(); await model.settled()
        let p = UUID()
        model.rows[0].title = "A changed"; model.rows[1].projectID = p; model.rows[1].checked = false
        model.phase = .listening
        model.heard("Z. A. B. C"); await model.settled() // a re-sort that moves A and B
        #expect(titles() == ["Z", "A changed", "B", "C"])
        #expect(model.rows[2].projectID == p && !model.rows[2].checked)
        #expect(Set(model.rows.map(\.id)).count == 4)
        model.speechEnded(); await model.settled() // edits survive a second sort too
        #expect(titles() == ["Z", "A changed", "B", "C"])
    }

    @Test func saveCreatesSuggestedProjectsOnceAndReusesSameName() throws {
        let c = try ModelContainer(for: Schema(StintSchema.models), configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        PhoneSyncTests.containers.append(c)
        let ctx = c.mainContext
        let old = Project(name: "Northwind"); ctx.insert(old)
        model.projects = [old]
        model.rows = [DraftTask(title: "Logo", projectID: nil, newProject: "Acme", estimateMin: nil, estimateGuessed: false),
                      DraftTask(title: "Invoice", projectID: nil, newProject: "acme", estimateMin: nil, estimateGuessed: false),
                      DraftTask(title: "Call", projectID: nil, newProject: "northwind", estimateMin: nil, estimateGuessed: false)]
        #expect(try model.save(in: ctx) == 3)
        let all = try ctx.fetch(FetchDescriptor<Project>(sortBy: [SortDescriptor(\.name)]))
        #expect(all.map(\.name) == ["Acme", "Northwind"])
        #expect(all[0].tasks.count == 2 && all[1].tasks.count == 1)
    }
}
