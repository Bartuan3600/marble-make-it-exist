import Foundation

/// PREVIEW: plays one routine for the demo flags with made-up items. Nothing is read and nothing
/// is written anywhere. The pill has no visible Demo tag: the window says "Demo. Nothing is written anywhere."
///
/// This file stands in for PipCore until `PillFace.routine` exists there: the sample items, the
/// order of the states and the pill's wording (`Wording`) all belong to PipCore later. The views
/// only draw the `PillLook` they are given, and they are the same for every kind of routine.
///
///     --demo-numbers                 3 rows in Numbers: offer, yes by itself after 4 s, done, leaves
///     --demo-routine=reminders       the same scene for one reminder   (also numbers, calendar, mail, finder)
/// Numbers and Finder start with 3 items, the others with 1: one item has no card, the pill says it all.
/// More words, after a comma or after `--demo-numbers=`:
///     one, two, many  1, 2 or 7 items
///     wait            the offer waits for the person's yes
///     fail            item 2 fails
///     unverified      item 2 is written but cannot be read back
///     why             the offer starts with the why lines open, and waits
///     hold-offer      stays on the offer   (also hold-working, hold-end)
/// For example: --demo-routine=reminders,two,fail,hold-end
/// Voice (made up too, no microphone): --demo-voice=approve|decline|narrow|info|unclear|nomic, see VoiceDemo.swift.
@MainActor
final class RoutineDemo {
    enum Outcome: Equatable { case filled, fail, unverified }
    enum Hold: Equatable { case offer, listen, heard, working, end }

    /// What kind of thing the routine makes. Only the words and the sample items differ.
    enum Kind: String, Equatable, CaseIterable {
        case numbers, reminders, calendar, mail, finder

        /// The app's name, for menus and for the destination line.
        var app: String {
            switch self {
            case .numbers: return "Numbers"
            case .reminders: return "Reminders"
            case .calendar: return "Calendar"
            case .mail: return "Mail"
            case .finder: return "Finder"
            }
        }

        /// One item and several, e.g. "row" and "rows".
        var noun: (one: String, many: String) {
            switch self {
            case .numbers: return ("row", "rows")
            case .reminders: return ("reminder", "reminders")
            case .calendar: return ("event", "events")
            case .mail: return ("draft", "drafts")
            case .finder: return ("file", "files")
            }
        }

        /// "Fill 3 rows", "Filling the row", "3 rows filled".
        var verb: (now: String, going: String, done: String) {
            switch self {
            case .numbers: return ("Fill", "Filling", "filled")
            case .reminders: return ("Save", "Saving", "saved")
            case .calendar: return ("Add", "Adding", "added")
            case .mail: return ("Write", "Writing", "written")
            case .finder: return ("Move", "Moving", "moved")
            }
        }

        /// The offer for one item names it, because no card does. "Follow up Larkspur Tea too?"
        func askOne(_ label: String) -> String {
            switch self {
            case .numbers: return "Log \(label) too?"
            case .finder: return "File \(label) too?"
            case .reminders, .calendar, .mail: return "\(label) too?"
            }
        }

        /// How many items the scene has when the flag does not say.
        var usualCount: Int {
            switch self {
            case .numbers, .finder: return 3
            case .reminders, .calendar, .mail: return 1
            }
        }

        /// What the person did by hand once, e.g. "logged INV-204".
        func byHand(_ caseID: String) -> String {
            switch self {
            case .numbers: return "logged \(caseID)"
            case .reminders: return "set a reminder for \(caseID)"
            case .calendar: return "planned the call for \(caseID)"
            case .mail: return "wrote the mail for \(caseID)"
            case .finder: return "filed \(caseID)"
            }
        }

        var undone: String {
            switch self {
            case .numbers: return "Undone. The rows are empty again."
            case .reminders: return "Undone. The reminders are gone."
            case .calendar: return "Undone. The events are gone."
            case .mail: return "Undone. The drafts are gone."
            case .finder: return "Undone. The files are back."
            }
        }

