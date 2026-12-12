import Foundation

/// PREVIEW: plays the Numbers scene for `--demo-numbers` with made-up rows. Nothing is read and
/// nothing is written anywhere; every pill it shows carries the Demo tag.
///
/// This file stands in for PipCore until `PillFace.numbers` exists there: the sample rows, the
/// order of the states and the pill's wording (`Wording`) all belong to PipCore later. The views
/// only draw the `PillLook` they are given.
///
///     --demo-numbers                 offer, yes by itself after 4 s, 3 rows, done, leaves
///     --demo-numbers=wait            the offer waits for the person's yes
///     --demo-numbers=fail            row 2 fails
///     --demo-numbers=unverified      row 2 is written but cannot be read back
///     --demo-numbers=many            7 rows instead of 3
///     --demo-numbers=why             the offer starts with the why lines open, and waits
///     --demo-numbers=hold-offer      stays on the offer   (also hold-working, hold-end)
/// Words can be combined with commas: --demo-numbers=fail,many,hold-end
@MainActor
final class NumbersDemo {
    enum Outcome: Equatable { case filled, fail, unverified }
    enum Hold: Equatable { case offer, working, end }

    struct Script: Equatable {
        var outcome = Outcome.filled
        var rowCount = 3
        /// Says yes by itself after `offerSeconds`.
        var yesByItself = true
        /// The offer starts with the why lines open.
        var whyOpen = false
        var hold: Hold?

        /// nil when the flag is not there.
        init?(arguments: [String]) {
            guard let flag = arguments.first(where: { $0 == "--demo-numbers" || $0.hasPrefix("--demo-numbers=") }) else {
                return nil
            }
            for word in flag.dropFirst("--demo-numbers".count).drop(while: { $0 == "=" }).split(separator: ",") {
                switch word {
                case "wait": yesByItself = false
                case "why": whyOpen = true
                case "fail": outcome = .fail
                case "unverified": outcome = .unverified
                case "many": rowCount = 7
                case "hold-offer": hold = .offer
                case "hold-working": hold = .working
                case "hold-end": hold = .end
                default: break
                }
            }
        }
    }

    enum Stage: Equatable {
        case off
        case offer
        case working(row: Int)
        case done
        case failed(row: Int)
        case unverified(row: Int)
        /// The person pressed Stop while this row was in work.
        case stopped(row: Int)
        case undoing
        case undone
    }

