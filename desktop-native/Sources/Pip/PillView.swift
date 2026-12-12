import PipCore
import SwiftUI

/// What the panel draws. The controller sets it; the view only reads it.
@MainActor
@Observable
final class PillScene {
    /// The look to draw. Kept while the pill shrinks away, so the text does not vanish first.
    var face: PillLook?
    var dog = DogState.offer
    var dogUp = false
    /// The dog goes down slowly (Watching was turned off).
    var slowSink = false
    var pillOpen = false
    /// Counts up for every nod (on yes).
    var nods = 0
    /// Counts up for every jump with a flip (Watching was turned on).
    var saltos = 0
    /// Frames in window coordinates (top-left origin), for click-through and hover.
    var pillFrame: CGRect = .zero
    var cardFrame: CGRect = .zero

    var onAccept: () -> Void = {}
    var onWaveOff: () -> Void = {}
    var onUndo: () -> Void = {}
}

/// Sizes from the design files (Main.dc.html, Motion.dc.html). Colours and timing: Theme.
enum PillMetrics {
    /// Room for the dog, the widest pill and the tallest card (three items with their values, the why lines).
    static let panelSize = CGSize(width: 560, height: 360)
    static let dogSize: CGFloat = 84
    static let dogRest: CGFloat = 26      // translateY while visible: ear tips level with the pill's top, chin below the edge
    static let dogHidden: CGFloat = 90
    static let dogNod: CGFloat = 6
    static let pillHeight: CGFloat = 44
    static let pillLift: CGFloat = 14     // the pill floats this far above the edge
    /// The pill starts close to the dog's cheek, inside the dog's box, so it grows out from beside the head.
    static let gap: CGFloat = -4
    static let closedWidth: CGFloat = 44
    static let cardWidth: CGFloat = 340
    /// The dog's left edge inside the panel. PillPlacement decides where that lands on screen.
    static let dogLeft: CGFloat = 8

}

/// The jump with a full flip when Watching turns on ("Salto" in pip-ui.mjs).
struct Salto {
    var turn: CGFloat = 0
    var lift: CGFloat = 0
}

struct PillRootView: View {
    let scene: PillScene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var contentWidth: CGFloat = PillMetrics.closedWidth

