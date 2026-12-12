import PipCore
import SwiftUI

/// What the dog is doing. Sparsh's mascot states (MASCOT_BY_MODE in desktop/pill-state.mjs),
/// with his accessory per state: magnifier while offering or asking, glasses while working.
enum DogState: Equatable {
    case hello       // Watching was just turned on
    case offer       // "peek"
    case question    // "asking"
    case working
    case done
    case leaving     // "sinking": undone, waved off, failed
    case asleep      // "sleeping": Watching was turned off

    init(_ mood: PillFace.Mood) {
        switch mood {
        case .offer: self = .offer
        case .question: self = .question
        case .working: self = .working
        case .done: self = .done
        case .leaving: self = .leaving
        }
    }

    var accessory: DogAccessory? {
        switch self {
        case .offer, .question: return .magnifier
        case .working: return .glasses
        case .hello, .done, .leaving, .asleep: return nil
        }
    }

    var eyes: DogEyes {
        switch self {
        case .done: return .smile
        case .leaving, .asleep: return .shut
        case .hello, .offer, .question, .working: return .open
        }
    }
}

enum DogAccessory: Equatable { case magnifier, glasses }
enum DogEyes: Equatable { case open, smile, shut }

/// Everything that moves. Angles in degrees, distances in points of the 84 x 84 drawing box.
struct DogPose: Equatable {
    var earL: CGFloat = 0     // positive: outward
    var earR: CGFloat = 0
    var droop: CGFloat = 0    // 0 upright ... 1 hanging
    var tilt: CGFloat = 0     // head, clockwise
    var x: CGFloat = 0
    var y: CGFloat = 0
    var faceX: CGFloat = 0    // eyes and nose slide with a head turn
    var lids: CGFloat = 0     // 0 open ... 1 shut
    var mouth: CGFloat = 0    // 0 shut ... 1 open (only for a treat)

    /// Sparsh's keyframes are for a livelier web mascot; over someone's work Eti moves half as far.
    private static let calm: CGFloat = 0.5
    /// His drawing is 56 px wide, this one 84.
    private static let scale: CGFloat = 1.5

    /// The pose without motion (Reduce Motion).
    static func still(_ state: DogState) -> DogPose {
        switch state {
        case .hello, .working, .done: return DogPose()
        case .offer: return DogPose(earL: 5, earR: 5, faceX: 1.2)
        case .question: return DogPose(earL: 2, earR: 7, tilt: 5, faceX: 1.2)
        case .leaving, .asleep: return DogPose(droop: 1, lids: 1)
        }
    }

    /// Listening, without motion: the ear on the pill's side is turned to the voice, the other one
    /// stands straight up, and the head leans toward the pill.
    static let listeningStill = DogPose(earL: -4, earR: 9, tilt: 6, faceX: 1.8)

    /// Listening, `t` seconds in. The head holds still (a dog that listens does not fidget); only
    /// the turned ear lifts a little with the voice. `level`: 0 quiet ... 1 loud.
    static func listening(_ t: CGFloat, level: CGFloat) -> DogPose {
        var pose = listeningStill
        pose.earR += 3 * min(1, max(0, level))
        pose.tilt += calm * key(cycle(t, 4.4), [(0, 0), (0.5, 1.6), (1, 0)])
        pose.lids = blink(t)
        return pose
    }

    private static func blink(_ t: CGFloat) -> CGFloat {
        key(cycle(t, 5.2), [(0, 0), (0.93, 0), (0.96, 1), (1, 0)])                          // pip-blink
    }

