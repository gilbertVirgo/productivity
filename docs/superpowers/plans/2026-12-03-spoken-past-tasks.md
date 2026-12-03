# Spoken Past Tasks Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** In the iPhone ramble (Plan my day, Speak), "between 1:30 and 2:10 I picked up a gazebo" becomes a done task whose time is saved as Add time rows, so it shows on both devices' day lines and in totals.

**Architecture:** `parse-tasks` learns `now` and returns an optional past range per task. Core turns the wire strings into a `DateInterval` on `DraftTask.past`. The check screen shows each past row's amount with Add time's own `AddTimeCheck`; saving makes done tasks (`DayPlanning.savePast`) and then calls Add time's existing `PhoneSync.addTime` / `Ledger.addTime` with the task id stamped in `first_task_id`. No second add path, no migration.

**Tech Stack:** Swift 6, SwiftUI, SwiftData, Swift Testing; Supabase edge function (Deno, TypeScript, zod, Anthropic SDK).

**Spec:** `docs/superpowers/specs/2026-12-03-spoken-past-tasks-design.md`

## Global Constraints

- Do not start until Add time has shipped: `.superpowers/sdd/2026-11-30-add-time/progress.md` says shipped and `git log origin/main` has it. Re-read `Added.swift`, `SharedUI/AddTime.swift`, `PhoneSync.addTime` first: names below are from the pre-ship tree; adjust to what shipped, never write a second add path.
- Work on `main`. Never commit `Mac/UI/Switcher.swift`, `README.md`, `project.yml` (user's own edits). `git add` named files only.
- Mac test runs: `PRODUCT_BUNDLE_IDENTIFIER=dev.stint.mac.alt3` and their own `-derivedDataPath` (one running copy per bundle id; test hosts don't quit). Leftover test hosts under repo `DerivedData*/` or the scratchpad may be quit; never `/Applications/Stint.app`.
- Copy: DESIGN.md. No em dashes, no middle-dot joins, no uppercase labels. Times via `clockText`, amounts via `spentText`. Reasons are Add time's strings verbatim.
- Hosted deploy of `parse-tasks` only after the user says yes.
- Wire time format: `"YYYY-MM-DD HH:mm"`, device-local. Past ranges: today or yesterday, same date, at most 12 h, end after start.

## Files

- `supabase/functions/parse-tasks/parse.ts`, `claude.ts`, `parse_test.ts`: `now`, past fields, `clean` checks.
- `Shared/Sources/Core/VoiceTasks.swift`, `Shared/Tests/CoreTests/VoiceTasksTests.swift`: wire fields, `DraftTask.past`, conversions.
- `Shared/Sources/StintData/Sync/ParseTasks.swift`: send `now`.
- `Shared/Sources/StintData/Added.swift`, `Shared/Tests/StintDataTests/AddedTests.swift`: `taskID` on `addTime`, kept by trims.
- `Shared/Sources/StintData/DayPlanning.swift`, `Shared/Tests/StintDataTests/DayPlanningTests.swift`: past rows out of the plan, `savePast`.
- `SharedUI/DictateModel.swift`: `savePast(in:)`.
- `SharedUI/AddTime.swift`, `iOSTests/SpokenPastTests.swift`: `AddTimeCheck.spoken`, `AddPress.same`, `PastRange`.
- `iOS/PhoneSync.swift`: `addTime(_:_:taskID:)`.
- `iOS/UI/PlanDayView.swift`: range on rows, amount, range sheet, save flow.

---

### Task 1: `parse-tasks` returns past ranges

**Files:** Modify `supabase/functions/parse-tasks/parse.ts`, `claude.ts`; Test `parse_test.ts`

**Interfaces:**
- Produces: request field `now: "YYYY-MM-DD HH:mm"`; per task, only when `now` was sent and valid: `past_from: string|null`, `past_to: string|null`, `past_guessed: boolean`. `Caller = (transcript, projects, board?, now?) => Promise<unknown>`. `clean(raw, projects, board?, now?)`.

- [ ] **Step 1: Failing tests** (append to `parse_test.ts`)

```ts
const NOW = "2026-12-03 15:20";
const pastTask = (past_from: unknown, past_to: unknown, past_guessed: unknown = false) =>
  ({ title: "Pick up gazebo", project_id: null, new_project: null, estimate_min: 40, estimate_guessed: false, past_from, past_to, past_guessed });

Deno.test("past: valid today and yesterday ranges kept, estimate cleared", () => {
  const out = clean({ tasks: [pastTask("2026-12-03 13:30", "2026-12-03 14:10"), pastTask("2026-12-02 16:00", "2026-12-02 17:00", true)] }, P, undefined, NOW);
  assertEquals(out.map((t) => [t.past_from, t.past_to, t.past_guessed, t.estimate_min]), [
    ["2026-12-03 13:30", "2026-12-03 14:10", false, null],
    ["2026-12-02 16:00", "2026-12-02 17:00", true, null],
  ]);
});

Deno.test("past: bad ranges dropped, task kept", () => {
  const bad = [
    pastTask("2026-12-03 14:10", "2026-12-03 13:30"), // end before start
    pastTask("2026-12-02 23:30", "2026-12-03 00:30"), // across midnight
    pastTask("2026-12-01 10:00", "2026-12-01 11:00"), // two days back
    pastTask("2026-12-03 00:10", "2026-12-03 12:40"), // over 12 h
    pastTask("1:30pm", "2:10pm"),                      // malformed
    pastTask("2026-12-03 25:00", "2026-12-03 26:00"), // not a time
  ];
  const out = clean({ tasks: bad }, P, undefined, NOW);
  assertEquals(out.length, bad.length);
  for (const t of out) assertEquals([t.past_from, t.past_to, t.past_guessed], [null, null, false]);
  assertEquals(out[0].estimate_min, 40);
});

Deno.test("past: no now, no past fields; now is passed to the caller", async () => {
  assertEquals("past_from" in clean({ tasks: [pastTask("2026-12-03 13:30", "2026-12-03 14:10")] }, P)[0], false);
  let seen: unknown = "unset";
  const call: Caller = async (_t, _p, _b, now) => { seen = now; return { tasks: [] }; };
  await handle(req({ transcript: "hi", projects: P, now: NOW }), call);
  assertEquals(seen, NOW);
  await handle(req({ transcript: "hi", projects: P, now: "yesterday" }), call);
  assertEquals(seen, undefined);
});
```

- [ ] **Step 2: Run, expect FAIL.** `cd supabase/functions/parse-tasks && deno test` → type errors / failures on the new tests.

- [ ] **Step 3: Implement in `parse.ts`**

```ts
export type ParsedTask = { /* existing fields */ past_from?: string | null; past_to?: string | null; past_guessed?: boolean };
export type Caller = (transcript: string, projects: Project[], board?: Card[], now?: string) => Promise<unknown>;

const WIRE = /^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})$/;
/** Minutes since the epoch, read as if UTC: only differences and dates are compared. null when not a real date and time. */
function wire(s: unknown): { day: number; min: number } | null {
  const m = typeof s === "string" ? WIRE.exec(s) : null;
  if (!m) return null;
  const [y, mo, d, h, mi] = m.slice(1).map(Number);
  const t = Date.UTC(y, mo - 1, d, h, mi);
  const back = new Date(t);
  if (h > 23 || mi > 59 || back.getUTCDate() !== d || back.getUTCMonth() !== mo - 1) return null;
  return { day: Math.floor(t / 86_400_000), min: t / 60_000 };
}
export const validNow = (s: unknown): s is string => wire(s) !== null;

/** Today or yesterday of `now`, same date, end after start, at most 12 h. */
function past(o: Record<string, unknown>, now: string) {
  const f = wire(o.past_from), t = wire(o.past_to), n = wire(now)!;
  const ok = f && t && f.day === t.day && (f.day === n.day || f.day === n.day - 1) && t.min > f.min && t.min - f.min <= 720;
  return ok ? { past_from: o.past_from as string, past_to: o.past_to as string, past_guessed: o.past_guessed === true }
            : { past_from: null, past_to: null, past_guessed: false };
}
```

In `clean`, add `now?: string` and, after building `task`: `if (now) { const p = past(o, now); Object.assign(task, p, p.past_from ? { estimate_min: null, estimate_guessed: false } : {}); }` (declare `task` with type `ParsedTask` so the spread type-checks). In `handle`: `const now = validNow(body.now) ? body.now : undefined;` (add `now?: unknown` to the body type), call `call(transcript, projects, board, now)` and `clean(..., board, now)`.

- [ ] **Step 4: `claude.ts`**

```ts
const Past = { past_from: z.string().nullable(), past_to: z.string().nullable(), past_guessed: z.boolean() };
const PAST = `
- You are also given the speaker's local time now ("YYYY-MM-DD HH:mm"). past_from and past_to: only for work the speaker says is already done ("I forgot to enter", "I did", "I picked up"), in the same format, read against now: "1:30" in the afternoon is 13:30 today; "yesterday 4 to 5" is yesterday. "At 1:30 for 40 minutes" gives from and from plus 40. A vague time ("around 2", "after lunch") gives a 30 minute range with past_guessed true. Never later than now. Otherwise both null and past_guessed false. When past_from is set, estimate_min is null.`;
```

In `claudeCaller`, take `now`: schema `board ? BoardOutput : Output`, and when `now` use the same with `Task.extend(Past)` (build `const T = now ? Task.extend(Past) : Task;` and the two outputs from `T`). System: `SYSTEM + (board ? BOARD : "") + (now ? PAST : "")`. User content: prefix `${now ? `Now: ${now}\n\n` : ""}`.

- [ ] **Step 5: Run.** `deno test` → all PASS. `deno check index.ts`.
- [ ] **Step 6: Commit** `git add supabase/functions/parse-tasks/{parse,claude,parse_test}.ts && git commit -m "feat(parse-tasks): read spoken past ranges against the device's time"`

### Task 2: Core reads past ranges; the app sends `now`

**Files:** Modify `Shared/Sources/Core/VoiceTasks.swift`, `Shared/Sources/StintData/Sync/ParseTasks.swift`; Test `Shared/Tests/CoreTests/VoiceTasksTests.swift`

**Interfaces:**
- Produces: `ParsedTask.pastFrom: String?`, `.pastTo: String?`, `.pastGuessed: Bool?` (wire keys `past_from`, `past_to`, `past_guessed`; init params default nil). `DraftTask.past: DateInterval?`, `DraftTask.pastGuessed: Bool` (init params `past: DateInterval? = nil, pastGuessed: Bool = false`). `VoiceTasks.wireNow(_ d: Date, calendar: Calendar) -> String`, `VoiceTasks.past(_ from: String?, _ to: String?, calendar: Calendar) -> DateInterval?`, `VoiceTasks.drafts(_:projectIDs:calendar: Calendar = .current)`. `SyncEngine.parseTasks(transcript:projects:board:now: Date = .now)`.

- [ ] **Step 1: Failing tests**

```swift
@Test func readsPastRangesInTheDevicesZone() throws {
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/London")!
    let json = #"[{"title":"Pick up gazebo","project_id":null,"estimate_min":null,"estimate_guessed":false,"past_from":"2026-12-03 13:30","past_to":"2026-12-03 14:10","past_guessed":true}]"#
    let p = try JSONDecoder().decode([ParsedTask].self, from: Data(json.utf8))
    let d = VoiceTasks.drafts(p, projectIDs: [], calendar: cal)[0]
    let from = cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 13, minute: 30))!
    #expect(d.past == DateInterval(start: from, duration: 40 * 60) && d.pastGuessed && d.estimateMin == nil)
    #expect(VoiceTasks.wireNow(from, calendar: cal) == "2026-12-03 13:30")
}

