import SwiftUI

// The treat reward: when Eti is told yes, the honey yes button (an open-top bucket while the pointer is
// over it) kicks a honey bone along a parabola to Eti's mouth. Eti jumps, catches it and munches.
// Idle, the button is the plain honey chip: no bucket, no bone. Reduce Motion: no flight, no jump,
// only a quiet happy face. Mock-up: eti-treat-mockups/04-pill-to-bucket-morph-v2.png.
//
// Pieces: TreatStage (state, one per PillScene) - TreatBeat (the timeline as a pure function of time) -
// TreatKeyChip (the yes button) - TreatFlightLayer (bone, crumbs, kicked bucket) - TreatDogReaction
// (Eti's jump) - TreatFaceLayer (mouth, blush, sparkles; drawn by DogFigure).

/// Warm biscuit tones that sit next to Theme's honey, bronze, ink and cream. Nothing cool.
enum Biscuit {
    static let glow = rgb(0xFBE6A2)
    static let caramel = rgb(0xD8A84E)
    static let toast = rgb(0xC28C2C)
    static let crust = rgb(0x8A5E1B)
    static let cocoa = rgb(0x6B4712)
    static let shine = rgb(0xFFF6D1)

    private static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

// MARK: Timeline

/// Everything that moves during one treat, as a function of the seconds since the kick (about 0.8 s).
struct TreatBeat: Equatable {
    /// scaleY of the kicked bucket (1 at rest, 0.90 at the kick).
    var squish: CGFloat = 1
    /// How much of the kicked bucket is still drawn (it fades while the pill changes its words).
    var ghost: CGFloat = 0
    /// 0 ... 1 along the parabola.
    var flight: CGFloat = 0
    /// Opacity of the bone in the air, and its size (it shrinks as Eti takes it).
    var bone: CGFloat = 0
    var boneScale: CGFloat = 1
    /// Eti's lift in points (negative: up).
    var jump: CGFloat = 0
    /// The open-mouth catch pose, 0 ... 1.
    var catching: CGFloat = 0
    /// Closed smiling eyes and a warm blush, 0 ... 1.
    var munch: CGFloat = 0
    /// Progress of the little sparkles and crumbs, 0 = none.
    var sparkle: CGFloat = 0

    static let rest = TreatBeat()
    /// The treat is over after this long (the calm version for Reduce Motion is the longest).
    static let total: Double = 1.1
    /// Seconds from the kick to the bone's landing in Eti's mouth.
    static let landing: Double = 0.47

    private static func ramp(_ t: Double, _ a: Double, _ b: Double) -> CGFloat {
        let k = min(1, max(0, (t - a) / (b - a)))
        return CGFloat(k * k * (3 - 2 * k))
    }

    /// The motion version: kick, flight (0.05 ... 0.47 s), jump and catch (0.30 ... 0.50 s), munch (to 0.80 s).
    static func at(_ t: Double) -> TreatBeat {
        guard t < 0.8 else { return .rest }
        var beat = TreatBeat()
        beat.squish = 1 - 0.10 * ramp(t, 0, 0.07) + 0.10 * ramp(t, 0.07, 0.24)
        beat.ghost = 1 - ramp(t, 0.10, 0.28)
        beat.flight = CGFloat(min(1, max(0, (t - 0.05) / (landing - 0.05))))
        beat.bone = t < 0.05 ? 0 : 1 - ramp(t, 0.45, 0.50)
        beat.boneScale = 1 - 0.55 * ramp(t, 0.44, 0.49)
        beat.jump = -10 * ramp(t, 0.30, 0.40) + 10 * ramp(t, 0.50, 0.66)
        beat.catching = ramp(t, 0.32, 0.40) * (1 - ramp(t, 0.48, 0.53))
        beat.munch = ramp(t, 0.47, 0.54) * (1 - ramp(t, 0.72, 0.80))
        beat.sparkle = t < 0.48 ? 0 : CGFloat(min(1, (t - 0.48) / 0.32))
        return beat
    }