    /// The pose `t` seconds after the state began. Durations and curves are pip.css's.
    static func live(_ state: DogState, _ t: CGFloat) -> DogPose {
        var pose = still(state)
        let blink = Self.blink(t)
        switch state {
        case .hello:
            pose.lids = blink
        case .offer:
            // pip-alert-ear once, then the idle twitch (pip-twitch: 6.2 s left, 7.9 s right).
            let alert: [(CGFloat, CGFloat)] = [(0, 0), (0.2, 10), (0.36, -3), (0.5, 5), (1, 0)]
            let twitch: [(CGFloat, CGFloat)] = [(0, 0), (0.88, 0), (0.91, 9), (0.94, -3), (0.97, 4), (1, 0)]
            pose.earL += calm * (t < 1.8 ? key(t / 1.8, alert) : key(cycle(t, 6.2), twitch))
            pose.earR += calm * (t < 1.8 ? key(t / 1.8, alert) : key(cycle(t + 2.7, 7.9), twitch))
            let p = cycle(max(0, t - 0.55), 3.6)                                            // pip-tilt-curious
            pose.tilt = calm * key(p, [(0, -11), (0.3, 7), (0.45, 7), (0.7, -13), (0.78, -8), (1, -11)])
            pose.faceX += calm * scale * key(p, [(0, -2.6), (0.3, 2.8), (0.45, 2.8), (0.7, -3.2), (1, -2.6)])
            pose.lids = blink
        case .question:
            let p = cycle(t, 3.2)                                                           // pip-tilt-ask
            pose.tilt = calm * key(p, [(0, 10), (0.4, -6), (0.55, -6), (0.75, 12), (1, 10)])
            pose.faceX += calm * scale * key(p, [(0, 2.6), (0.4, -2.4), (0.55, -2.4), (0.75, 3), (1, 2.6)])
            pose.earR += calm * key(cycle(t, 2.2), [(0, 0), (0.2, 10), (0.36, -3), (0.5, 5), (1, 0)])
            pose.lids = blink
        case .working:
            let p = cycle(t, 0.9)                                                           // pip-focus-wiggle
            pose.tilt = calm * key(p, [(0, -5), (0.5, 5), (1, -5)])
            pose.x = calm * key(p, [(0, -1), (0.25, -1), (0.5, 1), (0.75, 1), (1, -1)])
            pose.y = calm * key(p, [(0, 0), (0.25, -2), (0.5, 0), (0.75, -2), (1, 0)])
            pose.earL = calm * key(p, [(0, -4), (0.5, 5), (1, -4)])                         // pip-counter-l / -r
            pose.earR = calm * key(p, [(0, 5), (0.5, -4), (1, 5)])
            pose.faceX = scale * key(cycle(t, 1.8), [(0, -1.6), (0.5, 1.6), (1, -1.6)])     // pip-scan
        case .done:
            if t < 1.5 {                                                                    // pip-celebrate, once
                let p = t / 1.5
                pose.y = calm * scale * key(p, [(0, 0), (0.15, -11), (0.3, 0), (0.45, -7), (0.6, 0), (0.75, -3), (1, 0)])
                pose.tilt = calm * key(p, [(0, 0), (0.15, -9), (0.3, 8), (0.45, -7), (0.6, 6), (0.75, -4), (1, 0)])
            } else {                                                                        // pip-happy-idle
                let p = cycle(t - 1.5, 3.2)
                pose.tilt = calm * key(p, [(0, 0), (0.125, -4), (0.375, 4), (0.625, -4), (0.875, 4), (1, 0)])
                pose.earL = calm * key(p, [(0, 6), (0.5, -8), (1, 6)])                      // pip-flop
                pose.earR = calm * key(p, [(0, 6), (0.5, -8), (1, 6)])
            }
        case .leaving, .asleep:
            break
        }
        return pose
    }

