import AppKit
import PipCore
import SwiftUI

/// A known process as the card draws it: its name, why Eti thinks so, and who does what.
/// One list in one order: before the yes it is the plan, then the progress, then the receipt.
struct PlanLook: Equatable {
    struct Step: Equatable {
        typealias Owner = KnownProcess.Step.Owner
        typealias Work = KnownProcess.Step.Work
        enum State: Equatable { case pending, running, done, failed, skipped }

        var owner: Owner
        var work: Work
        var text: String
        /// A few characters at the end of the line, e.g. "3 of 4".
        var detail: String?
        var state = State.pending
    }

    static let maxReasons = 3

    var title: String
    /// In words the person can check. At most three are drawn.
    var reasons: [String]
    var steps: [Step]
    /// Rows left to the person, and why: "COM-1102 differs in the log, left for you."
    var leftOut: String?

    init(title: String, reasons: [String], steps: [Step]) {
        self.title = title
        self.reasons = Array(reasons.prefix(Self.maxReasons))
        self.steps = steps
    }

    init(process: KnownProcess, reasons: [String]) {
        self.init(title: process.name, reasons: reasons,
                  steps: process.steps.map { Step(owner: $0.owner, work: $0.work, text: $0.text) })
    }

    /// What is left for the person after a run that did not finish.
    mutating func leave(_ text: String) {
        for index in steps.indices where steps[index].owner == .you { steps[index].text = text }
    }

    /// Moves every step of this kind on. `detail` nil: nothing at the end of the line.
    mutating func set(_ work: Step.Work, _ state: Step.State, detail: String? = nil) {
        for index in steps.indices where steps[index].work == work {
            steps[index].state = state
            steps[index].detail = detail
        }
    }
}

/// The plan on its white surface, above the pill.
struct PlanCardView: View {
    let plan: PlanLook
    let routine: RoutineLook?
    /// Nothing is written yet.
    var proposes: Bool
    var runs: Bool
    /// The why lines are open: the reasons come back after the yes, and the rows name their cells.
    var open = false
    var solid: Bool
    var strong: Bool
    /// A click on a row takes it out of the offer. nil: not now.
    var onDrop: ((String) -> Void)? = nil

    var body: some View {
        PlanList(plan: plan, routine: routine, proposes: proposes, runs: runs, open: open, strong: strong, onDrop: onDrop)
            .modifier(PillSurface(solid: solid, strong: strong, shape: RoundedRectangle(cornerRadius: 20, style: .continuous)))
    }
}