        func count(_ number: Int) -> String { number == 1 ? "1 \(noun.one)" : "\(number) \(noun.many)" }
    }

    struct Script: Equatable {
        var kind = Kind.numbers
        var outcome = Outcome.filled
        var itemCount = Kind.numbers.usualCount
        /// Says yes by itself after `offerSeconds`.
        var yesByItself = true
        /// The offer starts with the why lines open.
        var whyOpen = false
        var hold: Hold?
        /// `--demo-voice`: the mic part of the scene. nil: a scene without voice.
        var voice: VoiceScene?

        /// nil when none of the flags is there. The words of all of them count together.
        init?(arguments: [String]) {
            let given = arguments.filter { argument in
                Self.flags.contains { argument == $0 || argument.hasPrefix($0 + "=") }
            }
            guard !given.isEmpty else { return nil }
            let words = given.flatMap { $0.drop(while: { $0 != "=" }).dropFirst().split(separator: ",") }
            if let kind = words.lazy.compactMap({ Kind(rawValue: String($0)) }).first {
                self.kind = kind
                itemCount = kind.usualCount
            }
            if given.contains(where: { $0.hasPrefix(Self.voiceFlag) }) { voice = VoiceScene() }
            for word in words {
                if let answer = VoiceScene.Answer(rawValue: String(word)) { voice?.answer = answer }
                switch word {
                case "nomic": voice?.micAvailable = false
                case "talk": voice?.talk = true
                case "stop": voice?.stop = true
                case "hold-listen": hold = .listen
                case "hold-heard": hold = .heard
                case "wait": yesByItself = false
                case "why": whyOpen = true
                case "fail": outcome = .fail
                case "unverified": outcome = .unverified
                case "one": itemCount = 1
                case "two": itemCount = 2
                case "many": itemCount = 7
                case "hold-offer": hold = .offer
                case "hold-working": hold = .working
                case "hold-end": hold = .end
                default: break
                }
            }
        }

        private static let voiceFlag = "--demo-voice"
        private static let flags = ["--demo-numbers", "--demo-routine", voiceFlag]
    }

    enum Stage: Equatable {
        case off
        case offer
        case working(item: Int)
        case done
        case failed(item: Int)
        case unverified(item: Int)
        /// The person pressed Stop while this item was in work.
        case stopped(item: Int)
        case undoing
        case undone
    }

    /// The pill's wording for a routine. PipCore's job later; kept in one place until then.
    /// One item has no card, so its lines name the item or the thing instead of counting.
    enum Wording {
        static func offer(_ kind: Kind, _ routine: RoutineLook) -> String {
            if routine.items.count == 1, let only = routine.items.first { return kind.askOne(only.label) }
            return "Same for the other \(routine.remainingCount)?"
        }
        static func working(_ kind: Kind, item: Int, of total: Int) -> String {
            total == 1 ? "\(kind.verb.going) the \(kind.noun.one)" : "\(kind.noun.one.capitalized) \(item) of \(total)"
        }
        static func done(_ kind: Kind, items: Int, elapsedMS: Int?) -> String {
            let made = "\(kind.count(items)) \(kind.verb.done)"
            guard let elapsedMS else { return made }
            return "\(made) · \(max(1, Int((Double(elapsedMS) / 1000).rounded()))) s"
        }
        static func failed(_ kind: Kind, item: Int, of total: Int) -> String {
            total == 1 ? "The \(kind.noun.one) was not \(kind.verb.done). Nothing changed."
                       : "Stopped at \(kind.noun.one) \(item). Nothing else changed."
        }
        /// Never "Nothing else changed": the item may be in the app.
        static func unverified(_ kind: Kind, item: Int, of total: Int) -> String {
            total == 1 ? "Couldn't check the \(kind.noun.one)." : "Couldn't check \(kind.noun.one) \(item)."
        }
        static func stopped(_ kind: Kind, item: Int, of total: Int) -> String {
            total == 1 ? "Stopped." : "Stopped at \(kind.noun.one) \(item)."
        }
        static let undoing = "Taking it back"
        /// Short: the destination has its own line on the card.
        static func what(_ kind: Kind, items: Int) -> String { "\(kind.verb.now) \(kind.count(items)) in \(kind.app)" }
        static func reason(_ kind: Kind, learnedFrom: [String], items: Int) -> String {
            guard let last = learnedFrom.last else { return "" }
            return "You \(kind.byHand(last)) by hand. \(items == 1 ? "This is" : "These are") the same kind."
        }
        static func source(verifiedRuns: Int?) -> String {
            guard let verifiedRuns, verifiedRuns > 0 else { return "" }   // unknown: the line is not drawn
            return verifiedRuns == 1 ? "Learned from 1 verified run" : "Learned from \(verifiedRuns) verified runs"
        }
    }