    /// `k` = 0: this pose, 1: `other`.
    func mixed(with other: DogPose, _ k: CGFloat) -> DogPose {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * k }
        return DogPose(earL: mix(earL, other.earL), earR: mix(earR, other.earR), droop: mix(droop, other.droop),
                       tilt: mix(tilt, other.tilt), x: mix(x, other.x), y: mix(y, other.y),
                       faceX: mix(faceX, other.faceX), lids: mix(lids, other.lids), mouth: mix(mouth, other.mouth))
    }

    // MARK: Treat

    /// The person throws Eti a treat (Treat.swift). `t` seconds after the throw, on top of whatever
    /// the head is doing: the ears go up, Eti hops to snap the bone, chews with a wag, and comes down.
    func treated(_ t: CGFloat) -> DogPose {
        guard t >= 0, t < Treat.seconds else { return self }
        var pose = self
        pose.y += Self.key(t, [(0, 0), (0.16, 2), (0.42, -15), (0.56, -9), (0.68, -12), (0.8, -9), (0.98, -10), (1.25, 0)])
        pose.tilt += Self.key(t, [(0, 0), (0.2, 5), (0.42, -3), (0.56, 6), (0.7, -6), (0.84, 5), (0.98, -3), (1.12, 0)])
        let ears = Self.key(t, [(0, 0), (0.18, 9), (0.42, 4), (0.56, -6), (0.7, 7), (0.84, -5), (0.98, 4), (1.25, 0)])
        pose.earL += ears
        pose.earR += ears
        pose.faceX += Self.key(t, [(0, 0), (0.2, 1.6), (0.42, 0)])
        pose.lids = 0
        pose.mouth = Self.key(t, [(0, 0), (0.24, 0), (0.38, 1), (0.46, 0.3), (0.6, 0.45), (0.72, 0.3), (0.84, 0.45),
                                  (0.96, 0.25), (1.1, 0)])
        return pose
    }

    /// Where a point of the drawing box is once the head has tilted and moved.
    func placed(_ point: CGPoint) -> CGPoint {
        let angle = tilt * .pi / 180
        let dx = point.x - DogPart.neck.x, dy = point.y - DogPart.neck.y
        return CGPoint(x: DogPart.neck.x + dx * cos(angle) - dy * sin(angle) + x,
                       y: DogPart.neck.y + dx * sin(angle) + dy * cos(angle) + y)
    }

    private static func cycle(_ t: CGFloat, _ seconds: CGFloat) -> CGFloat {
        (t / seconds).truncatingRemainder(dividingBy: 1)
    }

    /// CSS-style keyframes: (part of the cycle, value) stops, eased in and out between them.
    static func key(_ phase: CGFloat, _ stops: [(CGFloat, CGFloat)]) -> CGFloat {
        guard let first = stops.first, let last = stops.last else { return 0 }
        if phase <= first.0 { return first.1 }
        for (a, b) in zip(stops, stops.dropFirst()) where phase <= b.0 {
            let k = (phase - a.0) / max(0.0001, b.0 - a.0)
            return a.1 + (b.1 - a.1) * k * k * (3 - 2 * k)
        }
        return last.1
    }
}

/// The parts of the head as smooth paths in an 84 x 84 box. A shepherd-type head seen from the
/// front: two upright ears, a round skull with cheeks, a muzzle that stands out.
struct DogPart: Shape {
    enum Kind { case outline, ears, innerEars, muzzle, nose, brows }
    var kind: Kind
    var pose = DogPose()
    /// Also apply the head's tilt and shift. Only for the glass shape: glass does not follow a
    /// view's rotation, so its outline has to carry the movement itself.
    var moved = false