    /// Reduce Motion: no flight and no jump; Eti just smiles for a moment.
    static func calm(_ t: Double) -> TreatBeat {
        guard t < total else { return .rest }
        var beat = TreatBeat()
        beat.munch = ramp(t, 0, 0.12) * (1 - ramp(t, 0.9, 1.1))
        return beat
    }
}

private struct TreatBeatKey: EnvironmentKey {
    static let defaultValue = TreatBeat.rest
}

extension EnvironmentValues {
    /// What the treat does to Eti right now. DogFigure reads it; everywhere else it stays at rest.
    var treatBeat: TreatBeat {
        get { self[TreatBeatKey.self] }
        set { self[TreatBeatKey.self] = newValue }
    }
}

// MARK: State

/// One per PillScene. Holds where the yes button is, whether the pointer is on it, and the running treat.
@MainActor
@Observable
final class TreatStage {
    /// The kick that is running (nil: none yet).
    var start: Date?
    var live = false
    /// The bucket was open when the kick came (so the kicked bucket is drawn for a moment).
    var fromBucket = false
    /// The yes button in the pill stage's coordinates, and its words. Empty while there is no such button.
    var chipFrame: CGRect = .zero
    var chipLabel = ""
    var chipHover = false
    @ObservationIgnored private var run = 0

    /// Eti was told yes. Starts one treat; a second yes in the middle starts it again.
    func give() {
        start = Date()
        live = true
        fromBucket = chipHover
        run += 1
        let mine = run
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(TreatBeat.total + 0.1))
            guard let self, self.run == mine else { return }
            self.live = false
            self.chipFrame = .zero
            self.chipHover = false
        }
    }

    /// The pill went away: forget the button.
    func reset() {
        chipFrame = .zero
        chipHover = false
    }

    func beat(at date: Date, reduceMotion: Bool) -> TreatBeat {
        guard live, let start else { return .rest }
        let t = max(0, date.timeIntervalSince(start))
        return reduceMotion ? TreatBeat.calm(t) : TreatBeat.at(t)
    }
}

enum TreatMetrics {
    /// The name of the pill panel's coordinate space.
    static let stage = "pillStage"
    /// Eti's mouth when the head is at the top of its jump, in the stage (the dog box is 84 x 84).
    static var mouth: CGPoint {
        CGPoint(x: PillMetrics.dogLeft + 42,
                y: PillMetrics.panelSize.height - PillMetrics.dogSize + PillMetrics.dogRest + 56 - 10)
    }
}

/// A quadratic Bezier from the yes button to Eti. The control point sits half way across and well above both,
/// so x runs evenly with time and y bends: a parabola.
struct TreatArc {
    var start: CGPoint
    var control: CGPoint
    var end: CGPoint

    init(from: CGPoint, to: CGPoint, lift: CGFloat = 125) {
        start = from
        end = to
        control = CGPoint(x: (from.x + to.x) / 2, y: min(from.y, to.y) - lift)
    }

    func point(_ t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
                       y: u * u * start.y + 2 * u * t * control.y + t * t * end.y)
    }
}

// MARK: Shapes

/// The classic honey bone: a bar with two knobs at each end, drawn in a 100 x 100 box.
struct HoneyBoneShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 100
        let fit = CGAffineTransform(translationX: rect.midX - 50 * s, y: rect.midY - 50 * s).scaledBy(x: s, y: s)
        var bone = Path(roundedRect: CGRect(x: 24, y: 41, width: 52, height: 18), cornerRadius: 8, style: .continuous)
        let knobs: [CGPoint] = [CGPoint(x: 22, y: 38), CGPoint(x: 22, y: 62), CGPoint(x: 78, y: 38), CGPoint(x: 78, y: 62)]
        for knob in knobs {
            bone = bone.union(Path(ellipseIn: CGRect(x: knob.x - 11.5, y: knob.y - 11.5, width: 23, height: 23)))
        }
        return bone.applying(fit)
    }
}

