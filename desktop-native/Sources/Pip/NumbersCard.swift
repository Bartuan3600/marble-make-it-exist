import SwiftUI

/// The small card above the pill for a Numbers offer. Same honey glass as the why card, and as
/// quiet: the destination as one small line, then one plain line per row (label and values).
/// A row gets a tick only when it was read back and is right. The why lines open at the top.
struct NumbersCardView: View {
    let numbers: NumbersFace
    let why: WhyLook?
    /// Nothing is written yet: every row is a proposal.
    var proposes: Bool
    /// Rows are being written right now.
    var runs: Bool
    var solid: Bool
    var strong: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The card is as wide as its longest row: never narrower than the why card, never wider than this.
    static let maxWidth: CGFloat = 400
    static let maxRows = 5
    private static let sidePadding: CGFloat = 18

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let why {
                // The why lines take the rows' width and wrap; they do not make the card wider.
                whyLines(why)
                    .frame(idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 12)
            }
            Text(numbers.destination)
                .font(.system(size: 12))
                .opacity(0.85)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.bottom, 4)
                .accessibilityLabel("Goes into \(numbers.destination)")
            ForEach(Array(zip(shown.indices, shown)), id: \.1.id) { index, row in
                line(row, waits: !proposes && row.state == .pending && index != active)
            }
            if hidden > 0 {
                Text("+\(hidden) more")
                    .font(.system(size: 12))
                    .opacity(0.85)
                    .padding(.top, 3)
            }
        }
        .foregroundStyle(Theme.ink)
        .frame(minWidth: PillMetrics.cardWidth - 2 * Self.sidePadding, maxWidth: Self.maxWidth - 2 * Self.sidePadding,
               alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, Self.sidePadding)
        .padding(.vertical, 14)
        .modifier(PillSurface(solid: solid, strong: strong, shape: RoundedRectangle(cornerRadius: 22, style: .continuous)))
        .animation(Theme.fade, value: numbers.rows.map(\.state))
        .animation(Theme.fade, value: runs)
    }

    // MARK: Rows on screen

    /// At most five rows; while working the window follows the row in work.
    private var shown: ArraySlice<NumbersFace.Row> {
        let rows = numbers.rows
        guard rows.count > Self.maxRows else { return rows[...] }
        let start = min(max(0, (active ?? 0) - Self.maxRows + 2), rows.count - Self.maxRows)
        return rows[start..<(start + Self.maxRows)]
    }

    private var hidden: Int { max(numbers.rows.count, proposes ? numbers.remainingCount : 0) - shown.count }

    /// The row in work: the first one that is neither checked nor failed.
    private var active: Int? {
        guard runs else { return nil }
        return numbers.rows.firstIndex { $0.state == .pending || $0.state == .written }
    }

    // MARK: Parts

    private func whyLines(_ why: WhyLook) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(why.what)
                .font(.system(size: 15, weight: .bold))
                .lineLimit(1)
            if !why.reason.isEmpty {
                Text(why.reason)
                    .font(.system(size: 13))
                    .lineSpacing(2)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !why.source.isEmpty {
                Text(why.source)
                    .font(.system(size: 12))
                    .opacity(0.85)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// One row: its label, its values in plain text, and its mark at the end.
    /// `waits`: not written and not in work, so it steps back a little.
    private func line(_ row: NumbersFace.Row, waits: Bool) -> some View {
        let mark = RowMark(row.state, runs: runs)
        // A value the label already names is not said twice.
        let rest = row.values.filter { !row.label.contains($0) }.joined(separator: " · ")
        return HStack(spacing: 8) {
            Text("\(Text(row.label).fontWeight(.semibold))  \(rest)")
                .font(.system(size: 13))
                .monospacedDigit()
                .lineLimit(1)
            Spacer(minLength: 0)
            ZStack {
                switch mark {
                case .none:
                    EmptyView()
                case .checked:
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity))
                case .failed:
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                case .unchecked:
                    Text("?").font(.system(size: 13, weight: .bold))
                }
            }
            .frame(width: 12)
        }
        .frame(height: 22)
        .opacity(waits ? 0.6 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.label), cells \(row.range): \(row.values.joined(separator: ", "))\(mark.spoken)")
    }
}

/// The mark at the end of a row. A shape, not a colour.
enum RowMark: Equatable {
    case none
    case checked      // read back and right
    case failed
    case unchecked    // written, but it could not be read back

    init(_ state: NumbersFace.RowState, runs: Bool) {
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
        case .checked: return ". Written and checked."
        case .failed: return ". Failed."
        case .unchecked: return ". Written, not checked."
        }
    }
}