    static let box: CGFloat = 84
    /// The head turns around this point (in the box).
    static let neck = CGPoint(x: 42, y: 60.5)

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / Self.box
        var fit = CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: s, y: s)
        if moved {
            fit = fit.translatedBy(x: Self.neck.x + pose.x, y: Self.neck.y + pose.y)
                .rotated(by: pose.tilt * .pi / 180)
                .translatedBy(x: -Self.neck.x, y: -Self.neck.y)
        }
        return unit.applying(fit)
    }

    private var unit: Path {
        switch kind {
        case .outline: return Self.skull.union(ear(Self.ear, left: true)).union(ear(Self.ear, left: false))
        case .ears: return ear(Self.ear, left: true).union(ear(Self.ear, left: false))
        case .innerEars:
            var both = ear(Self.innerEar, left: true)
            both.addPath(ear(Self.innerEar, left: false))
            return both
        case .muzzle: return Self.muzzle
        case .nose: return Self.nose
        case .brows: return Self.brows
        }
    }

    /// An ear, turned around its base by the pose. The right ear is the left one mirrored.
    private func ear(_ shape: Path, left: Bool) -> Path {
        let angle = ((left ? pose.earL : pose.earR) + 26 * pose.droop) * .pi / 180      // 26°, scaleY .82: pip.css "sleeping"
        let turn = CGAffineTransform(translationX: 24, y: 38)
            .rotated(by: -angle)
            .scaledBy(x: 1, y: 1 - 0.18 * pose.droop)
            .translatedBy(x: -24, y: -38)
        let turned = shape.applying(turn)
        return left ? turned : turned.applying(CGAffineTransform(translationX: Self.box, y: 0).scaledBy(x: -1, y: 1))
    }

    private static func curves(from start: CGPoint, _ segments: [(CGPoint, CGPoint, CGPoint)]) -> Path {
        var path = Path()
        path.move(to: start)
        for (to, c1, c2) in segments { path.addCurve(to: to, control1: c1, control2: c2) }
        path.closeSubpath()
        return path
    }

    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    private static let skull = curves(from: p(42, 21), [
        (p(73, 47), p(59, 21), p(73, 31)),
        (p(42, 84), p(73, 68), p(60, 84)),
        (p(11, 47), p(24, 84), p(11, 68)),
        (p(42, 21), p(11, 31), p(25, 21)),
    ])

    /// Left ear: convex outer edge, rounded tip, base inside the skull.
    private static let ear = curves(from: p(12, 44), [
        (p(17.5, 6.5), p(8, 30), p(10.5, 15)),
        (p(25, 6.5), p(19.5, 2.5), p(23.5, 3)),
        (p(40, 27), p(29, 14), p(34, 21)),
        (p(30, 44), p(38, 34), p(34, 40)),
    ])

    private static let innerEar = curves(from: p(16.5, 33), [
        (p(20, 12), p(14.5, 26), p(16.5, 18)),
        (p(32.5, 26.5), p(23.5, 16.5), p(28, 22)),
        (p(16.5, 33), p(27, 28.5), p(21, 31)),
    ])

    private static let muzzle = curves(from: p(42, 44.5), [
        (p(57, 60), p(50.5, 44.5), p(57, 51)),
        (p(42, 76), p(57, 70), p(51, 76)),
        (p(27, 60), p(33, 76), p(27, 70)),
        (p(42, 44.5), p(27, 51), p(33.5, 44.5)),
    ])

    /// A soft rounded triangle.
    private static let nose = curves(from: p(42, 47.8), [
        (p(47.2, 50), p(44.8, 47.8), p(47.2, 48.3)),
        (p(42, 55.4), p(47.2, 52.6), p(44, 55.4)),
        (p(36.8, 50), p(40, 55.4), p(36.8, 52.6)),
        (p(42, 47.8), p(36.8, 48.3), p(39.2, 47.8)),
    ])

    /// Two short arcs above the eyes (stroked, not filled).
    private static let brows: Path = {
        var path = Path()
        path.move(to: p(24.5, 33.5))
        path.addQuadCurve(to: p(35, 32.5), control: p(29.5, 30))
        path.move(to: p(49, 32.5))
        path.addQuadCurve(to: p(59.5, 33.5), control: p(54.5, 30))
        return path
    }()
}

/// The dog: a small honey glass figurine, alive while it is on screen.
/// `awake` is false while it is below the edge; then nothing here runs.
struct DogHead: View {
    var state: DogState
    var awake: Bool
    var solid: Bool
    var contrast: Bool
    /// Extra turn of the head in degrees (the flip when Watching turns on).
    var spin: CGFloat = 0
    /// The microphone is on: the dog listens, in whatever state it is.
    var listening = false
    /// How loud the voice is, 0 to 1. Only read while listening.
    var level: CGFloat = 0
    /// Drawn on a plain surface (the window): no glass and no outline, only the figure and its shadow.
    var plain = false
    /// How big the head is drawn, 1 = the 84-point box. The pill's dog is smaller (PillMetrics.dogScale).
    var scale: CGFloat = 1
    /// Counts up for every treat the person throws (Treat.swift).
    var treats = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var since = Date()
    @State private var from = DogPose()
    /// When the last treat was thrown. Its motion runs for `Treat.seconds` from then.
    @State private var treatAt: Date?
    /// Reduce Motion: the treat is on screen (it only fades in and out).
    @State private var stillTreat = false

