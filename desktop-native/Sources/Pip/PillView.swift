import PipCore
import SwiftUI

/// What the panel draws. The controller sets it; the view only reads it.
@MainActor
@Observable
final class PillScene {
    /// The face to draw. Kept while the pill shrinks away, so the text does not vanish first.
    var face: PillFace?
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
    static let panelSize = CGSize(width: 560, height: 250)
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
                VStack(alignment: .leading, spacing: 18) {
                    if let why = scene.face?.why, scene.pillOpen {
                        WhyCardView(card: why, solid: solid, strong: contrast == .increased)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { scene.cardFrame = $0 }
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                    }
                    pill
                }
                .padding(.bottom, PillMetrics.pillLift)
            }
            .padding(.leading, PillMetrics.dogLeft)
        }
        .frame(width: PillMetrics.panelSize.width, height: PillMetrics.panelSize.height)
        .environment(\.colorScheme, .light)   // honey glass and ink text look the same in Light and Dark Mode
        .animation(reduceMotion ? Theme.fade : Theme.grow, value: scene.face?.why)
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
                PillLabel(face: face, scene: scene, solid: solid, strong: contrast == .increased)
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
                    .id(face.text + String(describing: face.accessory))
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
        .accessibilityLabel("Pip")
    }
}

/// Honey Liquid Glass, or solid honey when macOS is set to reduce transparency or increase contrast.
struct PillSurface<S: Shape>: ViewModifier {
    var solid: Bool
    var strong: Bool
    var shape: S

    func body(content: Content) -> some View {
        if solid {
            content
                .background(Theme.honey, in: shape)
                .overlay(shape.stroke(Theme.ink.opacity(strong ? 1 : 0.4), lineWidth: strong ? 2 : 1))
                .shadow(color: .black.opacity(0.22), radius: 12, y: 6)
        } else {
            // Honey on real Liquid Glass, with a soft highlight at the top and a thin rim light.
            content
                .background {
                    shape.fill(Theme.honeyWash).shadow(color: Theme.shadow, radius: 8, y: 4)
                    shape.fill(LinearGradient(colors: [.white.opacity(0.4), .white.opacity(0)], startPoint: .top,
                                              endPoint: .center))
                    shape.stroke(Theme.rim, lineWidth: 1)
                }
                .glassEffect(Theme.glass, in: shape)
        }
    }
}

/// One line and one accessory: the key hint, the progress bar, or Undo.
struct PillLabel: View {
    let face: PillFace
    let scene: PillScene
    var solid: Bool
    var strong: Bool

    private let ink = Theme.ink

    var body: some View {
        HStack(spacing: 12) {
            Text(face.text)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ink)
                .lineLimit(1)
                .accessibilityAddTraits(face.clickAccepts ? .isButton : [])
                .accessibilityHint(face.clickAccepts ? "\(PillKey.yes.spoken) says yes." : "")
            if face.demo {
                Text("Demo")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(ink)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .modifier(Chip(solid: solid, strong: strong))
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
                    .modifier(Chip(solid: solid, strong: strong))
                    .accessibilityHidden(true)
                Button(action: scene.onWaveOff) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(ink.opacity(0.75))
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Send Pip away")
                .accessibilityHint(PillKey.waveOff.spoken)
                .padding(.leading, -6)
            case .progress(let step, let of):
                ZStack(alignment: .leading) {
                    Capsule().fill(ink.opacity(0.2))
                    Capsule().fill(ink).frame(width: 40 * CGFloat(step) / CGFloat(max(1, of)))
                }
                .frame(width: 40, height: 4)
                .padding(.trailing, 8)
                .animation(.linear(duration: 0.3), value: step)
                .accessibilityHidden(true)
            case .undo:
                Button(action: scene.onUndo) {
                    Text("Undo")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.cream)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(ink, in: Capsule())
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

/// The key cap and the Demo tag: a slightly darker, bronze layer on the honey glass.
struct Chip: ViewModifier {
    var solid: Bool
    var strong: Bool

    func body(content: Content) -> some View {
        content.background(Theme.bronze.opacity(solid ? 0.3 : 0.38), in: Capsule())
            .overlay(Capsule().stroke(strong ? Theme.ink : Theme.cream.opacity(0.55), lineWidth: strong ? 1 : 0.6))
    }
}

/// Three short lines: what, the reason, where Pip has it from.
struct WhyCardView: View {
    let card: WhyCard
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
