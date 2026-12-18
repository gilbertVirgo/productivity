import SwiftUI
import AVFoundation
import Observation
import Core
import StintData

/// Planning by talking (spec 2026-12-15 §4.2). Stint speaks, then listens until a pause of 2.5 s (4 s after "and…", "um"), asks `plan-day`,
/// puts its changes on the day at once and speaks again. It listens while it speaks too: your words cut it off (VOICE.md rule 9).
/// Cancel puts the day back as it was when it opened; Done keeps it.
@MainActor @Observable
final class TalkModel: NSObject, AVSpeechSynthesizerDelegate {
    enum Phase: Equatable { case waiting, listening, thinking, speaking }
    let mode: TalkMode
    var phase: Phase = .waiting
    /// Your words: as they are heard, then your last turn.
    var heard = ""
    /// Stint's latest words.
    var said = ""
    var turns: [PlanTurn] = []
    var muted = false
    /// Held down: listening until you let go, whatever the pauses (VOICE.md rule 2). Works when muted too, so Mute plus
    /// hold is push to talk.
    var holding = false
    var typing = false
    var message: String?
    /// What Stint offered at the end: to start a task, or (winding down) the day's picture.
    var offerStart: TaskItem?
    var picture = false
    let speech = SpeechCapture()
    @ObservationIgnored private let source: TimelineSource
    @ObservationIgnored private let ask: (PlanRequest) async throws -> PlanReply
    @ObservationIgnored private let stints: () -> [(taskID: UUID?, sec: Int)]
    @ObservationIgnored private let opening: Planning.Opening
    @ObservationIgnored private var applied: [Planning.Applied] = []
    @ObservationIgnored private let voice = AVSpeechSynthesizer()
    @ObservationIgnored private var pause: Task<Void, Never>?
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var closed = false
    @ObservationIgnored private let opener: String?
    /// How far into `said` the voice has got (UTF-16), for telling its echo from you.
    @ObservationIgnored private var spokenTo = 0
    /// Words of this take before you cut in: Stint's echo, left out of your turn.
    @ObservationIgnored private var cutAt = 0

    /// `ask`: the `plan-day` call; `stints`: past stints' tasks and focused seconds, for usual lengths. `opener`: Stint's first
    /// words when not its usual ones (a check-in's Talk).
    init(mode: TalkMode, source: TimelineSource, ask: @escaping (PlanRequest) async throws -> PlanReply,
         stints: @escaping () -> [(taskID: UUID?, sec: Int)], opener: String? = nil) {
        self.mode = mode; self.source = source; self.ask = ask; self.stints = stints; self.opener = opener
        opening = Planning.Opening.take(source.context, day: .now)
        super.init()
        voice.delegate = self
        speech.onText = { [weak self] in self?.heard($0) }
        speech.onEnded = { [weak self] in self?.endTurn() }
    }

    /// Stint's first words.
    func start() {
        guard turns.isEmpty else { return }
        if let opener { say(opener); return }
        let planned = Planning.planned(source.context, day: .now)
        say(Talk.opener(mode, unfinished: planned.map(\.shownTitle), morning: planned.isEmpty && Calendar.current.component(.hour, from: .now) < 12))
    }

    /// A tap on the panel: stops Stint talking and listens, or ends your turn.
    func tap() {
        switch phase {
        case .speaking: voice.stopSpeaking(at: .immediate); speech.cancel(); listen()
        case .listening: endTurn()
        case .waiting: listen()
        case .thinking: break
        }
    }

    /// A press held on the panel: stops Stint talking and listens until `holdEnd`.
    func holdStart() {
        guard !closed, phase != .thinking else { return }
        holding = true; pause?.cancel()
        switch phase {
        case .speaking: voice.stopSpeaking(at: .immediate); speech.cancel(); listen()
        case .waiting: listen()
        case .listening, .thinking: break
        }
    }

    func holdEnd() {
        guard holding else { return }
        holding = false
        endTurn()
    }

    func toggleMute() {
        muted.toggle()
        if muted { pause?.cancel(); speech.cancel(); if phase == .listening { phase = .waiting } } else if phase == .waiting { listen() }
    }

    func toggleTyping() {
        typing.toggle()
        if typing { pause?.cancel(); speech.cancel(); if phase == .listening { phase = .waiting } } else if phase == .waiting { listen() }
    }