    static let offerSeconds = 4.0
    static let writeSeconds = 1.0
    static let checkSeconds = 1.0
    static let endSeconds = 8.0
    static let shortSeconds = 3.0

    let script: Script
    /// The look to draw (nil: nothing), and whether the dog nods (on yes).
    var onChange: (PillLook?, _ nod: Bool) -> Void = { _, _ in }

    private(set) var stage = Stage.off
    private var routine: RoutineLook
    private var outcome = Outcome.filled
    private var whyPinned = false
    private var hovering = false
    private var startedAt = Date()
    /// Counts up whenever a new step begins; a sleeping older step then does nothing.
    private var run = 0
    /// The mic and what was heard, as the pill shows it. nil: this scene has no voice, or it is over.
    private var voice: VoiceFace?
    /// Like `run`, for the mic part only: a spoken "stop" must not end the writing loop it interrupts.
    private var ear = 0
    /// The talk key or the talk chip is held down.
    private(set) var isTalking = false
    /// Everything the made-up person wanted to say in this turn was heard.
    private var heardAll = false
    /// "Listen after offers" in Settings. Asked each time an offer appears. Off: the mic is never used.
    var listensAfterOffers: () -> Bool = { true }

    init(script: Script) {
        self.script = script
        routine = Self.sample(script.kind, items: script.itemCount)
    }

    var kind: Kind { script.kind }
    var isOnScreen: Bool { stage != .off }

    /// The pill's keys are wanted while the offer is up (yes, why, wave off) and while items are
    /// being written (the wave-off key is Stop).
    var wantsKeys: Bool {
        switch stage {
        case .offer, .working: return true
        default: return false
        }
    }

    /// The keys to hold right now. The talk key only while the pill shows the mic chip.
    var keys: [PillKey] {
        switch stage {
        case .done: return [.yes, .waveOff]    // a treat for Eti (Treat.swift); the wave-off key closes the result
        case .failed, .unverified, .stopped: return [.waveOff]
        default: break
        }
        guard wantsKeys else { return [] }
        return voice?.micAvailable == true ? PillKey.basic + [.speak] : PillKey.basic
    }

    // MARK: What the person does

    /// Shows the offer. `outcome` nil: the one from the launch flag.
    func play(_ outcome: Outcome? = nil) {
        guard stage == .off else { return }
        self.outcome = outcome ?? script.outcome
        routine = Self.sample(kind, items: script.itemCount)
        whyPinned = script.whyOpen
        stage = .offer
        // "Listen after offers" off is the same as no microphone: no mic chip, the offer as it was before voice.
        voice = script.voice.map { VoiceFace(micAvailable: $0.micAvailable && listensAfterOffers()) }
        if let scene = script.voice, voice?.micAvailable == true {
            // The spoken answer decides (or a key does): no yes by itself.
            if scene.talk {
                publish()
                talkByItself()
            } else {
                listen()              // the offer comes up with the mic already on
            }
            return
        }
        publish()
        guard script.yesByItself, script.hold != .offer else { return }
        let me = step()
        Task {
            await pause(Self.offerSeconds)
            guard me == run, stage == .offer, !whyPinned, !hovering else { return }   // reading the why: wait for the person
            accept()
        }
    }