@Test func badOrMissingPastIsNil() {
    let cal = Calendar(identifier: .gregorian)
    #expect(VoiceTasks.past(nil, "2026-12-03 14:10", calendar: cal) == nil)
    #expect(VoiceTasks.past("2026-12-03 14:10", "2026-12-03 13:30", calendar: cal) == nil)
    #expect(VoiceTasks.past("1:30", "2:10", calendar: cal) == nil)
    let old = try! JSONDecoder().decode(ParsedTask.self, from: Data(#"{"title":"A","project_id":null,"estimate_min":5,"estimate_guessed":false}"#.utf8))
    #expect(VoiceTasks.drafts([old], projectIDs: [])[0].past == nil)
}

@Test func clockChangeDayStillReadsLocalTime() {
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/London")!
    let r = VoiceTasks.past("2026-10-25 00:30", "2026-10-25 02:30", calendar: cal)! // clocks go back at 02:00 BST
    #expect(r.duration == 3 * 3600)
}
```

- [ ] **Step 2: Run, expect FAIL.** `cd Shared && swift test --filter VoiceTasksTests`
- [ ] **Step 3: Implement**

In `ParsedTask`: add the three properties, init params `pastFrom: String? = nil, pastTo: String? = nil, pastGuessed: Bool? = nil`, CodingKeys `pastFrom = "past_from", pastTo = "past_to", pastGuessed = "past_guessed"` (optionals decode when absent). In `DraftTask`: add `past`, `pastGuessed` and init params. In `VoiceTasks`:

```swift
private static func wireFormat(_ cal: Calendar) -> DateFormatter {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = Calendar(identifier: .gregorian); f.timeZone = cal.timeZone
    f.dateFormat = "yyyy-MM-dd HH:mm"; f.isLenient = false
    return f
}
/// The device's local time as `parse-tasks` reads it.
public static func wireNow(_ d: Date, calendar: Calendar = .current) -> String { wireFormat(calendar).string(from: d) }
/// A spoken past range, or nil unless both ends read and the end is later.
public static func past(_ from: String?, _ to: String?, calendar: Calendar = .current) -> DateInterval? {
    let f = wireFormat(calendar)
    guard let a = from.flatMap(f.date(from:)), let b = to.flatMap(f.date(from:)), b > a else { return nil }
    return DateInterval(start: a, end: b)
}
```

In `drafts`, add `calendar: Calendar = .current`; build `let past = past(p.pastFrom, p.pastTo, calendar: calendar)`; pass `estimateMin: past == nil ? p.estimateMin : nil`, `past: past, pastGuessed: past != nil && p.pastGuessed == true`.

In `ParseTasks.swift`: `ParseRequest` gains `let now: String`; `parseTasks(..., now: Date = .now)` sends `VoiceTasks.wireNow(now)`.

- [ ] **Step 4: Run** `cd Shared && swift test` → all PASS.
- [ ] **Step 5: Commit** `git add Shared/Sources/Core/VoiceTasks.swift Shared/Sources/StintData/Sync/ParseTasks.swift Shared/Tests/CoreTests/VoiceTasksTests.swift && git commit -m "feat(voice): past ranges on dictated rows; send the device's time"`

### Task 3: Added rows name their task; past rows save as done tasks

**Files:** Modify `Shared/Sources/StintData/Added.swift`, `Shared/Sources/StintData/DayPlanning.swift`, `SharedUI/DictateModel.swift`, `iOS/PhoneSync.swift`; Test `Shared/Tests/StintDataTests/AddedTests.swift`, `DayPlanningTests.swift`

**Interfaces:**
- Consumes: `DraftTask.past` (Task 2).
- Produces: `Ledger.addTime(_:projectID:in:taken:device:now:taskID: UUID? = nil)`; trims copy `firstTaskID` onto split pieces. `public struct PastTime: Equatable { public let taskID: UUID, projectID: UUID, span: DateInterval }`. `DayPlanning.savePast(_ rows: [DraftTask], projects: [Project], in: ModelContext, now: Date) throws -> [PastTime]`. `DayPlanning.save` ignores rows with `past != nil`. `DictateModel.savePast(in:) throws -> [PastTime]`. `PhoneSync.addTime(_ projectID: UUID, _ span: DateInterval, taskID: UUID? = nil) -> Bool`.

- [ ] **Step 1: Failing tests**

`AddedTests.swift` (use the file's `ctx()`, `iv`, `at` helpers):

```swift
@Test func addedRowsNameTheirTaskAndPiecesKeepIt() throws {
    let c = try ctx(), task = UUID(), p = UUID()
    let rows = try Ledger.addTime(c, projectID: p, in: iv(10, 50), taken: [iv(20, 30)], device: Ledger.phone, now: at(60), taskID: task)
    #expect(rows.count == 2 && rows.allSatisfy { $0.firstTaskID == task })
    // Trim one row into two pieces with the file's existing trim call, as in its split test; every piece keeps `task`.
}
```

Write the trim half by copying the existing "trim to pieces" test in this file and asserting `firstTaskID == task` on every resulting row.

`DayPlanningTests.swift`:

```swift
@Test func pastRowsAreDoneAndStayOutOfThePlan() throws {
    let (ctx, a, _) = try setup()
    let c = card(ctx, a, "Invoice")
    let span = DateInterval(start: t0 - 3600, duration: 2400)
    var rows = VoiceTasks.drafts([parsed("Gazebo", nil, project: a.id), parsed("Invoice", c.id), parsed("Plan", nil, project: a.id)], projectIDs: [a.id])
    rows[0].past = span; rows[1].past = span
    let plan = try DayPlanning.save(rows, added: [], projects: [a], in: ctx, now: t0)
    #expect(try all(ctx).filter { plan.contains($0.id) }.map(\.title) == ["Plan"])
    let past = try DayPlanning.savePast(rows, projects: [a], in: ctx, now: t0)
    let gazebo = try all(ctx).first { $0.title == "Gazebo" }!
    #expect(past == [PastTime(taskID: gazebo.id, projectID: a.id, span: span), PastTime(taskID: c.id, projectID: a.id, span: span)])
    #expect(gazebo.doneAt == span.end && c.doneAt == span.end && gazebo.source == "voice" && c.updatedAt == t0)
}
```

- [ ] **Step 2: Run, expect FAIL.** `cd Shared && swift test --filter "AddedTests|DayPlanningTests"`
- [ ] **Step 3: Implement**

`Added.swift`: `addTime` gains `taskID: UUID? = nil` and passes it to `insert`; `insert` gains `taskID: UUID?` and sets `firstTaskID: taskID` in the `SessionRecord` init. Every trim path that inserts a piece passes the source row's `firstTaskID`.

`DayPlanning.swift`: in `save`, `for d in rows where d.checked && d.past == nil`. Add:

```swift
/// A past row's task and the range to add for it (spec 2026-12-03).
public struct PastTime: Equatable, Sendable { public let taskID: UUID, projectID: UUID, span: DateInterval }

/// Past rows become done tasks, or mark their matched card done. Their time is added afterwards, by Add time.
public static func savePast(_ rows: [DraftTask], projects: [Project], in ctx: ModelContext, now: Date) throws -> [PastTime] {
    let cards = Dictionary(open(try ctx.fetch(FetchDescriptor<TaskItem>())).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let byID = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    var out: [PastTime] = []
    for d in rows where d.checked {
        guard let span = d.past else { continue }
        let t: TaskItem
        if let id = d.taskID {
            guard let c = cards[id] else { continue } // finished or deleted elsewhere meanwhile
            t = c
        } else {
            let title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, let p = d.projectID.flatMap({ byID[$0] }) else { continue }
            t = TaskItem(title: title, source: "voice", now: now)
            ctx.insert(t); t.project = p
        }
        t.doneAt = span.end; t.updatedAt = now
        if let pid = t.project?.id { out.append(PastTime(taskID: t.id, projectID: pid, span: span)) }
    }
    try ctx.save()
    return out
}
```

`DictateModel.swift`, beside `savePlan`:

```swift
func savePast(in ctx: ModelContext) throws -> [PastTime] {
    createNewProjects(in: ctx)
    return try DayPlanning.savePast(rows, projects: projects, in: ctx, now: .now)
}
```

`PhoneSync.addTime`: add `taskID: UUID? = nil`, pass `taskID: taskID` to `Ledger.addTime`.

- [ ] **Step 4: Run** `cd Shared && swift test` → all PASS (fuzz included).
- [ ] **Step 5: Commit** `git add Shared/Sources/StintData/{Added,DayPlanning}.swift Shared/Tests/StintDataTests/{AddedTests,DayPlanningTests}.swift SharedUI/DictateModel.swift iOS/PhoneSync.swift && git commit -m "feat(voice): past rows save as done tasks; added time names its task"`

### Task 4: What a past row adds

**Files:** Modify `SharedUI/AddTime.swift`; Create `iOSTests/SpokenPastTests.swift`

**Interfaces:**
- Consumes: `AddTimeCheck.make(from:to:taken:now:name:)`, `AddPress`, `Taken(projectID:span:)`, `DraftTask.past`.
- Produces: `AddTimeCheck.spoken(_ span: DateInterval, taken: [Taken], now: Date, name: (UUID) -> String) -> AddTimeCheck`; `AddTimeCheck.spoken(_ rows: [DraftTask], taken: [Taken], now: Date, name: (UUID) -> String) -> [UUID: AddTimeCheck]`; `AddPress.same(_ shown: [DateInterval], _ fresh: [DateInterval]) -> Bool`; `PastRange.make(day: Date, from: Date, to: Date, calendar: Calendar = .current) -> DateInterval?`; `PastRange.text(_ r: DateInterval, now: Date, calendar: Calendar = .current) -> String`.

- [ ] **Step 1: Failing tests** (`iOSTests/SpokenPastTests.swift`)

```swift
import Foundation
import Testing
import Core
import StintData
@testable import Stint

@MainActor @Suite struct SpokenPastTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ m: Double) -> Date { t0 + m * 60 }
    func iv(_ a: Double, _ b: Double) -> DateInterval { DateInterval(start: at(a), end: at(b)) }
    let acme = UUID()
    func name(_ id: UUID) -> String { id == acme ? "Acme" : "Other" }

    @Test func cutAtNowAndFuture() {
        #expect(AddTimeCheck.spoken(iv(10, 50), taken: [], now: at(30), name: name).free == [iv(10, 30)])
        #expect(AddTimeCheck.spoken(iv(40, 50), taken: [], now: at(30), name: name).problem == "That time is still to come")
    }

    @Test func recordedTimeIsLeftOut() {
        let c = AddTimeCheck.spoken(iv(0, 40), taken: [Taken(projectID: acme, span: iv(15, 30))], now: at(60), name: name)
        #expect(c.free == [iv(0, 15), iv(30, 40)] && c.note?.hasPrefix("Acme was recorded") == true)
        #expect(AddTimeCheck.spoken(iv(15, 30), taken: [Taken(projectID: acme, span: iv(0, 40))], now: at(60), name: name).problem == "All of this time is already recorded.")
    }

    @Test func aLaterRowCantCountWhatAnEarlierOneAdds() {
        var a = DraftTask(title: "A", projectID: acme, estimateMin: nil, estimateGuessed: false); a.past = iv(0, 30)
        var b = DraftTask(title: "B", projectID: acme, estimateMin: nil, estimateGuessed: false); b.past = iv(20, 40)
        var off = DraftTask(title: "C", projectID: acme, estimateMin: nil, estimateGuessed: false, checked: false); off.past = iv(0, 40)
        let c = AddTimeCheck.spoken([a, b, off], taken: [], now: at(60), name: name)
        #expect(c[a.id]?.free == [iv(0, 30)] && c[b.id]?.free == [iv(30, 40)] && c[off.id] == nil)
    }

    @Test func rangeFromPickers() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let day = cal.startOfDay(for: t0)
        let r = PastRange.make(day: day, from: day + 13.5 * 3600 + 86400 * 5, to: day + 14 * 3600 - 86400, calendar: cal) // only hour and minute count
        #expect(r == DateInterval(start: day + 13.5 * 3600, end: day + 14 * 3600))
        #expect(PastRange.make(day: day, from: day + 3600, to: day + 3600, calendar: cal) == nil)
    }

    @Test func sameAmountsAllowTheWiresSlack() {
        #expect(AddPress.same([iv(0, 10)], [DateInterval(start: at(0) + 0.0004, end: at(10))]))
        #expect(!AddPress.same([iv(0, 10)], [iv(0, 9)]))
        #expect(AddPress.same([], []))
    }
}
```

- [ ] **Step 2: Run, expect FAIL.** `xcodebuild test -project Stint.xcodeproj -scheme StintPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath DerivedData-past -only-testing:StintPhoneTests/SpokenPastTests` (check the test target name in `project.yml`, line ~137; `xcodegen generate` first since a file was added).
- [ ] **Step 3: Implement in `SharedUI/AddTime.swift`**

```swift
extension AddTimeCheck {
    /// A spoken past range (spec 2026-12-03): up to now, then as Add time checks it.
    static func spoken(_ span: DateInterval, taken: [Taken], now: Date, name: (UUID) -> String) -> AddTimeCheck {
        guard span.start < now else { return .init(problem: "That time is still to come") }
        return make(from: span.start, to: min(span.end, now), taken: taken, now: now, name: name)
    }