/// The light streak along the bone's bar and its two knob glints.
struct HoneyBoneShine: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 100
        let fit = CGAffineTransform(translationX: rect.midX - 50 * s, y: rect.midY - 50 * s).scaledBy(x: s, y: s)
        var shine = Path()
        shine.move(to: CGPoint(x: 31, y: 44.5))
        shine.addLine(to: CGPoint(x: 69, y: 44.5))
        shine.move(to: CGPoint(x: 14.5, y: 35))
        shine.addQuadCurve(to: CGPoint(x: 22, y: 28.8), control: CGPoint(x: 16, y: 29.5))
        shine.move(to: CGPoint(x: 73, y: 33))
        shine.addQuadCurve(to: CGPoint(x: 80, y: 29.2), control: CGPoint(x: 75, y: 29.5))
        return shine.applying(fit)
    }
}

/// A honey bone, drawn square. Cocoa outline, honey gradient, a light streak.
struct HoneyBone: View {
    var size: CGFloat

    var body: some View {
        ZStack {
            HoneyBoneShape().stroke(Biscuit.crust, style: StrokeStyle(lineWidth: size * 0.05, lineJoin: .round))
            HoneyBoneShape().fill(LinearGradient(colors: [Biscuit.glow, Theme.honey, Biscuit.caramel],
                                                 startPoint: .top, endPoint: .bottom))
            HoneyBoneShine().stroke(Biscuit.shine.opacity(0.85), style: StrokeStyle(lineWidth: size * 0.024, lineCap: .round))
        }
        .frame(width: size, height: size)
    }
}

/// A four-pointed sparkle.
struct TreatSparkle: Shape {
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) / 2
        let k = r / 6
        var star = Path()
        star.move(to: CGPoint(x: c.x, y: c.y - r))
        star.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + k, y: c.y - k))
        star.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x + k, y: c.y + k))
        star.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - k, y: c.y + k))
        star.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x - k, y: c.y - k))
        star.closeSubpath()
        return star
    }
}

/// The body of the yes button. open 0: the capsule the chip always was. open 1: a bucket with a slightly flared
/// open top (wider than the chip), a narrower foot and soft bottom corners.
struct BucketBodyShape: Shape {
    var open: CGFloat
    var animatableData: CGFloat {
        get { open }
        set { open = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let p = min(1, max(0, open))
        let flare = 3 * p
        let foot = 4.5 * p
        let half = rect.height / 2
        let topRadius = half * (1 - p) + 2.5 * p
        let footRadius = half * (1 - p) + 6 * p
        let tl = CGPoint(x: rect.minX - flare, y: rect.minY)
        let tr = CGPoint(x: rect.maxX + flare, y: rect.minY)
        let br = CGPoint(x: rect.maxX - foot, y: rect.maxY)
        let bl = CGPoint(x: rect.minX + foot, y: rect.maxY)
        var body = Path()
        body.move(to: CGPoint(x: rect.midX, y: rect.minY))
        body.addArc(tangent1End: tr, tangent2End: br, radius: topRadius)
        body.addArc(tangent1End: br, tangent2End: bl, radius: footRadius)
        body.addArc(tangent1End: bl, tangent2End: tl, radius: footRadius)
        body.addArc(tangent1End: tl, tangent2End: tr, radius: topRadius)
        body.closeSubpath()
        return body
    }
}

/// What sits behind the yes words. open 0 draws only the honey capsule (the same look as the chip before).
/// open 1 adds the bucket: bronze rim, warm mouth shadow, a honey-to-caramel body and two bone tips peeking out.
/// No lid and no handle.
struct TreatBucketBackdrop: View {
    var open: CGFloat

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack {
                bone(size: 22, tilt: -20).position(x: w * 0.34, y: 1.5).offset(y: (1 - open) * 6).opacity(Double(open))
                bone(size: 22, tilt: 24).position(x: w * 0.66, y: -0.5).offset(y: (1 - open) * 6).opacity(Double(open))
                BucketBodyShape(open: open).fill(Theme.honey)
                BucketBodyShape(open: open)
                    .fill(LinearGradient(stops: [.init(color: Biscuit.glow, location: 0),
                                                 .init(color: Theme.honey, location: 0.3),
                                                 .init(color: Biscuit.caramel, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                    .opacity(Double(open))
                BucketBodyShape(open: open).stroke(Biscuit.cocoa, lineWidth: 1).opacity(Double(open))
                Ellipse().fill(Biscuit.crust.opacity(0.55)).frame(width: w * 0.86, height: 6)
                    .position(x: w / 2, y: 2.5).opacity(Double(open))
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Theme.bronze)
                    .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).stroke(Biscuit.cocoa, lineWidth: 0.8))
                    .overlay(alignment: .top) {
                        Capsule().fill(Biscuit.shine.opacity(0.6)).frame(height: 1.2).padding(.horizontal, 4).padding(.top, 1)
                    }
                    .frame(width: w + 8, height: 5.5)
                    .position(x: w / 2, y: 1.2)
                    .opacity(Double(open))
            }
        }
    }

