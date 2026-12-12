import SwiftUI

/// The small card above the pill for a routine's offer. One card for every kind of routine: where
/// it goes as one small line, then one short line per item (its name only), at most three.
/// An item gets a tick only when it was read back and is right.
/// The exact values are not on the card until the why key opens them, inside this same card.
/// Voice: an item the person dropped ("only the first two") leaves the card; after "make it
/// Tuesday" the values show by themselves, so what changed can be read.
struct RoutineCardView: View {
    let routine: RoutineLook
    /// The why lines are open: every item shows its exact values, the reason stands below.
    let why: WhyLook?
    /// Nothing is written yet: every item is a proposal.
    var proposes: Bool
    /// Items are being written right now.
    var runs: Bool
    /// The person just changed the values by voice: they show, although the why lines are closed.
    var changed = false
    /// Eti understood a spoken answer and goes on by itself: no more hint to a key.
    var answered = false
    var solid: Bool
    var strong: Bool
    /// Teach Eti: how sure the match is and how it runs ("88% match · Instant"). Signals open with the why lines.
    var confidence: BlueprintConfidence? = nil
    /// Teach Eti: the look at the result after the run, as the card's last line.
    var review: CompletionReviewState? = nil
    /// Teach Eti: spoken improvements ("skip rows under €100"), as warm note chips at the bottom.
    var refinements: [String] = []
    /// The saved routine this offer comes from. It stands in the header in place of the destination.
    var fromRoutine: String? = nil
    /// After the run: how many rows were left out and why ("2 skipped · over €100"). One small line.
    var skipped: String? = nil
    /// A click on an item takes it out of the offer. nil: not now.
    var onDrop: ((String) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// One width in every state, so the card only ever grows upwards.
    static let width: CGFloat = 300
    static let maxItems = 3

    private var open: Bool { why != nil }
    private var showsValues: Bool { open || changed }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let confidence {
                ConfidenceStrip(confidence: confidence, open: open, strong: strong)
                    .padding(.bottom, 6)
            }
            ForEach(Array(zip(shown.indices, shown)), id: \.1.id) { index, item in
                line(item, waits: !proposes && item.state == .pending && index != active)
                    .modifier(DropRow(drop: onDrop.map { drop in { drop(item.id) } }))
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 14)))
            }
            if hidden > 0 {
                Text("+\(hidden) more")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.quietInk)
                    .padding(.top, 2)
            }
            if let skipped, !proposes {
                Text(skipped)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.quietInk)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            if let why, !(why.reason.isEmpty && why.source.isEmpty) {
                reason(why)
            }
            if let review, review != .idle {
                ReviewLine(state: review, strong: strong)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
            }
            if !refinements.isEmpty {
                RefinementNotes(notes: refinements)
                    .transition(.opacity)
            }
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: confidence == nil ? Self.width : PillMetrics.cardWidth, alignment: .leading)
        .modifier(PillSurface(solid: solid, strong: strong, shape: RoundedRectangle(cornerRadius: 18, style: .continuous)))
        .animation(Theme.fade, value: routine.items.map(\.state))
        .animation(Theme.fade, value: runs)
        .animation(Theme.fade, value: review)
        .animation(Theme.fade, value: refinements)
    }

    // MARK: Items on screen

    /// At most three items. The window follows the item that matters: the one in work, or after
    /// the run the one that failed or could not be checked.
    private var shown: ArraySlice<RoutineLook.Item> {
        let items = routine.items
        guard items.count > Self.maxItems else { return items[...] }
        let start = min(max(0, (focus ?? 0) - 1), items.count - Self.maxItems)
        return items[start..<(start + Self.maxItems)]
    }

    private var hidden: Int { max(routine.items.count, proposes ? routine.remainingCount : 0) - shown.count }

    /// The item in work: the first one that is neither checked nor failed.
    private var active: Int? {
        guard runs else { return nil }
        if confidence != nil {
            return routine.items.firstIndex { $0.state == .pending } ?? routine.items.indices.last
        }
        return routine.items.firstIndex { $0.state == .pending || $0.state == .written }
    }

    private var focus: Int? {
        if proposes { return nil }
        return active ?? routine.items.firstIndex { $0.state == .failed } ??
            routine.items.firstIndex { $0.state == .written }
    }

    // MARK: Parts

    /// Where it goes, or the saved routine it comes from (the exact place then shows with the
    /// details). While it is an offer, the same line says which key opens the exact values.
    private var header: some View {
        HStack(spacing: 8) {
            Text(place)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityLabel((fromRoutine.map { "From your routine \($0). " } ?? "")
                                    + "Goes into \(routine.destination) \(routine.destinationDetail)")
            Spacer(minLength: 0)
            if proposes, !open, !answered {
                Text("\(PillKey.why.label) details")
                    .accessibilityLabel("\(PillKey.why.spoken) shows the exact values")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.quietInk)
        .padding(.bottom, 4)
    }

    private var place: String {
        if open {
            return routine.destinationDetail.isEmpty ? routine.destination
                                                     : "\(routine.destination) · \(routine.destinationDetail)"
        }
        return fromRoutine.map { "From your routine “\($0)”" } ?? routine.destination
    }

    /// One item: its name and its mark at the end; below it the exact values while the card is open.
    /// `waits`: not written and not in work, so it steps back a little.
    private func line(_ item: RoutineLook.Item, waits: Bool) -> some View {
        let mark = ItemMark(item.state, runs: runs)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(item.label)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(waits ? Theme.quietInk : Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
                ZStack {
                    switch mark {
                    case .none:
                        EmptyView()
                    case .checked:
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity))
                    // The engine's "failed" means the row could not be read back as proposed,
                    // the same thing the window shows as "Couldn't verify", so both use "?".
                    case .failed, .unchecked:
                        Text("?").font(.system(size: 13, weight: .bold))
                    }
                }
                .frame(width: 12)
            }
            .frame(height: 22)
            // Teach Eti's review: the item being fixed shows its values, so the fix can be read.
            if showsValues || (review?.isBusy == true && item.state == .failed), !item.detail.isEmpty {
                Text(item.detail)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Theme.quietInk)
                    .lineLimit(1)
                    .padding(.bottom, 5)
                    .contentTransition(.opacity)
                    .animation(Theme.fade, value: item.detail)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.label)\(item.detail.isEmpty ? "" : ": \(item.detail)")\(mark.spoken)")
    }

    /// Why Eti offers this, under a hairline. The pill and the lines above already say what.
    private func reason(_ why: WhyLook) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Rectangle().fill(Theme.ink.opacity(strong ? 1 : 0.14)).frame(height: 1)
                .padding(.top, 6)
                .padding(.bottom, 6)
            if !why.reason.isEmpty {
                Text(why.reason)
                    .lineSpacing(2)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !why.source.isEmpty {
                Text(why.source)
                    .foregroundStyle(Theme.quietInk)
                    .lineLimit(1)
            }
        }
        .font(.system(size: 12))
        .accessibilityElement(children: .combine)
    }
}

/// A row of an offer that a click takes out. Under the pointer it is struck through: that is what a click does.
struct DropRow: ViewModifier {
    /// nil: a plain row.
    let drop: (() -> Void)?
    @State private var over = false

    func body(content: Content) -> some View {
        if let drop {
            content
                .strikethrough(over)
                .opacity(over ? 0.6 : 1)
                .contentShape(Rectangle())
                .onHover { over = $0 }
                .onTapGesture(perform: drop)
                .help("Click to leave this row out")
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Leaves this row out")
                .accessibilityAction(.default, drop)
        } else {
            content
        }
    }
}

/// The mark at the end of an item. A shape, not a colour.
enum ItemMark: Equatable {
    case none
    case checked      // read back and right
    case failed
    case unchecked    // written, but it could not be read back

    init(_ state: RoutineLook.ItemState, runs: Bool) {
        switch state {
        case .pending: self = .none
        case .written: self = runs ? .none : .unchecked
        case .verified: self = .checked
        case .failed: self = .failed
        }
    }

    var spoken: String {
        switch self {
        case .none: return ""
        case .checked: return ". Done and checked."
        case .failed: return ". Could not verify."
        case .unchecked: return ". Done, not checked."
        }
    }
}
