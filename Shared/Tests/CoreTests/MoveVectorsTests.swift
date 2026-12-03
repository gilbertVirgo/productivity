import Foundation
import Testing
@testable import Core

/// Fixtures for the moved-time tests (plan 2026-12-03 change project, shared vectors).
protocol MoveCases {}
extension MoveCases {
    var P: UUID { UUID(uuidString: "40000000-0000-0000-0000-00000000000A")! }
    var F: UUID { UUID(uuidString: "40000000-0000-0000-0000-00000000000B")! }
    var Q: UUID { UUID(uuidString: "40000000-0000-0000-0000-00000000000C")! }
    func id(_ s: String) -> UUID { UUID(uuidString: "50000000-0000-0000-0000-0000000000" + s.uppercased())! }
    func at(_ k: Int, _ t: String) -> Date {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: String(format: "2026-11-%02dT", k) + t + "Z")!
    }
    func name(_ p: UUID) -> String { p == P ? "P" : p == F ? "F" : p == Q ? "Q" : "?" }
    func clock(_ d: Date) -> String { // from whole ms: a formatter can print .998 for .999
        let m = Credit.ms(d) % 86_400_000
        return String(format: "%02d:%02d:%02d.%03d", m / 3_600_000, m / 60_000 % 60, m / 1000 % 60, m % 1000)
    }
    func stint(_ k: Int, _ s: String = "08:40:00.000", _ e: String = "09:52:00.000", breaks: Bool = true) -> Recorded {
        let ev = breaks ? [SessionEvent(.breakStart, at: at(k, "09:10:00.000")), SessionEvent(.breakEnd, at: at(k, "09:22:00.000"))] : []
        return Recorded(id: UUID(), projectID: P, start: at(k, s), end: at(k, e), events: ev,
                        totals: sessionTotals(start: at(k, s), end: at(k, e), events: ev))
    }
    func mv(_ k: Int, _ f: UUID, _ t: UUID, _ s: String, _ e: String, _ c: String = "10:00:00.000", id: UUID = UUID()) -> Move {
        Move(id: id, fromProject: f, toProject: t, start: at(k, s), end: at(k, e), createdAt: at(k, c))
    }
    func said(_ r: Recorded, _ m: [Move]) -> String {
        Credit.parts(r, moves: m).map { "\(name($0.projectID)) \(clock($0.start))-\(clock($0.end)) \($0.totals.focusedSec)/\($0.totals.breakSec)" }.joined(separator: "; ")
    }
}

@Suite struct MoveVectorsTests: MoveCases {
    @Test func sharedVectors() { // supabase/tests/08_time_move_test.sql has the same: keep them equal
        #expect(said(stint(1), [mv(1, P, F, "08:40:00.000", "09:52:00.000")]) == "F 08:40:00.000-09:52:00.000 3600/720")
        #expect(said(stint(2), [mv(2, P, F, "08:40:00.000", "09:00:00.000")]) == "F 08:40:00.000-09:00:00.000 1200/0; P 09:00:00.000-09:52:00.000 2400/720")
        #expect(said(stint(3), [mv(3, P, F, "09:00:00.000", "09:30:00.000")]) == "P 08:40:00.000-09:00:00.000 1200/0; F 09:00:00.000-09:30:00.000 1080/720; P 09:30:00.000-09:52:00.000 1320/0")
        #expect(said(stint(4), [mv(4, P, F, "09:40:00.000", "09:52:00.000")]) == "P 08:40:00.000-09:40:00.000 2880/720; F 09:40:00.000-09:52:00.000 720/0")
        #expect(said(stint(5), [mv(5, P, F, "09:15:00.000", "10:30:00.000")]) == "P 08:40:00.000-09:15:00.000 1800/300; F 09:15:00.000-09:52:00.000 1800/420")
        #expect(said(stint(6), [mv(6, P, F, "08:40:00.000", "09:52:00.000"), mv(6, P, Q, "08:40:00.000", "09:52:00.000", "10:05:00.000")]) == "Q 08:40:00.000-09:52:00.000 3600/720")
        #expect(said(stint(7), [mv(7, P, F, "08:40:00.000", "09:52:00.000"), mv(7, P, P, "09:00:00.000", "09:52:00.000", "10:05:00.000")]) == "F 08:40:00.000-09:00:00.000 1200/0; P 09:00:00.000-09:52:00.000 2400/720")
        #expect(said(stint(8), [mv(8, P, F, "08:40:00.000", "09:20:00.000", id: id("a1")), mv(8, P, Q, "09:00:00.000", "09:52:00.000", id: id("a2"))]) == "F 08:40:00.000-09:20:00.000 1800/600; Q 09:20:00.000-09:52:00.000 1800/120")
        #expect(said(stint(9), [mv(9, P, F, "08:40:00.000", "09:20:00.000", id: id("a1")), mv(9, P, Q, "09:00:00.000", "09:52:00.000", "10:00:00.001", id: id("a2"))]) == "F 08:40:00.000-09:00:00.000 1200/0; Q 09:00:00.000-09:52:00.000 2400/720")
        #expect(said(stint(10, "08:39:59.999"), [mv(10, P, F, "08:40:00.001", "09:52:00.000")]) == "F 08:39:59.999-09:52:00.000 3601/720")
        let m11 = [mv(11, P, F, "08:39:59.999", "09:52:00.000")]
        #expect(said(stint(11, "08:00:00.000", "08:40:00.000", breaks: false), m11) == "P 08:00:00.000-08:40:00.000 2400/0")
        #expect(said(stint(11), m11) == "F 08:40:00.000-09:52:00.000 3600/720")
        #expect(said(stint(12), [mv(12, Q, F, "08:40:00.000", "09:52:00.000")]) == "P 08:40:00.000-09:52:00.000 3600/720")
        #expect(said(stint(13), [mv(13, P, F, "09:00:00.000", "09:00:00.000")]) == "P 08:40:00.000-09:52:00.000 3600/720")
        #expect(said(stint(14), [mv(14, P, F, "10:00:00.000", "11:00:00.000")]) == "P 08:40:00.000-09:52:00.000 3600/720")
        #expect(said(stint(15), [mv(15, P, F, "08:40:00.000", "09:52:00.000", id: id("b2")), mv(15, P, Q, "08:40:00.000", "09:52:00.000", id: id("b1"))]) == "Q 08:40:00.000-09:52:00.000 3600/720")
        #expect(said(stint(16), [mv(16, P, F, "09:00:00.400", "09:30:00.600")]) == "P 08:40:00.000-09:00:00.400 1200/0; F 09:00:00.400-09:30:00.600 1080/720; P 09:30:00.600-09:52:00.000 1320/0")
    }
}