/// What stands on the card. Apart from its surface, so PlanDemo can draw it into a picture.
struct PlanList: View {
    let plan: PlanLook
    let routine: RoutineLook?
    var proposes: Bool
    var runs: Bool
    var open = false
    var strong: Bool
    var onDrop: ((String) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Wide enough for a row's name and its values on one line, and not wider than the pill of an offer.
    static let width: CGFloat = 400
    /// As tall as the routine card with its values and the why lines. Above that the rows scroll.
    static let maxHeight: CGFloat = 250
    private static let padding: CGFloat = 12
    private static let titleHeight: CGFloat = 21
    private static let reasonHeight: CGFloat = 16
    private static let reasonGap: CGFloat = 3
    private static let stepGap: CGFloat = 6
    private static let stepHeight: CGFloat = 22
    private static let rowGap: CGFloat = 4
    /// The owner's chip and the space after it: the rows start under the step's words.
    private static let ownerWidth: CGFloat = 34
    private static let ownerGap: CGFloat = 10
    private static let markWidth: CGFloat = 14
    private static let markGap: CGFloat = 8
    private static let side: CGFloat = 16

    private var showsReasons: Bool { !plan.reasons.isEmpty && (proposes || open) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(plan.title)
                .font(.system(size: 17, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(height: Self.titleHeight)
                .accessibilityAddTraits(.isHeader)
            if showsReasons {
                reasons.transition(.opacity)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                    line(step, fills: index == fillIndex)
                    if index == fillIndex { rows; leftOut }
                }
                if fillIndex == nil { rows; leftOut }
            }
            .padding(.top, Self.stepGap)
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, Self.side)
        .padding(.vertical, Self.padding)
        .frame(width: Self.width, alignment: .leading)
        .animation(reduceMotion ? Theme.fade : Theme.grow, value: showsReasons)
        .animation(Theme.fade, value: plan)
        .animation(Theme.fade, value: routine)
        .accessibilityElement(children: .contain)
    }

    // MARK: Why

    private var reasons: some View {
        HStack(alignment: .top, spacing: 6) {
            Text("Because").fontWeight(.semibold)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(plan.reasons.enumerated()), id: \.offset) { _, reason in
                    Text(reason)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .minimumScaleFactor(0.9)
                        .frame(height: Self.reasonHeight)
                        .accessibilityLabel(reason)
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.quietInk)
        .padding(.top, Self.reasonGap)
        .accessibilityElement(children: .combine)
    }

    // MARK: Steps

    /// The step the rows belong to.
    private var fillIndex: Int? { plan.steps.firstIndex { $0.work == .fillTable } }

    private func line(_ step: PlanLook.Step, fills: Bool) -> some View {
        let detail = step.detail ?? (fills ? destination : nil)
        return HStack(spacing: 0) {
            OwnerChip(owner: step.owner, strong: strong)
                .frame(width: Self.ownerWidth)
                .padding(.trailing, Self.ownerGap)
            Text(step.text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(steppedBack(step) ? Theme.quietInk : Theme.ink)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 8)
            if let detail {
                Text(detail)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Theme.quietInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .contentTransition(reduceMotion ? .opacity : .numericText())
            }
            if !proposes {
                StepMark(state: step.state)
                    .frame(width: Self.markWidth)
                    .padding(.leading, Self.markGap)
            }
        }
        .frame(height: Self.stepHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(step.owner.spoken): \(step.text)\(detail.map { ", \($0)" } ?? "").\(step.state.spoken)")
    }

    /// Not this step's turn. After the run only what is left for the person stands out with the ticks.
    private func steppedBack(_ step: PlanLook.Step) -> Bool {
        switch step.state {
        case .skipped: return true
        case .pending: return !proposes && (runs || step.owner == .eti)
        case .running, .done, .failed: return false
        }
    }

    private var destination: String? {
        guard let routine else { return nil }
        return open && !routine.destinationDetail.isEmpty ? routine.destinationDetail : routine.destination
    }

    // MARK: Rows

    @ViewBuilder private var rows: some View {
        if let routine, !routine.items.isEmpty {
            let height = rowHeight(routine)
            let more = proposes ? routine.remainingCount - routine.items.count : 0
            let list = VStack(alignment: .leading, spacing: 0) {
                ForEach(routine.items) { item in
                    row(item, height: height)
                        .modifier(DropRow(drop: onDrop.map { drop in { drop(item.id) } }))
                        .id(item.id)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 14)))
                }
                if more > 0 {
                    Text("+\(more) more").foregroundStyle(Theme.quietInk).frame(height: height)
                }
            }
            Group {
                if CGFloat(routine.items.count + (more > 0 ? 1 : 0)) * height <= room {
                    list
                } else {
                    ScrollViewReader { scroll in
                        ScrollView { list }
                            .frame(height: scrollHeight)
                            .onChange(of: focus(routine)) { _, id in
                                withAnimation(reduceMotion ? nil : Theme.fade) { scroll.scrollTo(id, anchor: .center) }
                            }
                    }
                }
            }
            .font(.system(size: 12))
            .padding(.leading, Self.ownerWidth + Self.ownerGap)
            .padding(.bottom, Self.rowGap)
        }
    }

    /// What Eti does not touch, below the rows it does. It stays after the run: it is still the person's.
    /// At most two lines, on top of `maxHeight`: the panel has room for them.
    @ViewBuilder private var leftOut: some View {
        if let text = plan.leftOut {
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Theme.quietInk)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, Self.ownerWidth + Self.ownerGap)
                .padding(.bottom, Self.rowGap)
        }
    }

    private func row(_ item: RoutineLook.Item, height: CGFloat) -> some View {
        let mark = ItemMark(item.state, runs: runs)
        let values = Self.values(item, place: open)
        let short = height <= Self.rowLine
        let layout = short ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
        return HStack(spacing: 0) {
            layout {
                Text(item.label).lineLimit(1)
                if short { Spacer(minLength: 8) }
                Text(values)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
            }
            if !short { Spacer(minLength: 0) }
            if !proposes {
                ZStack {
                    switch mark {
                    case .none: EmptyView()
                    case .checked: Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                    case .failed, .unchecked: Text("?").font(.system(size: 12, weight: .bold))
                    }
                }
                .frame(width: Self.markWidth)
                .padding(.leading, Self.markGap)
            }
        }
        .foregroundStyle(runs && item.state == .pending ? Theme.quietInk : Theme.ink)
        .frame(height: height, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.label): \(values)\(mark.spoken)")
    }

    private static let rowLine: CGFloat = 18

    /// One height for all rows. Values that do not fit beside the name go below it, on as many lines
    /// as they need: they are never cut, because the person says yes to exactly them.
    private func rowHeight(_ routine: RoutineLook) -> CGFloat {
        let space = Self.width - 2 * Self.side - Self.ownerWidth - Self.ownerGap - Self.markWidth - Self.markGap
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width + 2 }
        let lines = routine.items.map { item -> CGFloat in
            let values = width(Self.values(item, place: open))
            return width(item.label) + 8 + values <= space ? 1 : 1 + (values * 1.1 / space).rounded(.up)
        }
        return Self.rowLine * (lines.max() ?? 1)
    }

    /// What is left for the rows below the maximum height.
    private var room: CGFloat {
        let reasons = showsReasons ? CGFloat(plan.reasons.count) * Self.reasonHeight + Self.reasonGap : 0
        let steps = CGFloat(plan.steps.count) * Self.stepHeight
        return Self.maxHeight - 2 * Self.padding - Self.titleHeight - reasons - Self.stepGap - steps - Self.rowGap
    }

    /// Ends in the middle of a line: that says that the list goes on.
    private var scrollHeight: CGFloat {
        (max(2, (room / Self.rowLine - 0.5).rounded(.down)) + 0.5) * Self.rowLine
    }

    /// The row in work, or after the run the one to look at.
    private func focus(_ routine: RoutineLook) -> String? {
        if proposes { return nil }
        return routine.items.first { runs ? $0.state == .pending || $0.state == .written
                                          : $0.state == .failed || $0.state == .written }?.id
    }

    /// The row's values without what its name already says, and without the cells unless `place`.
    static func values(_ item: RoutineLook.Item, place: Bool) -> String {
        var rest = item.label
        var parts = item.detail.components(separatedBy: " · ")
        while let first = parts.first, !first.isEmpty, rest.hasPrefix(first) {
            rest = rest.dropFirst(first.count).trimmingCharacters(in: .whitespaces)
            parts.removeFirst()
        }
        if !place, let last = parts.last, last.wholeMatch(of: #/[A-Z]+[0-9]+(:[A-Z]+[0-9]+)?/#) != nil { parts.removeLast() }
        return parts.joined(separator: " · ")
    }
}