    func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, phase != .thinking else { return }
        if voice.isSpeaking { voice.stopSpeaking(at: .immediate) }
        pause?.cancel(); speech.cancel()
        heard = t; message = nil; phase = .thinking
        turns.append(PlanTurn(role: "user", text: t))
        asking = Task { await reply() }
    }

    func cancel() {
        close()
        do { try opening.restore(source.context, applied: applied, device: source.device, now: .now) } catch { source.context.rollback() }
        source.tasksChanged()
    }

    func done() { close() }

    /// "Start Invoice December now?" answered Start.
    func startOffered(_ t: TaskItem) { offerStart = nil; source.tap(t) }

    // MARK: turns

    private func say(_ text: String) {
        said = text; spokenTo = 0
        turns.append(PlanTurn(role: "assistant", text: text))
        phase = .speaking
        #if os(iOS)
        // Play and record at once, with the system's echo cancellation, so you can cut in.
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat,
                                                         options: [.defaultToSpeaker, .duckOthers, .allowBluetoothA2DP])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        voice.speak(AVSpeechUtterance(string: text))
        listen(over: true)
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString r: NSRange, utterance u: AVSpeechUtterance) {
        Task { @MainActor in self.spokenTo = max(self.spokenTo, r.upperBound) }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        // A fresh take, so Stint's echo isn't in your words: after a moment, so the speakers' last words aren't either.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            if self.phase == .speaking { self.speech.cancel(); self.listen() }
        }
    }

    /// `over`: while Stint speaks, listening only for you cutting in; the phase stays `.speaking`.
    private func listen(over: Bool = false) {
        guard !closed else { return }
        guard (!muted || holding), !typing else { if !over { phase = .waiting }; return }
        pause?.cancel(); heard = ""; message = nil; cutAt = 0
        if !over { phase = .listening }
        let want: Phase = over ? .speaking : .listening
        Task {
            await speech.start(base: "")
            if case let .unavailable(why) = speech.mode { if !over { message = why; typing = true; phase = .waiting } }
            else if closed || (phase != want && phase != .listening) { speech.cancel() } // over: you may have cut in already
        }
    }

    private func heard(_ text: String) {
        if phase == .speaking {
            // Until you cut in, what the mic hears is only ever checked, never your turn: it may be Stint's own voice.
            let so = (said as NSString).substring(to: min(spokenTo, (said as NSString).length))
            guard let at = Talk.cutIn(text, said: so) else { return }
            voice.stopSpeaking(at: .immediate) // you cut in: the rest of this take is your turn, from your first word
            cutAt = at
            phase = .listening
        }
        guard phase == .listening else { return }
        heard = text.split(whereSeparator: \.isWhitespace).dropFirst(cutAt).joined(separator: " ")
        pause?.cancel()
        guard !holding else { return }
        // Long enough to think mid-sentence; longer still when you trail off ("and…", "um").
        let wait = Talk.trailsOff(heard) ? 4000 : 2500
        pause = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(wait))
            guard !Task.isCancelled else { return }
            self?.endTurn()
        }
    }

    private func endTurn() {
        pause?.cancel()
        guard phase == .listening else { return }
        speech.cancel()
        let t = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { phase = .waiting } else { send(t) }
    }

    private func reply() async {
        let ctx = source.context, now = Date.now, day = Calendar.current.startOfDay(for: now)
        let usual = Planning.usual(ctx, stints: stints())
        let bars = DayModel.make(source, day: day, all: true).bars
        let todayMin = bars.reduce(into: [UUID: Int]()) { m, b in
            if let t = b.taskID { m[t, default: 0] += b.focusedSec / 60 }
        }
        let request = PlanRequest.make(ctx, turns: turns, mode: mode, plan: Planning.plan(ctx, day: day, workday: Workday.both), now: now,
                                       usual: usual, todayMin: todayMin, bars: bars.map { ($0.taskID, DateInterval(start: $0.start, end: $0.end)) })
        let r: PlanReply
        do { r = try await ask(request) } catch {
            guard !closed else { return }
            message = (error as? NotSignedIn)?.errorDescription ?? (error as? PlanningUnavailable)?.errorDescription
                ?? "Couldn’t reach Stint. Check your connection and try again."
            phase = .waiting
            return
        }
        guard !closed else { return }
        do {
            let a = try Planning.apply(r, ctx, day: day, now: .now, workday: Workday.both, usual: usual,
                                       recorded: source.recordedSpans(now: .now), device: source.device)
            applied.append(a)
            offerStart = a.offerStart.flatMap { Ledger.task(ctx, $0) }
            picture = picture || a.picture
        } catch { ctx.rollback(); message = cantSave }
        source.tasksChanged()
        say(r.say)
    }

    private func close() {
        closed = true
        asking?.cancel(); pause?.cancel(); speech.cancel()
        if voice.isSpeaking { voice.stopSpeaking(at: .immediate) }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
}