    /// `nod` false: the dog already nodded when it understood the spoken yes.
    func accept(nod: Bool = true) {
        guard stage == .offer else { return }
        whyPinned = false
        micOff()
        startedAt = Date()
        stage = .working(item: 1)
        publish(nod: nod)
        let me = step()
        Task { await work(me) }
        if script.voice?.stop == true { stopByItself() }
    }

    /// The wave-off key and the ×: away with the offer, Stop while working, away with a result.
    func waveOff() {
        switch stage {
        case .offer, .done, .failed, .unverified, .stopped, .undone:
            leave()
        case .working(let item):
            end(.stopped(item: item))
        case .off, .undoing:
            break
        }
    }

    func toggleWhy() {
        guard stage == .offer else { return }
        whyPinned.toggle()
        publish()
    }

    func hover(_ inside: Bool) {
        guard hovering != inside else { return }
        hovering = inside
        switch stage {
        case .offer:
            publish()
        case .done, .failed, .unverified, .stopped, .undone:
            // Do not take Undo away from under the pointer.
            if inside { step() } else if script.hold != .end { leaveLater(Self.shortSeconds) }
        case .off, .working, .undoing:
            break
        }
    }

    func undo() {
        guard canUndo else { return }
        stage = .undoing
        publish()
        let me = step()
        Task {
            await pause(Self.writeSeconds)
            guard me == run else { return }
            for index in routine.items.indices { routine.items[index].state = .pending }
            routine.verifiedCount = 0
            stage = .undone
            publish()
            leaveLater(Self.shortSeconds)
        }
    }

    // MARK: The run

    private func work(_ me: Int) async {
        let trouble = min(1, routine.items.count - 1)   // the item that goes wrong, if one does
        for index in routine.items.indices {
            stage = .working(item: index + 1)
            publish()
            await pause(Self.writeSeconds)
            guard me == run else { return }
            if outcome == .fail, index == trouble {
                routine.items[index].state = .failed
                return end(.failed(item: index + 1))
            }
            routine.items[index].state = .written
            publish()
            if script.hold == .working, index == trouble { return }
            await pause(Self.checkSeconds)
            guard me == run else { return }
            if outcome == .unverified, index == trouble {
                return end(.unverified(item: index + 1))
            }
            routine.items[index].state = .verified
            routine.verifiedCount += 1
            publish()
        }
        routine.elapsedMS = Int(Date().timeIntervalSince(startedAt) * 1000)   // measured, not made up
        end(.done)
    }

    private func end(_ result: Stage) {
        stage = result
        micOff()
        voice = nil
        publish()
        if script.hold == .end { step() } else { leaveLater(Self.endSeconds) }
    }

    private func leaveLater(_ seconds: Double) {
        let me = step()
        Task {
            await pause(seconds)
            guard me == run, !hovering else { return }
            leave()
        }
    }

    private func leave() {
        step()
        stage = .off
        hovering = false
        whyPinned = false
        micOff()
        voice = nil
        publish()
    }

    // MARK: Voice (made up: no microphone, see VoiceDemo.swift)

    /// The talk chip or the talk key: held down, let go, or let go beside the chip.
    /// A click on the live wave arrives as `.cancel` too: stop listening now.
    func talk(_ event: TalkEvent) {
        switch event {
        case .press:
            guard !isTalking, let face = voice, face.micAvailable, !face.listening,
                  face.intent == nil || face.intent == .unclear, (face.heard ?? "").isEmpty else { return }
            let words: [String]
            switch stage {
            case .offer: words = VoiceScene.words(answer, kind, items: routine.items.count)
            case .working: words = VoiceScene.stopWords
            default: return
            }
            isTalking = true
            voice = VoiceFace(listening: true)   // no end: on while held
            publish()
            let me = stepEar()
            Task { await hear(me, words: words, firstWordAfter: VoiceScene.firstWord.afterPress) }
        case .release:
            guard isTalking else { return }
            isTalking = false
            if heardAll {
                settle(answer)
            } else if voice?.heard != nil {
                settle(.unclear)      // half a sentence
            } else {
                micOff()              // nothing was said
                publish()
            }
        case .cancel:
            guard voice?.listening == true else { return }
            micOff()
            publish()
        }
    }

