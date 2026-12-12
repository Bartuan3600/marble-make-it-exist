import AppKit
import SwiftUI

/// A treat for Eti after a finished routine: the person clicks Eti's head or presses the yes key
/// while the result is on the pill. A small bone arcs in from above, Eti hops and snaps it, chews
/// with happy eyes and a wag, and a heart rises. About 1.2 s. It is only a picture: nothing is
/// approved, saved or undone by it.
enum Treat {
    /// The whole motion, from the throw until Eti is back in place.
    static let seconds: CGFloat = 1.25
    /// The moment the bone is in Eti's mouth.
    static let caught: CGFloat = 0.42
    /// The mouth in the dog's 84 x 84 box. It is below the edge Eti peeks over, hence the hop.
    static let mouth = CGPoint(x: 42, y: 62)
    /// Where the bone comes from, and the point that bends its way into an arc. Above the dog,
    /// left of the pill and its cards.
    static let start = CGPoint(x: 66, y: -58)
    static let bend = CGPoint(x: 26, y: -66)
    static let boneSize = CGSize(width: 26, height: 10)

    /// Eti watches the bone with open eyes, and shuts them happily (^ ^) once it has it.
    static func eyes(_ t: CGFloat) -> DogEyes { t < caught ? .open : .smile }

    /// Words that mean a treat when Eti hears them while a result is on the pill.
    static func isPraise(_ text: String) -> Bool {
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        guard !words.isEmpty, words.count <= 4 else { return false }
        let said = words.joined(separator: " ")
        return ["good boy", "good job", "good dog", "good girl", "well done", "thanks", "thank you"]
            .contains { said.hasPrefix($0) }
    }
}

/// A dog bone: a shaft with two round knobs at each end.
struct BoneShape: Shape {
    func path(in rect: CGRect) -> Path {
        let knob = rect.height * 0.3
        let shaft = CGRect(x: rect.minX + knob, y: rect.midY - rect.height * 0.19,
                           width: rect.width - knob * 2, height: rect.height * 0.38)
        var path = Path(roundedRect: shaft, cornerRadius: shaft.height / 2)
        for x in [rect.minX + knob, rect.maxX - knob] {
            for y in [rect.minY + knob, rect.maxY - knob] {
                path = path.union(Path(ellipseIn: CGRect(x: x - knob, y: y - knob, width: knob * 2, height: knob * 2)))
            }
        }
        return path
    }
}

struct HeartShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * w, y: rect.minY + y * h) }
        var path = Path()
        path.move(to: p(0.5, 0.26))
        path.addCurve(to: p(0, 0.3), control1: p(0.4, -0.02), control2: p(0, 0))
        path.addCurve(to: p(0.5, 1), control1: p(0, 0.6), control2: p(0.3, 0.8))
        path.addCurve(to: p(1, 0.3), control1: p(0.7, 0.8), control2: p(1, 0.6))
        path.addCurve(to: p(0.5, 0.26), control1: p(1, 0), control2: p(0.6, -0.02))
        path.closeSubpath()
        return path
    }
}

/// A four-pointed sparkle.
struct SparkleShape: Shape {
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.move(to: CGPoint(x: c.x, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: c.y), control: c)
        path.addQuadCurve(to: CGPoint(x: c.x, y: rect.maxY), control: c)
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: c.y), control: c)
        path.addQuadCurve(to: CGPoint(x: c.x, y: rect.minY), control: c)
        path.closeSubpath()
        return path
    }
}

/// The bone in Eti's colours: cream with an ink edge, so it reads over a dark and a light desktop.
struct Bone: View {
    var body: some View {
        BoneShape().fill(Theme.cream)
            .overlay(BoneShape().fill(LinearGradient(colors: [.clear, Theme.honey.opacity(0.55)],
                                                     startPoint: .top, endPoint: .bottom)))
            .overlay(BoneShape().stroke(Theme.ink, lineWidth: 1.1))
            .frame(width: Treat.boneSize.width, height: Treat.boneSize.height)
            .shadow(color: Theme.shadow, radius: 2, y: 1)
    }
}

struct TreatHeart: View {
    var body: some View {
        HeartShape().fill(Theme.honey)
            .overlay(HeartShape().stroke(Theme.ink, lineWidth: 1.1))
            .frame(width: 10, height: 9)
    }
}