/// The conversation: over the lower half of the phone's screen, or (`thread`) the Mac window's right-hand column with the
/// thread, latest at the bottom.
struct TalkView: View {
    let model: TalkModel
    var thread = false
    let close: () -> Void
    /// Winding down on the phone: shows the day's picture to share.
    var share: (() -> Void)?
    @State private var typed = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Cancel") { model.cancel(); close() }.accessibilityHint("Puts the day back as it was")
                Spacer()
                Text(model.mode == .plan ? "Plan today" : "Wind down").font(.stint(17, .bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { model.done(); close() }
            }
            .buttonStyle(WordStyle()).frame(minHeight: 44)
            // A tap here stops Stint talking and listens, or ends your turn.
            VStack(alignment: .leading, spacing: 12) {
                if thread { lines } else {
                    if !model.heard.isEmpty { Text(model.heard).font(.stint(15)).foregroundStyle(Theme.soft).lineLimit(3) }
                    Text(model.said).font(.stint(21, .semibold)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                if !model.typing { TalkLevel(on: model.phase == .listening, speech: model.speech) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture { model.tap() }
            if let m = model.message { Text(m).font(.stint(15)).foregroundStyle(Theme.error).fixedSize(horizontal: false, vertical: true) }
            offers
            if !model.typing { TalkKey(model: model) }
            controls
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.paper)
        .overlay(alignment: .top) { if !thread { Rule() } }
        .onAppear { model.start() }
        .onDisappear { model.done() }
    }

    private var lines: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(model.turns.enumerated()), id: \.offset) { _, t in line(t.role == "user" ? "You" : "Stint", t.text, soft: false) }
                    if model.phase == .listening, !model.heard.isEmpty { line("You", model.heard, soft: true) }
                    Color.clear.frame(height: 1).id("end")
                }
            }
            .onChange(of: model.turns.count) { scroll.scrollTo("end") }
            .onChange(of: model.heard) { scroll.scrollTo("end") }
        }
    }

    private func line(_ who: String, _ text: String, soft: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(who).font(.stint(15, .semibold)).frame(width: 64, alignment: .leading)
            Text(text).font(.stint(15)).foregroundStyle(soft ? Theme.soft : Theme.ink).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var offers: some View {
        if let t = model.offerStart {
            HStack(spacing: 16) {
                Button("Start \(t.shownTitle)") { model.done(); close(); model.startOffered(t) }
                Button("Not yet") { model.offerStart = nil }
            }
            .buttonStyle(WordStyle())
        }
        if model.picture, let share {
            Button("Share the day’s picture") { model.done(); close(); share() }.buttonStyle(WordStyle())
        }
    }

    @ViewBuilder private var controls: some View {
        if model.typing {
            HStack(spacing: 12) {
                TextField("Type", text: $typed, prompt: Text("Say it here").foregroundStyle(Theme.soft)).font(.stint(17))
                    .onSubmit(sendTyped).submitLabel(.send)
                Button("Send", action: sendTyped).buttonStyle(WordStyle()).disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .frame(minHeight: 44).overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
        }
        HStack(spacing: 16) {
            Text(word).font(.stint(15, .semibold))
            Spacer()
            Button(model.muted ? "Unmute" : "Mute") { model.toggleMute() }.accessibilityLabel(model.muted ? "Unmute the microphone" : "Mute the microphone")
            Button(model.typing ? "Talk" : "Type") { model.toggleTyping() }
        }
        .buttonStyle(WordStyle(weight: .regular)).frame(minHeight: 44)
    }

    private var word: String {
        switch model.phase {
        case .listening: model.holding ? "Let go to send" : "Listening"
        case .thinking: "Thinking"
        case .speaking: model.muted || model.typing ? "Speaking" : "Talk to cut in"
        case .waiting: model.muted ? "Muted" : model.typing ? "" : "Tap to talk"
        }
    }

    private func sendTyped() { model.send(typed); typed = "" }
}

/// The Speak key in the conversation (DESIGN.md "Speak key"): hold to talk until you let go; a tap does what a tap on the
/// panel does. Signal while it hears you.
private struct TalkKey: View {
    let model: TalkModel

    var body: some View {
        let live = model.phase == .listening
        HStack(spacing: 10) {
            Image(systemName: "mic.fill").accessibilityHidden(true)
            Text(model.holding ? "Let go to send" : "Hold to talk")
        }
        .font(.stint(17, .semibold)).foregroundStyle(live ? Theme.ink : Theme.paper)
        .frame(maxWidth: .infinity, minHeight: 56).background(live ? Theme.signal : Theme.ink).contentShape(Rectangle())
        .onTapGesture { model.tap() }
        .onLongPressGesture(minimumDuration: 0.3, perform: model.holdStart) { if !$0 { model.holdEnd() } }
        .accessibilityElement(children: .ignore).accessibilityLabel(model.holding ? "Let go to send" : "Hold to talk")
        .accessibilityAddTraits(.isButton).accessibilityHint("Listens until you let go. Double-tap to talk or stop Stint.")
        .accessibilityAction { model.tap() }
        .accessibilityAction(named: "Hold to talk") { model.holding ? model.holdEnd() : model.holdStart() }
    }
}

/// The voice level: bars that follow the microphone while listening.
private struct TalkLevel: View {
    let on: Bool
    let speech: SpeechCapture
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var past: [Float] = Array(repeating: 0, count: 45)

    var body: some View {
        Canvas { ctx, size in
            let step = size.width / CGFloat(past.count)
            for (i, v) in past.enumerated() {
                let h = 6 + CGFloat(still ? (on ? 0.15 : 0) : v) * (size.height - 6)
                ctx.fill(Path(CGRect(x: CGFloat(i) * step, y: (size.height - h) / 2, width: step - 4, height: h)), with: .color(Theme.ink))
            }
        }
        .frame(height: 48)
        .onChange(of: speech.level) { _, v in past.removeFirst(); past.append(on ? v : 0) }
        .onChange(of: on) { _, now in if !now { past = Array(repeating: 0, count: past.count) } }
        .accessibilityHidden(true)
    }
}