/// Who does the step. Eti is honey, as on everything Eti does; the person is plain. The word says it too.
struct OwnerChip: View {
    let owner: PlanLook.Step.Owner
    var strong: Bool

    var body: some View {
        Text(owner == .eti ? "Eti" : "You")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity)
            .frame(height: 17)
            .background(owner == .eti ? Theme.honey : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.ink.opacity(strong ? 1 : owner == .eti ? 0 : 0.3), lineWidth: 1))
    }
}

/// The mark at the end of a step. A shape, not a colour.
struct StepMark: View {
    let state: PlanLook.Step.State
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            switch state {
            case .pending:
                EmptyView()
            case .running:
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { time in
                    let turn = reduceMotion ? 0 : time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
                    Circle().trim(from: 0, to: 0.7)
                        .stroke(Theme.ink, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(turn * 360))
                }
                .frame(width: 10, height: 10)
            case .done:
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity))
            case .failed:
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
            case .skipped:
                Image(systemName: "minus").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.quietInk)
            }
        }
        .accessibilityHidden(true)
    }
}

private extension PlanLook.Step.Owner {
    var spoken: String { self == .eti ? "Eti" : "You" }
}

private extension PlanLook.Step.State {
    var spoken: String {
        switch self {
        case .pending: return ""
        case .running: return " Working."
        case .done: return " Done."
        case .failed: return " Failed."
        case .skipped: return " Skipped."
        }
    }
}