/// One frame of the treat, `t` seconds after the throw, drawn over the dog's 84 x 84 box.
/// `pose` is the head's pose in the same frame: the bone lands in the mouth and stays in it.
struct TreatInFlight: View {
    var t: CGFloat
    var pose: DogPose

    var body: some View {
        let mouth = pose.placed(CGPoint(x: Treat.mouth.x + pose.faceX * 0.3, y: Treat.mouth.y))
        let flying = t < Treat.caught
        // The bone falls faster toward the end, like something thrown.
        let way = flying ? pow(max(0, t / Treat.caught), 1.3) : 1
        let at = Self.arc(Treat.start, Treat.bend, mouth, way)
        let size = flying ? 0.8 + 0.2 * way : DogPose.key(t, [(Treat.caught, 1.12), (0.52, 1), (0.98, 1), (1.14, 0.4)])
        let shown = flying ? min(1, t / 0.07) : DogPose.key(t, [(0.98, 1), (1.14, 0)])
        let rise = max(0, (t - 0.5) / (Treat.seconds - 0.5))
        return ZStack {
            Bone()
                .scaleEffect(size)
                .rotationEffect(.degrees(pose.tilt - 160 * (1 - way)))
                .opacity(shown)
                .position(at)
            if t >= 0.5 {
                TreatHeart()
                    .scaleEffect(DogPose.key(t, [(0.5, 0), (0.62, 1.15), (0.72, 1)]))
                    .opacity(DogPose.key(t, [(1, 1), (Treat.seconds, 0)]))
                    .position(x: 42, y: 2 - 12 * rise)
            }
            if t >= 0.44, t < 0.96 {
                SparkleShape().fill(Theme.honey)
                    .overlay(SparkleShape().stroke(Theme.ink, lineWidth: 0.8))
                    .frame(width: 8, height: 8)
                    .scaleEffect(DogPose.key(t, [(0.44, 0), (0.6, 1), (0.96, 0)]))
                    .rotationEffect(.degrees(40.0 * (Double(t) - 0.44) / 0.52))
                    .position(x: 4, y: -4)
            }
        }
        .frame(width: DogPart.box, height: DogPart.box)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// A point on the curve from `a` to `b` that bends toward `bend`. `k`: 0 at `a` ... 1 at `b`.
    private static func arc(_ a: CGPoint, _ bend: CGPoint, _ b: CGPoint, _ k: CGFloat) -> CGPoint {
        let u = 1 - k
        return CGPoint(x: u * u * a.x + 2 * u * k * bend.x + k * k * b.x,
                       y: u * u * a.y + 2 * u * k * bend.y + k * k * b.y)
    }
}

/// Reduce Motion: nothing flies and Eti does not hop. The bone and a heart fade in above the
/// happy face and fade out again.
struct TreatStill: View {
    var body: some View {
        ZStack {
            Bone().scaleEffect(0.85).position(x: 42, y: 11)
            TreatHeart().position(x: 42, y: -2)
        }
        .frame(width: DogPart.box, height: DogPart.box)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension Treat {
    /// `Pip --write-treat <folder>`: draws the treat's frames side by side into treat.png, for a
    /// look without starting the app (no window, no watcher). The last frame is the Reduce Motion one.
    @MainActor
    static func writeFrames(to folder: URL) -> Bool {
        let times: [CGFloat] = [0.06, 0.2, 0.34, 0.42, 0.56, 0.7, 0.9, 1.08, 1.2]
        func frame<Over: View>(_ pose: DogPose, eyes: DogEyes?, _ over: Over) -> some View {
            ZStack(alignment: .bottom) {
                LinearGradient(colors: [Color(white: 0.25), Color(white: 0.92)], startPoint: .leading, endPoint: .trailing)
                DogFigure(state: .done, pose: pose, solid: true, contrast: false, still: false, eyes: eyes)
                    .overlay { over }
                    .offset(y: PillMetrics.dogRest)   // the chin is below the screen's edge, as on the pill
            }
            .frame(width: 120, height: 170)
            .clipped()
        }
        let strip = HStack(spacing: 2) {
            ForEach(times, id: \.self) { t in
                let pose = DogPose.live(.done, 3).treated(t)
                frame(pose, eyes: eyes(t), TreatInFlight(t: t, pose: pose))
            }
            frame(DogPose.still(.done), eyes: nil, TreatStill())
        }
        let renderer = ImageRenderer(content: strip)
        renderer.scale = 3
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: folder.appendingPathComponent("treat.png"))) != nil
    }
}