    private var solid: Bool { reduceTransparency || contrast == .increased }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear
            HStack(alignment: .bottom, spacing: PillMetrics.gap) {
                dog
                VStack(alignment: .leading, spacing: 12) {
                    if let face = scene.face, scene.pillOpen {
                        if let routine = face.card {
                            // A routine with two or more items: what Eti will touch stays with the pill.
                            // The why lines open inside this card (for one item they bring the card).
                            RoutineCardView(routine: routine, why: face.why, proposes: face.proposes, runs: face.runs,
                                            solid: solid, strong: contrast == .increased)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { scene.cardFrame = $0 }
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                        } else if let why = face.why {
                            WhyCardView(card: why, solid: solid, strong: contrast == .increased)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { scene.cardFrame = $0 }
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                        }
                    }
                    pill
                }
                .padding(.bottom, PillMetrics.pillLift)
            }
            .padding(.leading, PillMetrics.dogLeft)
        }
        .frame(width: PillMetrics.panelSize.width, height: PillMetrics.panelSize.height)
        .environment(\.colorScheme, .light)   // white surface and ink text look the same in Light and Dark Mode
        .animation(reduceMotion ? Theme.fade : Theme.grow, value: scene.face?.why)
        .animation(reduceMotion ? Theme.fade : Theme.grow, value: scene.face?.card?.items.count)
        .animation(reduceMotion ? Theme.fade : Theme.grow, value: scene.pillOpen)
    }

    // MARK: Dog

    @ViewBuilder private var dog: some View {
        let strong = contrast == .increased
        if reduceMotion {
            // Reduce Motion: the dog fades in place. No slide, no overshoot, no nod, no jump.
            DogHead(state: scene.dog, awake: scene.dogUp, solid: solid, contrast: strong)
                .offset(y: PillMetrics.dogRest)
                .opacity(scene.dogUp ? 1 : 0)
                .animation(Theme.fade, value: scene.dogUp)
        } else {
            // The flip goes into the dog's pose, not a view rotation: glass does not follow those.
            KeyframeAnimator(initialValue: Salto(), trigger: scene.saltos) { salto in
                DogHead(state: scene.dog, awake: scene.dogUp, solid: solid, contrast: strong, spin: salto.turn)
                    .offset(y: salto.lift)
            } keyframes: { _ in
                KeyframeTrack(\.turn) {
                    CubicKeyframe(360, duration: Theme.saltoSeconds)
                    MoveKeyframe(0)
                }
                KeyframeTrack(\.lift) {
                    SpringKeyframe(-PillMetrics.dogRest - 14, duration: Theme.saltoSeconds * 0.5)
                    SpringKeyframe(0, duration: Theme.saltoSeconds * 0.5, spring: .bouncy)
                }
            }
            .keyframeAnimator(initialValue: CGFloat(0), trigger: scene.nods) { view, nod in
                view.offset(y: nod)
            } keyframes: { _ in
                CubicKeyframe(PillMetrics.dogNod, duration: 0.27)
                CubicKeyframe(0, duration: 0.27)
            }
            .offset(y: scene.dogUp ? PillMetrics.dogRest : PillMetrics.dogHidden)
            .animation(scene.dogUp ? Theme.peek : (scene.slowSink ? Theme.slowSink : Theme.sink), value: scene.dogUp)
        }
    }

    // MARK: Pill

    private var pill: some View {
        let open = scene.pillOpen
        let width = open ? max(PillMetrics.closedWidth, contentWidth) : PillMetrics.closedWidth
        return ZStack(alignment: .leading) {
            if let face = scene.face {
                PillLabel(face: face, scene: scene, strong: contrast == .increased)
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
                    .id(Self.labelID(face))
                    .transition(.opacity)
                    .opacity(open ? 1 : 0)
            }
        }
        .frame(width: reduceMotion ? max(PillMetrics.closedWidth, contentWidth) : width,
               height: PillMetrics.pillHeight, alignment: .leading)
        .clipShape(Capsule())
        .contentShape(Capsule())
        .modifier(PillSurface(solid: solid, strong: contrast == .increased, shape: Capsule()))
        .opacity(open ? 1 : 0)
        .onTapGesture {
            if scene.face?.clickAccepts == true { scene.onAccept() }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { scene.pillFrame = $0 }
        .animation(reduceMotion ? Theme.fade : Theme.grow, value: open)
        .animation(reduceMotion ? Theme.fade : Theme.grow, value: contentWidth)
        .animation(Theme.fade, value: scene.face)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Eti")
    }

    /// A new id fades the old label out and the new one in. While rows are counted ("Row 2 of 3")
    /// the label stays the same view, so only the number rolls and Stop does not flicker.
    private static func labelID(_ face: PillLook) -> String {
        if case .progress(_, _, true) = face.accessory { return "run" }
        return face.text + String(describing: face.accessory)
    }
}

/// The white surface of the pill and the cards: white on Liquid Glass, or plain white with an ink
/// outline when macOS is set to reduce transparency or increase contrast.
struct PillSurface<S: Shape>: ViewModifier {
    var solid: Bool
    var strong: Bool
    var shape: S

    func body(content: Content) -> some View {
        if solid {
            content
                .background(Theme.cream, in: shape)
                .overlay(shape.stroke(Theme.ink.opacity(strong ? 1 : 0.4), lineWidth: strong ? 2 : 1))
                .shadow(color: .black.opacity(0.22), radius: 12, y: 6)
        } else {
            // White on real Liquid Glass. The bronze edge and the soft shadow hold it on a white window.
            content
                .background {
                    shape.fill(Theme.paperWash).shadow(color: Theme.paperShadow, radius: 10, y: 4)
                    shape.stroke(Theme.paperEdge, lineWidth: 1)
                }
                .glassEffect(Theme.glass, in: shape)
        }
    }
}