    /// The answer this scene's made-up person gives. "Only the first two" needs two items to choose from.
    private var answer: VoiceScene.Answer {
        guard let scene = script.voice else { return .quiet }
        if script.hold == .offer { return .quiet }
        return scene.answer == .narrow && routine.items.count < 2 ? .approve : scene.answer
    }

    /// The mic goes off and the mic chip is back to "hold to talk". Ends every waiting voice step.
    private func micOff() {
        ear += 1
        isTalking = false
        heardAll = false
        voice = voice.map { VoiceFace(micAvailable: $0.micAvailable) }
    }

    @discardableResult
    private func stepEar() -> Int {
        ear += 1
        return ear
    }

    /// The offer just appeared: Eti listens by itself for a few seconds.
    private func listen() {
        voice = VoiceFace(listening: true, listenEndsAt: Date().addingTimeInterval(VoiceScene.listenSeconds))
        publish()
        let me = stepEar()
        let words = VoiceScene.words(answer, kind, items: routine.items.count)
        Task { await hear(me, words: words, firstWordAfter: VoiceScene.firstWord.afterOffer) }
    }

    /// `talk` in the flag: the scene holds the talk key itself, speaks, and lets go.
    private func talkByItself() {
        let me = stepEar()
        Task {
            await pause(1.4)
            guard me == ear, stage == .offer else { return }
            talk(.press)
            guard isTalking, script.hold != .listen else { return }
            let mine = ear
            let count = VoiceScene.words(answer, kind, items: routine.items.count).count
            await pause(VoiceScene.firstWord.afterPress + VoiceScene.secondsPerWord * Double(count) + VoiceScene.endOfSpeech)
            guard mine == ear, isTalking else { return }
            talk(.release)
        }
    }

    /// `stop` in the flag: while the first item is written, the scene holds the talk key and says "stop".
    private func stopByItself() {
        let me = stepEar()
        Task {
            await pause(0.6)
            guard me == ear, case .working = stage else { return }
            talk(.press)
            guard isTalking else { return }
            let mine = ear
            await pause(VoiceScene.firstWord.afterPress + VoiceScene.secondsPerWord + VoiceScene.endOfSpeech)
            guard mine == ear, isTalking else { return }
            talk(.release)
        }
    }

    /// The mic is on: the level moves and the words arrive one by one. It ends when the sentence
    /// is over, when the listening time is up, or from outside when the talk key lets go.
    private func hear(_ me: Int, words: [String], firstWordAfter: Double) async {
        let start = Date()
        let limit = script.hold == .listen ? (words.count + 1) / 2 : words.count
        let lastWordEnds = firstWordAfter + VoiceScene.secondsPerWord * Double(words.count)
        while true {
            await pause(VoiceScene.tick)
            guard me == ear, voice?.listening == true else { return }
            let t = Date().timeIntervalSince(start)
            let count = t < firstWordAfter ? 0 : min(limit, Int((t - firstWordAfter) / VoiceScene.secondsPerWord) + 1)
            let speaking = count > 0 && (t < lastWordEnds || limit < words.count)
            voice?.level = VoiceScene.level(at: t, speaking: speaking)
            voice?.heard = count > 0 ? words.prefix(count).joined(separator: " ") : nil
            heardAll = !words.isEmpty && count == words.count
            if let end = voice?.listenEndsAt {
                // Listening by itself: the end of the sentence closes it, or the clock does.
                if heardAll, t >= lastWordEnds + VoiceScene.endOfSpeech { return settle(answer) }
                if Date() >= end {
                    micOff()          // time is up and nothing was understood: the keys still work
                    return publish()
                }
            }
            publish()
        }
    }