    private func bone(size: CGFloat, tilt: Double) -> some View {
        HoneyBone(size: size).rotationEffect(.degrees(tilt))
    }
}

// MARK: The yes button

/// The yes key on the pill. Idle: the honey chip as before. Pointer over it: it opens into the Leckerli bucket.
/// A ghost is the same button, open and squashed, drawn in the flight layer for the moment of the kick.
struct TreatKeyChip: View {
    let label: String
    var strong: Bool
    let treat: TreatStage
    var ghost = false
    var kick: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    private var open: CGFloat { ghost || hovering ? 1 : 0 }

    var body: some View {
        Text(label)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.ink)
            .offset(y: 1.5 * open)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background { TreatBucketBackdrop(open: open) }
            .overlay(Capsule().stroke(Theme.ink, lineWidth: 1).opacity(strong ? 1 : 0))   // Increase Contrast, as Chip does
            .scaleEffect(x: 1, y: kick, anchor: .bottom)
            .animation(reduceMotion ? Theme.fade : .spring(response: 0.3, dampingFraction: 0.78), value: open)
            .onHover { inside in
                guard !ghost else { return }
                hovering = inside
                treat.chipHover = inside
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TreatMetrics.stage)) } action: { frame in
                if !ghost { treat.chipFrame = frame }
            }
            .onChange(of: label, initial: true) { _, words in
                if !ghost { treat.chipLabel = words }
            }
    }
}

// MARK: Flight