    /// What decides the motion: the state, and whether the dog listens.
    private struct Mode: Equatable {
        var state: DogState
        var listening: Bool
    }

    var body: some View {
        let mode = Mode(state: state, listening: listening)
        return TimelineView(.animation(paused: !awake || reduceMotion)) { timeline in
            let treat = treatTime(at: timeline.date)
            let pose = pose(for: mode, at: timeline.date)
            DogFigure(state: state, pose: pose, solid: solid, contrast: contrast,
                      still: reduceMotion, plain: plain, eyes: treat.map(Treat.eyes), scale: scale)
                .overlay { if let treat { TreatInFlight(t: treat, pose: pose).scaleEffect(scale) } }
        }
        .overlay {
            if stillTreat { TreatStill().scaleEffect(scale).transition(.opacity) }
        }
        .onChange(of: mode) { old, _ in
            let now = Date()
            from = pose(for: old, at: now)   // start the new motion from where the head is
            since = now
        }
        .onChange(of: treats) { _, _ in
            guard awake else { return }
            if reduceMotion {
                // Reduce Motion: the bone and the heart fade in over the happy face, and out again.
                withAnimation(Theme.fade) { stillTreat = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + Treat.seconds) {
                    withAnimation(Theme.fade) { stillTreat = false }
                }
            } else {
                treatAt = Date()
            }
        }
        .onChange(of: awake) { _, up in
            if !up { treatAt = nil; stillTreat = false }
        }
        .frame(width: DogPart.box * scale, height: DogPart.box * scale)
        .accessibilityHidden(true)           // decoration: VoiceOver reads the pill, not the dog
    }

    private func pose(for mode: Mode, at date: Date) -> DogPose {
        guard awake, !reduceMotion else { return mode.listening ? DogPose.listeningStill : DogPose.still(mode.state) }
        let t = CGFloat(max(0, date.timeIntervalSince(since)))
        let k = min(1, t / 0.3)
        let to = mode.listening ? DogPose.listening(t, level: level) : DogPose.live(mode.state, t)
        var pose = from.mixed(with: to, k * k * (3 - 2 * k))
        pose.tilt += spin
        if let treat = treatTime(at: date) { pose = pose.treated(treat) }
        return pose
    }

    /// Seconds since the treat was thrown, while its motion runs.
    private func treatTime(at date: Date) -> CGFloat? {
        guard awake, !reduceMotion, let treatAt else { return nil }
        let t = CGFloat(date.timeIntervalSince(treatAt))
        return t >= 0 && t < Treat.seconds ? t : nil
    }
}

/// What the drawn dog sits on: Liquid Glass in the head's outline, or an ink outline when macOS
/// is set to reduce transparency or increase contrast.
struct DogBody: ViewModifier {
    var outline: DogPart
    var solid: Bool
    var contrast: Bool
    var plain = false

    func body(content: Content) -> some View {
        if plain {
            content
        } else if solid {
            content.overlay(outline.stroke(Theme.ink.opacity(contrast ? 1 : 0.5), lineWidth: contrast ? 2 : 1))
        } else {
            content.etiGlass(in: outline)
        }
    }
}

/// One frame of the dog. Layers, back to front: honey on glass, bronze ears, volume shadow,
/// cream muzzle, highlight and rim light, then the only opaque parts: eyes and nose.
struct DogFigure: View {
    var state: DogState
    var pose: DogPose
    var solid: Bool
    var contrast: Bool
    var still: Bool
    var plain = false
    /// The eyes for a moment, whatever the state says (a treat: wide open, then happy).
    var eyes: DogEyes? = nil
    /// How big the figure is drawn, 1 = the 84-point box. Everything inside is laid out in that box
    /// and scaled as one; the glass outline gets the smaller frame, so it scales with it.
    var scale: CGFloat = 1
    /// The treat (TreatReward.swift): open mouth, happy eyes, blush and sparkles. At rest everywhere but the pill.
    @Environment(\.treatBeat) private var treat