    /// The pill's wording for Numbers. PipCore's job later; kept in one place until then.
    enum Wording {
        static func offer(_ remaining: Int) -> String { remaining == 1 ? "Same for the other one?" : "Same for the other \(remaining)?" }
        static func working(row: Int, of total: Int) -> String { "Row \(row) of \(total)" }
        static func done(rows: Int, elapsedMS: Int?) -> String {
            let filled = rows == 1 ? "1 row filled" : "\(rows) rows filled"
            guard let elapsedMS else { return filled }
            return "\(filled) · \(max(1, Int((Double(elapsedMS) / 1000).rounded()))) s"
        }
        static func failed(row: Int) -> String { "Stopped at row \(row). Nothing else changed." }
        /// Never "Nothing else changed": the row may be in the table.
        static func unverified(row: Int) -> String { "Couldn't check row \(row)." }
        static func stopped(row: Int) -> String { "Stopped at row \(row)." }
        static let undoing = "Taking it back"
        static let undone = "Undone. The rows are empty again."
        /// Short: the destination has its own line right below.
        static func what(rows: Int) -> String { "Fill \(rows == 1 ? "1 row" : "\(rows) rows") in Numbers" }
        static func reason(learnedFrom: [String]) -> String {
            guard let last = learnedFrom.last else { return "" }
            return "You logged \(last) by hand. These are the same kind of invoice."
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
    private var numbers = NumbersDemo.sample(rows: 3)
    private var outcome = Outcome.filled
    private var whyPinned = false
    private var hovering = false
    private var startedAt = Date()
    /// Counts up whenever a new step begins; a sleeping older step then does nothing.
    private var run = 0

    init(script: Script) {
        self.script = script
    }

    var isOnScreen: Bool { stage != .off }

    /// The pill's keys are wanted while the offer is up (yes, why, wave off) and while rows are
    /// being written (the wave-off key is Stop).
    var wantsKeys: Bool {
        switch stage {
        case .offer, .working: return true
        default: return false
        }
    }

    // MARK: What the person does

    /// Shows the offer. `outcome` nil: the one from the launch flag.
    func play(_ outcome: Outcome? = nil) {
        guard stage == .off else { return }
        self.outcome = outcome ?? script.outcome
        numbers = Self.sample(rows: script.rowCount)
        whyPinned = script.whyOpen
        stage = .offer
        publish()
        guard script.yesByItself, script.hold != .offer else { return }
        let me = step()
        Task {
            await pause(Self.offerSeconds)
            guard me == run, stage == .offer, !whyPinned, !hovering else { return }   // reading the why: wait for the person
            accept()
        }
    }

    func accept() {
        guard stage == .offer else { return }
        whyPinned = false
        startedAt = Date()
        stage = .working(row: 1)
        publish(nod: true)
        let me = step()
        Task { await work(me) }
    }

    /// The wave-off key and the ×: away with the offer, Stop while working, away with a result.
    func waveOff() {
        switch stage {
        case .offer, .done, .failed, .unverified, .stopped, .undone:
            leave()
        case .working(let row):
            end(.stopped(row: row))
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
            for index in numbers.rows.indices { numbers.rows[index].state = .pending }
            numbers.verifiedCount = 0
            stage = .undone
            publish()
            leaveLater(Self.shortSeconds)
        }
    }

    // MARK: The run

    private func work(_ me: Int) async {
        let trouble = min(1, numbers.rows.count - 1)   // the row that goes wrong, if one does
        for index in numbers.rows.indices {
            stage = .working(row: index + 1)
            publish()
            await pause(Self.writeSeconds)
            guard me == run else { return }
            if outcome == .fail, index == trouble {
                numbers.rows[index].state = .failed
                return end(.failed(row: index + 1))
            }
            numbers.rows[index].state = .written
            publish()
            if script.hold == .working, index == trouble { return }
            await pause(Self.checkSeconds)
            guard me == run else { return }
            if outcome == .unverified, index == trouble {
                return end(.unverified(row: index + 1))
            }
            numbers.rows[index].state = .verified
            numbers.verifiedCount += 1
            publish()
        }
        numbers.elapsedMS = Int(Date().timeIntervalSince(startedAt) * 1000)   // measured, not made up
        end(.done)
    }

    private func end(_ result: Stage) {
        stage = result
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
        publish()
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
        onChange(look, nod)
    }

    // MARK: What it looks like

    /// Something of this run is in the table, so there is something to take back.
    private var canUndo: Bool {
        switch stage {
        case .done, .failed, .unverified, .stopped:
            return numbers.rows.contains { $0.state == .written || $0.state == .verified }
        default:
            return false
        }
    }

    private var look: PillLook? {
        let total = numbers.rows.count
        let undo: PillLook.Accessory = canUndo ? .undo : .none
        switch stage {
        case .off:
            return nil
        case .offer:
            let why = (whyPinned || hovering) ? WhyLook(
                what: Wording.what(rows: numbers.remainingCount),
                reason: Wording.reason(learnedFrom: numbers.learnedFrom),
                source: Wording.source(verifiedRuns: numbers.verifiedRunCount)) : nil
            return PillLook(text: Wording.offer(numbers.remainingCount), accessory: .key(yes: true), dog: .question,
                            demo: true, why: why, clickAccepts: true, numbers: numbers)
        case .working(let row):
            return PillLook(text: Wording.working(row: row, of: total),
                            accessory: .progress(step: numbers.verifiedCount, of: total, stop: true), dog: .working,
                            demo: true, numbers: numbers)
        case .done:
            return PillLook(text: Wording.done(rows: numbers.verifiedCount, elapsedMS: numbers.elapsedMS), accessory: undo,
                            dog: .done, demo: true, numbers: numbers)
        case .failed(let row):
            return PillLook(text: Wording.failed(row: row), accessory: undo, dog: .leaving, demo: true, numbers: numbers)
        case .unverified(let row):
            return PillLook(text: Wording.unverified(row: row), accessory: undo, dog: .question, demo: true, numbers: numbers)
        case .stopped(let row):
            return PillLook(text: Wording.stopped(row: row), accessory: undo, dog: .leaving, demo: true, numbers: numbers)
        case .undoing:
            return PillLook(text: Wording.undoing, accessory: .none, dog: .working, demo: true, numbers: numbers)
        case .undone:
            return PillLook(text: Wording.undone, accessory: .none, dog: .leaving, demo: true)
        }
    }

    // MARK: Sample rows (all made up)

    static func sample(rows count: Int) -> NumbersFace {
        let invoices: [(String, String, String, String)] = [
            ("INV-205", "Larkspur Tea", "€1,240.00", "14 Dec"),
            ("INV-206", "Moss & Fern", "€860.50", "15 Dec"),
            ("INV-207", "Quillfeather", "€2,015.00", "18 Dec"),
            ("INV-208", "Pebble Lane", "€312.80", "18 Dec"),
            ("INV-209", "Otterburn Cycles", "€4,480.00", "21 Dec"),
            ("INV-210", "Saltmarsh Print", "€96.40", "22 Dec"),
            ("INV-211", "Tumbledown", "€1,750.00", "23 Dec"),
        ]
        let firstLine = 6   // the person filled line 5 by hand
        let rows = invoices.prefix(max(1, count)).enumerated().map { index, invoice in
            NumbersFace.Row(caseID: invoice.0, label: "\(invoice.0) · \(invoice.1)",
                            range: "A\(firstLine + index):D\(firstLine + index)",
                            values: [invoice.0, invoice.1, invoice.2, invoice.3])
        }
        return NumbersFace(destination: "Invoice log · Invoices · A\(firstLine):D\(firstLine + rows.count - 1)", rows: rows, remainingCount: rows.count,
                           learnedFrom: ["INV-198", "INV-199", "INV-201", "INV-204"], verifiedRunCount: 4,
                           verifiedCount: 0, elapsedMS: nil)
    }
}