/// One line and one accessory: the key hint, the progress bar or Stop, or Undo.
struct PillLabel: View {
    let face: PillLook
    let scene: PillScene
    var strong: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let ink = Theme.ink

    var body: some View {
        HStack(spacing: 12) {
            Text(face.text)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ink)
                .lineLimit(1)
                .monospacedDigit()
                .contentTransition(reduceMotion ? .opacity : .numericText())
                .animation(reduceMotion ? Theme.fade : .snappy(duration: 0.35), value: face.text)
                .accessibilityAddTraits(face.clickAccepts ? .isButton : [])
                .accessibilityHint(face.clickAccepts ? "\(PillKey.yes.spoken) says yes." : "")
            if face.demo {
                Text("Demo")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(ink)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .modifier(Chip(strong: strong, edged: false))   // a tag, not something to press
                    .accessibilityLabel("This is a demo offer")
            }
            switch face.accessory {
            case .none:
                Color.clear.frame(width: 2, height: 1)
            case .key(let yes):
                Text(yes ? "\(PillKey.yes.label) yes" : PillKey.yes.label)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ink)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .modifier(Chip(strong: strong))
                    .accessibilityHidden(true)
                Button(action: scene.onWaveOff) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(ink.opacity(0.75))
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Send Eti away")
                .accessibilityHint(PillKey.waveOff.spoken)
                .padding(.leading, -6)
            case .progress(let step, let of, let stop):
                // A routine says how far it is in words, and its card ticks the items off: no bar on top of that.
                if face.routine == nil {
                    ZStack(alignment: .leading) {
                        Capsule().fill(ink.opacity(0.2))
                        Capsule().fill(ink).frame(width: 40 * CGFloat(min(step, max(1, of))) / CGFloat(max(1, of)))
                    }
                    .frame(width: 40, height: 4)
                    .padding(.trailing, stop ? 0 : 8)
                    .animation(.linear(duration: 0.3), value: step)
                    .accessibilityHidden(true)
                }
                if stop {
                    // The same chip as the yes key, but a button: a click or the wave-off key stops the run.
                    Button(action: scene.onWaveOff) {
                        Text("\(PillKey.waveOff.label) stop")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .modifier(Chip(strong: strong))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop")
                    .accessibilityHint("\(PillKey.waveOff.spoken) stops. What is already done stays until you undo it.")
                }
            case .undo:
                Button(action: scene.onUndo) {
                    Text("Undo")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(ink)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .modifier(Chip(strong: strong))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Undo")
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 8)
        .frame(height: PillMetrics.pillHeight)
    }
}

/// Honey on the white pill: the key caps, Stop, Undo and the Demo tag. Ink on honey is 9:1.
/// `edged`: a bronze outline, for what can be pressed (honey alone is too close to white to show a shape).
struct Chip: ViewModifier {
    var strong: Bool
    var edged = true

    func body(content: Content) -> some View {
        content.background(Theme.honey, in: Capsule())
            .overlay(Capsule().stroke(strong ? Theme.ink : Theme.bronze, lineWidth: 1).opacity(edged || strong ? 1 : 0))
    }
}

/// Three short lines: what, the reason, where Eti has it from.
struct WhyCardView: View {
    let card: WhyLook
    var solid: Bool
    var strong: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(card.what)
                .font(.system(size: 15, weight: .bold))
                .lineLimit(1)
            if !card.reason.isEmpty {
                Text(card.reason)
                    .font(.system(size: 13))
                    .lineSpacing(2)
                    .lineLimit(2)
            }
            if !card.source.isEmpty {
                Text(card.source)
                    .font(.system(size: 12))
                    .opacity(0.85)
                    .lineLimit(1)
            }
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(width: PillMetrics.cardWidth, alignment: .leading)
        .modifier(PillSurface(solid: solid, strong: strong, shape: RoundedRectangle(cornerRadius: 22, style: .continuous)))
        .accessibilityElement(children: .combine)
    }
}