    private var outline: DogPart { DogPart(kind: .outline, pose: pose) }
    private static let eyeY: CGFloat = 39.5
    private static let eyeXs: [CGFloat] = [30, 54]

    var body: some View {
        ZStack {
            if solid {
                outline.fill(Theme.honey)
            } else {
                outline.fill(Theme.honeyWash).shadow(color: Theme.shadow, radius: 8, y: 4)
            }
            shading
            face
            accessory
            TreatFaceLayer(beat: treat, faceX: pose.faceX)
        }
        .frame(width: DogPart.box, height: DogPart.box)
        .rotationEffect(.degrees(pose.tilt), anchor: UnitPoint(x: DogPart.neck.x / DogPart.box, y: DogPart.neck.y / DogPart.box))
        .offset(x: pose.x, y: pose.y)
        .scaleEffect(scale)
        .frame(width: DogPart.box * scale, height: DogPart.box * scale)
        .modifier(DogBody(outline: DogPart(kind: .outline, pose: pose, moved: true), solid: solid, contrast: contrast,
                          plain: plain))
    }

    @ViewBuilder private var shading: some View {
        // Bronze ears, darker inside.
        DogPart(kind: .ears, pose: pose)
            .fill(LinearGradient(colors: [Theme.bronze.opacity(0.7), Theme.bronze.opacity(0)],
                                 startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.52)))
        DogPart(kind: .innerEars, pose: pose).fill(Theme.bronze.opacity(0.85))
        // Volume: the head gets darker toward the edge it peeks over.
        outline.fill(LinearGradient(stops: [.init(color: .clear, location: 0.42),
                                            .init(color: Theme.bronze.opacity(0.5), location: 0.74)],
                                    startPoint: .top, endPoint: .bottom))
        // The muzzle stands out: a shadow under it, then a brighter cream layer.
        DogPart(kind: .muzzle).fill(Theme.bronze.opacity(0.55)).blur(radius: 2).offset(y: 1.5).mask(outline)
        DogPart(kind: .muzzle)
            .fill(LinearGradient(colors: [Theme.cream, Theme.cream.opacity(0.6)], startPoint: .top, endPoint: .bottom))
            .offset(x: pose.faceX * 0.3)
        if !solid {
            // Specular highlight from the upper left, and a thin rim light on the outline.
            outline.fill(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0)],
                                        startPoint: .topLeading, endPoint: UnitPoint(x: 0.6, y: 0.6)))
            outline.stroke(Theme.rim, lineWidth: 1.4).mask(outline)
        }
        // The glasses' rims sit where the brows are; two lines there look like a smudge.
        DogPart(kind: .brows).stroke(Theme.bronze.opacity(0.8), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
            .offset(x: pose.faceX * 0.5)
            .opacity(state.accessory == .glasses ? 0 : 1)
    }

    // MARK: Face

    private var face: some View {
        ZStack {
            ForEach(Self.eyeXs, id: \.self) { x in
                // The eye behind the magnifier looks a little bigger (pip.css does the same).
                eye.scaleEffect(x > 42 && state.accessory == .magnifier ? 1.25 : 1)
                    .position(x: x + pose.faceX, y: Self.eyeY)
            }
            DogPart(kind: .nose).fill(Theme.ink).offset(x: pose.faceX * 0.6)
            Ellipse().fill(Theme.cream.opacity(0.75)).frame(width: 3.4, height: 1.4)
                .position(x: 40.6 + pose.faceX * 0.6, y: 49.7)
            if pose.mouth > 0.02 {
                // Open only to snap a treat. It sits below the edge the dog peeks over, so it shows when Eti hops.
                Ellipse().fill(Theme.ink)
                    .frame(width: 7 + 4 * pose.mouth, height: 8 * pose.mouth)
                    .position(x: Treat.mouth.x + pose.faceX * 0.6, y: Treat.mouth.y - 1 + 1.5 * pose.mouth)
            }
        }
    }

    @ViewBuilder private var eye: some View {
        switch eyes ?? (treat.munch > 0.5 ? DogEyes.smile : state.eyes) {
        case .smile:
            Path { path in
                path.move(to: CGPoint(x: 0, y: 4.4))
                path.addQuadCurve(to: CGPoint(x: 7.6, y: 4.4), control: CGPoint(x: 3.8, y: -1.4))
            }
            .stroke(Theme.ink, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: 7.6, height: 5)
        case .shut:
            Capsule().fill(Theme.ink).frame(width: 6.4, height: 1.8)
        case .open:
            let open = max(0.14, 1 - pose.lids)
            Capsule().fill(Theme.ink)
                .overlay(Circle().fill(.white).frame(width: 1.8, height: 1.8).offset(x: -0.9, y: -1.5)
                    .opacity(Double(1 - pose.lids)))
                .frame(width: 5.6, height: 7.2)
                .scaleEffect(x: 1, y: open)
        }
    }

    // MARK: Accessories

    /// At most one, in the same glass: a thin clear lens with a rim highlight. The eyes stay
    /// visible through it. It springs in (0.55 s, pip.css); under Reduce Motion it fades.
    private var accessory: some View {
        ZStack {
            if let accessory = state.accessory {
                Group {
                    switch accessory {
                    case .magnifier: magnifier
                    case .glasses: glasses
                    }
                }
                .offset(x: pose.faceX)
                .transition(still ? .opacity : .scale(scale: 0.3, anchor: UnitPoint(x: 0.64, y: 0.47)).combined(with: .opacity))
            }
        }
        .animation(still ? Theme.fade : Theme.peek, value: state.accessory)
    }

    private var magnifier: some View {
        ZStack {
            Capsule().fill(LinearGradient(colors: [Theme.cream, Theme.bronze], startPoint: .top, endPoint: .bottom))
                .overlay(Capsule().stroke(Theme.ink.opacity(0.7), lineWidth: 0.6))
                .frame(width: 3.4, height: 10)
                .rotationEffect(.degrees(-45))
                .position(x: 64.2, y: Self.eyeY + 10.2)
            lens(radius: 8.2).position(x: 54, y: Self.eyeY)
        }
    }

    private var glasses: some View {
        ZStack {
            Path { path in
                path.move(to: CGPoint(x: 37, y: Self.eyeY - 0.6))
                path.addQuadCurve(to: CGPoint(x: 47, y: Self.eyeY - 0.6), control: CGPoint(x: 42, y: Self.eyeY - 4))
                path.move(to: CGPoint(x: 23, y: Self.eyeY - 1))
                path.addLine(to: CGPoint(x: 16.5, y: Self.eyeY - 3.4))
                path.move(to: CGPoint(x: 61, y: Self.eyeY - 1))
                path.addLine(to: CGPoint(x: 67.5, y: Self.eyeY - 3.4))
            }
            .stroke(Theme.ink.opacity(0.8), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
            ForEach(Self.eyeXs, id: \.self) { x in
                lens(radius: 7).position(x: x, y: Self.eyeY)
            }
        }
    }

    private func lens(radius: CGFloat) -> some View {
        Circle()
            // Thin, so the eye behind it stays as dark as the other one.
            .fill(LinearGradient(colors: [.white.opacity(0.24), .white.opacity(0.03)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(Circle().stroke(Theme.ink.opacity(0.75), lineWidth: 1.6))
            .overlay(Circle().stroke(LinearGradient(colors: [Theme.cream, Theme.bronze], startPoint: .topLeading,
                                                    endPoint: .bottomTrailing), lineWidth: 0.8))
            .overlay(Circle().trim(from: 0.55, to: 0.7).stroke(.white.opacity(0.9),
                                                               style: StrokeStyle(lineWidth: 1.1, lineCap: .round)).padding(2.2))
            .frame(width: radius * 2, height: radius * 2)
    }
}
