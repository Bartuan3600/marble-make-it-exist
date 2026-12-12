import CoreGraphics

/// Where the dog and the pill sit on the bottom edge. Chosen once per appearance, then fixed.
public enum PillSlot: String, CaseIterable, Sendable {
    case centre, right, left
}

/// Picks a slot that does not cover what the person is typing in. Pure geometry, AppKit
/// coordinates (origin bottom-left).
public enum PillPlacement {
    /// The dog plus the widest pill, and how far they reach up from the edge.
    public static let groupSize = CGSize(width: 440, height: 80)
    public static let sideMargin: CGFloat = 24

    /// The rectangle the dog and pill may cover in this slot. `area`: the screen's visible frame.
    /// `bottom`: the edge the dog peeks from (the top of the Dock area, or the screen's edge).
    public static func groupRect(_ slot: PillSlot, area: CGRect, bottom: CGFloat) -> CGRect {
        let x: CGFloat
        switch slot {
        case .centre: x = area.midX - groupSize.width / 2
        case .right: x = area.maxX - sideMargin - groupSize.width
        case .left: x = area.minX + sideMargin
        }
        return CGRect(x: x.rounded(), y: bottom, width: groupSize.width, height: groupSize.height)
    }

    /// - `focus`: the frame of the focused control in the front app, if Pip could read it.
    /// - `canReadFocus`: false when Accessibility is not allowed; then Pip keeps out of the way
    ///   at the bottom right, because it cannot know where the person types.
    /// The first free slot of centre, right, left wins; if the focused control covers all three,
    /// the right corner is the least in the way.
    public static func pick(area: CGRect, bottom: CGFloat, focus: CGRect?, canReadFocus: Bool) -> PillSlot {
        guard canReadFocus else { return .right }
        guard let focus, !focus.isEmpty else { return .centre }
        return PillSlot.allCases.first { !groupRect($0, area: area, bottom: bottom).intersects(focus) } ?? .right
    }
}