    /// The words are complete and the mic is off. A moment later Eti says what it understood.
    private func settle(_ answer: VoiceScene.Answer) {
        let me = stepEar()
        isTalking = false
        voice?.listening = false
        voice?.level = 0
        voice?.listenEndsAt = nil
        voice?.heardFinal = true
        publish()
        Task {
            await pause(VoiceScene.thinkSeconds)
            guard me == ear else { return }
            await understand(answer, me)
        }
    }

    private func understand(_ answer: VoiceScene.Answer, _ me: Int) async {
        if case .working = stage {
            // The only thing to say while items are written: stop.
            voice?.intent = .decline
            voice?.intentSummary = VoiceScene.stopSummary
            publish()
            await pause(0.7)
            guard me == ear, case .working = stage else { return }
            return waveOff()
        }
        guard stage == .offer else { return }
        voice?.intentSummary = VoiceScene.summary(answer, kind, routine)
        switch answer {
        case .approve:
            voice?.intent = .approve
        case .decline:
            voice?.intent = .decline
        case .narrow:
            voice?.intent = .narrow
            let keep = VoiceScene.kept(of: routine.items.count)
            routine.items = Array(routine.items.prefix(keep))        // the others leave the card
            routine.remainingCount = keep
        case .info:
            voice?.intent = .addInfo
            routine = Self.sample(kind, items: routine.items.count, changed: true)   // same items, new values
        case .unclear, .quiet:
            voice?.intent = .unclear
        }
        let goesOn = voice?.intent != .unclear && voice?.intent != .decline
        publish(nod: goesOn)
        guard script.hold != .heard else { return }
        await pause(voice?.intent == .unclear ? VoiceScene.unclearSeconds : VoiceScene.heardSeconds)
        guard me == ear, stage == .offer else { return }
        switch voice?.intent {
        case .approve, .narrow, .addInfo: accept(nod: false)
        case .decline: leave()
        case .unclear, nil:
            micOff()                  // back to the offer: the keys, and the talk chip for one more try
            publish()
        }
    }