    /// Each ticked past row, in order: a row can't count time an earlier one will add.
    static func spoken(_ rows: [DraftTask], taken: [Taken], now: Date, name: (UUID) -> String) -> [UUID: AddTimeCheck] {
        var taken = taken, out: [UUID: AddTimeCheck] = [:]
        for d in rows where d.checked {
            guard let span = d.past else { continue }
            let c = spoken(span, taken: taken, now: now, name: name)
            out[d.id] = c
            taken += c.free.map { Taken(projectID: d.projectID ?? UUID(), span: $0) }
        }
        return out
    }
}

/// The range a past row's pickers give.
enum PastRange {
    static func make(day: Date, from: Date, to: Date, calendar cal: Calendar = .current) -> DateInterval? {
        func on(_ t: Date) -> Date? { let c = cal.dateComponents([.hour, .minute], from: t); return cal.date(bySettingHour: c.hour!, minute: c.minute!, second: 0, of: day) }
        guard let a = on(from), let b = on(to), b > a else { return nil }
        return DateInterval(start: a, end: b)
    }
    /// "13:30 to 14:10", with "Yesterday" before it when it was.
    static func text(_ r: DateInterval, now: Date, calendar cal: Calendar = .current) -> String {
        let t = "\(clockText(r.start)) to \(clockText(r.end))"
        return cal.isDate(r.start, inSameDayAs: now) ? t : "Yesterday \(t)"
    }
}
```

Refactor `AddPress.make` to use a new `static func same(_ shown: [DateInterval], _ fresh: [DateInterval]) -> Bool` holding the count/amount/edge comparison (without the `!fresh.isEmpty` guard, which stays in `make`). Behaviour of `make` unchanged.

- [ ] **Step 4: Run** the iPhone suite and the Mac suite (Mac uses `AddPress` too): `xcodebuild test ... -scheme StintMac -destination 'platform=macOS' -derivedDataPath DerivedData-past-mac PRODUCT_BUNDLE_IDENTIFIER=dev.stint.mac.alt3` → PASS.
- [ ] **Step 5: Commit** `git add SharedUI/AddTime.swift iOSTests/SpokenPastTests.swift && git commit -m "feat(voice): what a spoken past range adds, checked as Add time checks it"` (if `xcodegen` changed `Stint.xcodeproj`, include only the project file lines for the new test file, never `project.yml`).

### Task 5: Plan my day / Speak show and save past rows

**Files:** Modify `iOS/UI/PlanDayView.swift`

**Interfaces:**
- Consumes: everything above; `sync.taken(now:)`, `sync.addTime(_:_:taskID:)`, `Row`, `WordStyle`, `Theme`.

- [ ] **Step 1: Ramble rows.** In `ramble`, the heard row's value becomes `Text([projectName(d), d.past.map { PastRange.text($0, now: .now) }].compactMap { $0 }.joined(separator: ", "))`.

- [ ] **Step 2: Check rows.** In `check`, compute once per render `let past = AddTimeCheck.spoken(m.rows, taken: sync.taken(now: .now), now: .now, name: projectTitle)` (`projectTitle(id)` = the project's name or "A project"). In `row`, pass `past[v.id]`; when `v.past` is set and the row is checked, under the project line add:

```swift
if let r = v.past {
    Button(PastRange.text(r, now: .now)) { editing = v.id }
        .buttonStyle(WordStyle(weight: .regular)).foregroundStyle(v.pastGuessed ? Theme.soft : Theme.ink)
        .accessibilityHint(v.pastGuessed ? "A guess. Change the times" : "Change the times")
    if let c = check {
        Text(c.problem ?? c.note ?? "Adds \(spentText(c.sec))").font(.stint(15))
            .foregroundStyle(c.problem == nil ? Theme.soft : Theme.error)
    }
}
```

- [ ] **Step 3: Range sheet.** `@State private var editing: UUID?`. `.sheet(item:)` on a small identifiable wrapper of the row id shows: a Day `Picker` (Today, Yesterday) and From / To `DatePicker(displayedComponents: .hourAndMinute)` in `Row`s (92 pt label column), "To must be after From" in `Theme.error` when `PastRange.make` gives nil, and Done (disabled then) which sets `rows[i].past = range; rows[i].pastGuessed = false`, and Cancel. Initial values from the row's range; Day is Today when `Calendar.current.isDateInToday(r.start)`.

- [ ] **Step 4: Save flow.** Change the save button to `save(m, shown: past)` and `save` to:

```swift
private func save(_ m: DictateModel, shown: [UUID: AddTimeCheck]) {
    let now = Date.now
    let fresh = AddTimeCheck.spoken(m.rows, taken: sync.taken(now: now), now: now, name: projectTitle)
    guard fresh.keys == shown.keys, fresh.allSatisfy({ id, f in AddPress.same(shown[id]!.free, f.free) }) else {
        m.message = "Some times changed. Check them and press again."; return // the next render shows the new amounts
    }
    do {
        let ids = try m.savePlan(added: added, in: ctx)
        let pasts = try m.savePast(in: ctx)
        guard !ids.isEmpty || !pasts.isEmpty else { m.message = "Those tasks are already done. Say or add another."; return }
        var lost = false
        for p in pasts where p.span.start < now {
            let span = DateInterval(start: p.span.start, end: min(p.span.end, now)) // nothing free: addTime inserts nothing and succeeds
            if !sync.addTime(p.projectID, span, taskID: p.taskID) { lost = true }
        }
        if lost { m.rows.removeAll(where: \.checked); m.message = "Couldn't add the time. Use Add time."; return } // tasks are saved: don't save them twice
        pings.busy = false
        if adding {
            if sync.today.isPlanned && !ids.isEmpty { sync.setPlan { p in p.taskIDs += ids.filter { !p.taskIDs.contains($0) } } }
            sync.boardChanged(); close()
        } else if ids.isEmpty {
            sync.boardChanged(); m.startOver() // only past rows: still unplanned, the question stays
        } else {
            sync.setPlan { $0.taskIDs = ids; $0.skipped = false }
            sync.syncSoon()
        }
    } catch { m.message = "Couldn't save: \(error.localizedDescription)" }
}
```

- [ ] **Step 5: Build and run the suites.** `xcodegen generate`, iPhone `xcodebuild test` (as Task 4) and Mac build/test with the alt bundle id → PASS.
- [ ] **Step 6: Simulator check.** Build the iPhone app, sign in locally (Mailpit), start a stint so there is recorded time, then run Speak with `STINT_PLAN_SAY="I forgot to enter, between 1:30 and 2:10 I picked up a gazebo for Acme"` (DEBUG hook in `begin()`; set via `SIMCTL_CHILD_STINT_PLAN_SAY` on `xcrun simctl launch`). Expect the row with its range and "Adds …"; save; the day line shows the stretch and Done shows the task. Screenshot. Needs the local `parse-tasks` served with an AI key (`supabase functions serve`); if none is set, fake the request in a unit test instead and say so.
- [ ] **Step 7: Commit** `git add iOS/UI/PlanDayView.swift && git commit -m "feat(phone): say past tasks in Plan my day and Speak; their time is added"`

### Task 6: Ship

- [ ] Final review of the whole diff (superpowers:requesting-code-review).
- [ ] Full suites: `cd Shared && swift test`, `deno test` in `supabase/functions/parse-tasks`, iPhone and Mac `xcodebuild test` (alt bundle id, own derivedDataPath).
- [ ] Ask the user for the hosted `parse-tasks` deploy: `supabase functions deploy parse-tasks`. The app works without it (no past fields come back), so the push and install don't wait on it.
- [ ] Before install/push: check other sessions (`list_sessions {"linked": true}`) and `git status`; nothing of theirs staged. `git pull --rebase` onto `origin/main`, re-run suites if anything came in, `git push origin main`.
- [ ] Install phone then Mac with the recipe the Add time ship used (`.superpowers/sdd/2026-11-30-add-time/progress.md`, memory "track-from-phone"): nothing running or unsynced, back up Mac data, the Mac build includes the user's uncommitted `Switcher.swift` but never commits it.
- [ ] Device check with the user: the gazebo sentence in Speak on the iPhone; the stretch shows on both day lines.