/// Drawn over the whole pill stage (in its coordinates): the kicked bucket, the bone on its parabola, its crumbs.
struct TreatFlightLayer: View {
    let treat: TreatStage
    var reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(paused: !treat.live)) { timeline in
            ZStack(alignment: .topLeading) {
                if !reduceMotion, treat.live, treat.chipFrame != .zero, let start = treat.start {
                    flight(TreatBeat.at(max(0, timeline.date.timeIntervalSince(start))), chip: treat.chipFrame)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func flight(_ beat: TreatBeat, chip: CGRect) -> some View {
        let from = CGPoint(x: chip.minX + chip.width * 0.64, y: chip.minY - 1)
        let arc = TreatArc(from: from, to: TreatMetrics.mouth)
        if treat.fromBucket, beat.ghost > 0.01 {
            TreatKeyChip(label: treat.chipLabel, strong: false, treat: treat, ghost: true, kick: beat.squish)
                .fixedSize()
                .opacity(Double(beat.ghost))
                .position(x: chip.midX, y: chip.midY)
        }
        ForEach(0..<3, id: \.self) { index in
            let lag = CGFloat(index + 1) * 0.085
            let u = beat.flight - lag
            if u > 0, beat.bone > 0.05 {
                let spot = arc.point(u)
                Circle()
                    .fill(index == 1 ? Biscuit.toast : Theme.honey)
                    .frame(width: 3.6 - CGFloat(index) * 0.7, height: 3.6 - CGFloat(index) * 0.7)
                    .offset(x: CGFloat(index - 1) * 2.5, y: CGFloat(index + 1) * 3 * (beat.flight - u) * 4)
                    .position(x: spot.x, y: spot.y)
                    .opacity(0.9 - Double(index) * 0.2)
            }
        }
        if beat.bone > 0.01 {
            let spot = arc.point(beat.flight)
            HoneyBone(size: 30)
                .shadow(color: Theme.shadow, radius: 2, y: 1)
                .rotationEffect(.degrees(24 - 59 * Double(beat.flight)))
                .scaleEffect(beat.boneScale)
                .opacity(Double(beat.bone))
                .position(x: spot.x, y: spot.y)
        }
    }
}

// MARK: Eti

/// Eti's jump, and the beat for DogFigure (open mouth, happy eyes, sparkles). Reduce Motion: no jump.
struct TreatDogReaction: ViewModifier {
    let treat: TreatStage
    var reduceMotion: Bool

    func body(content: Content) -> some View {
        TimelineView(.animation(paused: !treat.live)) { timeline in
            let beat = treat.beat(at: timeline.date, reduceMotion: reduceMotion)
            content
                .offset(y: reduceMotion ? 0 : beat.jump)
                .environment(\.treatBeat, beat)
        }
    }
}

/// On the dog's 84 x 84 face: the open mouth of the catch, a warm blush, sparkles and a few crumbs.
struct TreatFaceLayer: View {
    var beat: TreatBeat
    var faceX: CGFloat

    private static let sparks: [(x: CGFloat, y: CGFloat, size: CGFloat, delay: CGFloat)] = [
        (16, 24, 9, 0), (69, 19, 11, 0.12), (45, 11, 8, 0.24),
    ]
    private static let crumbs: [CGFloat] = [37, 42, 47]

    var body: some View {
        ZStack {
            if beat.catching > 0.01 {
                Ellipse().fill(Theme.ink)
                    .frame(width: 10, height: 2 + 7 * beat.catching)
                    .overlay(alignment: .bottom) {
                        Ellipse().fill(Biscuit.toast).frame(width: 6, height: 3 * beat.catching).offset(y: -0.5)
                    }
                    .position(x: 42 + faceX * 0.6, y: 59.5)
            }
            if beat.munch > 0.01 {
                ForEach([22, 62] as [CGFloat], id: \.self) { x in
                    Ellipse().fill(Biscuit.toast.opacity(0.4 * Double(beat.munch)))
                        .frame(width: 9, height: 5)
                        .blur(radius: 1.2)
                        .position(x: x + faceX, y: 50)
                }
            }
            if beat.sparkle > 0.01 {
                ForEach(0..<Self.sparks.count, id: \.self) { index in
                    let spark = Self.sparks[index]
                    let local = min(1, max(0, (beat.sparkle - spark.delay) / (1 - spark.delay)))
                    TreatSparkle()
                        .fill(Theme.cream)
                        .overlay(TreatSparkle().stroke(Biscuit.toast, lineWidth: 0.7))
                        .frame(width: spark.size, height: spark.size)
                        .scaleEffect(CGFloat(sin(Double(local) * Double.pi)))
                        .position(x: spark.x, y: spark.y - 6 * local)
                }
                ForEach(0..<Self.crumbs.count, id: \.self) { index in
                    Circle().fill(index == 1 ? Theme.honey : Biscuit.toast)
                        .frame(width: 2.4, height: 2.4)
                        .position(x: Self.crumbs[index] + faceX * 0.6, y: 60 + 12 * beat.sparkle)
                        .opacity(Double(1 - beat.sparkle))
                }
            }
        }
        .frame(width: DogPart.box, height: DogPart.box)
        .allowsHitTesting(false)
    }
}