    @discardableResult
    private func step() -> Int {
        run += 1
        return run
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private func publish(nod: Bool = false) {
        var look = look
        switch stage {
        case .done, .failed, .unverified, .stopped: look?.dismissable = true   // a result: the quiet × closes it
        default: break
        }
        onChange(look, nod)
    }

    // MARK: What it looks like

    /// Something of this run is in the app, so there is something to take back.
    private var canUndo: Bool {
        switch stage {
        case .done, .failed, .unverified, .stopped:
            return routine.items.contains { $0.state == .written || $0.state == .verified }
        default:
            return false
        }
    }

    private var look: PillLook? {
        let total = routine.items.count
        let undo: PillLook.Accessory = canUndo ? .undo : .none
        switch stage {
        case .off:
            return nil
        case .offer:
            let why = (whyPinned || hovering) ? WhyLook(
                what: Wording.what(kind, items: routine.remainingCount),
                reason: Wording.reason(kind, learnedFrom: routine.learnedFrom, items: total),
                source: Wording.source(verifiedRuns: routine.verifiedRunCount)) : nil
            return PillLook(text: Wording.offer(kind, routine), accessory: .key(yes: true), dog: .question,
                            demo: true, why: why, clickAccepts: voice?.intent != .decline, routine: routine, voice: voice)
        case .working(let item):
            return PillLook(text: Wording.working(kind, item: item, of: total),
                            accessory: .progress(step: routine.verifiedCount, of: total, stop: true), dog: .working,
                            demo: true, routine: routine, voice: voice)
        case .done:
            return PillLook(text: Wording.done(kind, items: routine.verifiedCount, elapsedMS: routine.elapsedMS),
                            accessory: undo, dog: .done, demo: true, routine: routine)
        case .failed(let item):
            return PillLook(text: Wording.failed(kind, item: item, of: total), accessory: undo, dog: .leaving, demo: true, routine: routine)
        case .unverified(let item):
            return PillLook(text: Wording.unverified(kind, item: item, of: total), accessory: undo, dog: .question, demo: true,
                            routine: routine)
        case .stopped(let item):
            return PillLook(text: Wording.stopped(kind, item: item, of: total), accessory: undo, dog: .leaving, demo: true, routine: routine)
        case .undoing:
            return PillLook(text: Wording.undoing, accessory: .none, dog: .working, demo: true, routine: routine)
        case .undone:
            return PillLook(text: kind.undone, accessory: .none, dog: .leaving, demo: true)
        }
    }

    // MARK: Sample items (all made up)

    private struct Invoice {
        var id: String
        var customer: String
        var amount: String
        var day: String
    }

    private static let invoices = [
        Invoice(id: "INV-205", customer: "Larkspur Tea", amount: "€1,240.00", day: "Mon 14 Dec"),
        Invoice(id: "INV-206", customer: "Moss & Fern", amount: "€860.50", day: "Tue 15 Dec"),
        Invoice(id: "INV-207", customer: "Quillfeather", amount: "€2,015.00", day: "Fri 18 Dec"),
        Invoice(id: "INV-208", customer: "Pebble Lane", amount: "€312.80", day: "Fri 18 Dec"),
        Invoice(id: "INV-209", customer: "Otterburn Cycles", amount: "€4,480.00", day: "Mon 21 Dec"),
        Invoice(id: "INV-210", customer: "Saltmarsh Print", amount: "€96.40", day: "Tue 22 Dec"),
        Invoice(id: "INV-211", customer: "Tumbledown", amount: "€1,750.00", day: "Wed 23 Dec"),
    ]

    /// The same seven made-up invoices for every kind; only what is made from them differs.
    /// `changed`: after "make it Tuesday" (for files: "put them in January").
    static func sample(_ kind: Kind, items count: Int, changed: Bool = false) -> RoutineLook {
        let firstLine = 6   // the person filled line 5 by hand
        let folder = changed ? "January" : "December"
        let items = invoices.prefix(max(1, count)).enumerated().map { index, old in
            var invoice = old
            if changed { invoice.day = "Tue 15 Dec" }
            let label: String
            let detail: String
            switch kind {
            case .numbers:
                let line = firstLine + index
                label = "\(invoice.id) \(invoice.customer)"
                detail = "\(invoice.amount) · \(invoice.day) · A\(line):D\(line)"
            case .reminders:
                label = "Follow up \(invoice.customer)"
                detail = "\(invoice.day), 09:00 · \(invoice.id)"
            case .calendar:
                label = "Call with \(invoice.customer)"
                detail = "\(invoice.day), 10:00 to 10:30 · \(invoice.id)"
            case .mail:
                label = "Reminder to \(invoice.customer)"
                detail = "Subject: \(invoice.id) is due \(invoice.day)"
            case .finder:
                label = "\(invoice.id) \(invoice.customer).pdf"
                detail = "From Downloads · to Invoices/\(folder)"
            }
            return RoutineLook.Item(id: invoice.id, label: label, detail: detail)
        }
        let place: (name: String, detail: String)
        switch kind {
        case .numbers: place = ("Invoice log", "Invoices · A\(firstLine):D\(firstLine + items.count - 1)")
        case .reminders: place = ("Follow-ups", "")
        case .calendar: place = ("Work", "")
        case .mail: place = ("Drafts", "")
        case .finder: place = ("Invoices", folder)
        }
        return RoutineLook(destination: "\(kind.app) · \(place.name)", destinationDetail: place.detail, items: items,
                           remainingCount: items.count, learnedFrom: ["INV-204"],
                           // nil: the backend keeps no run history yet (Maxi, 12 Dec), so the demo claims none either.
                           verifiedRunCount: nil, verifiedCount: 0, elapsedMS: nil)
    }
}
