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
    var routineFrame: CGRect = .zero
    /// The dog's box (before it is pushed down to the edge), for a click on its head.
    var dogFrame: CGRect = .zero
    var onSaveRoutine: () -> Void = {}
    /// Counts up for every treat (Treat.swift).
    var treats = 0
    /// A click on Eti's head while a finished routine is on the pill.
    var onReward: () -> Void = {}
    /// A finished routine is on the pill: Eti takes a treat. Never while something is offered or running.
    var canReward: Bool { pillOpen && dogUp && face?.dog == .done && dog == .done }

    var onAccept: () -> Void = {}
    var onWaveOff: () -> Void = {}
    var onUndo: () -> Void = {}
    /// A click on a row of the review card: leave this one out (the item's id).
    var onDropRow: (String) -> Void = { _ in }
    /// The talk chip: held down, let go, or let go beside it.
    var onTalk: (TalkEvent) -> Void = { _ in }
    /// The Done chip on the recording pill (Teach Eti).
    var onTeachDone: () -> Void = {}
    /// The click-to-talk mic on a Teach Eti pill: click to listen, click again to stop and save.
    var onTeachMic: () -> Void = {}
    /// The mouse holds the talk chip down. The panel keeps the mouse until it lets go, so the
    /// release is never lost when the pointer leaves the pill.
    var pressing = false

    /// The mic is on and the pill that says so is on screen: the dog listens.
    var dogListens: Bool { pillOpen && face?.voice?.listening == true }
    var voiceLevel: CGFloat { CGFloat(face?.voice?.level ?? 0) }
}

/// Sizes from the design files (Main.dc.html, Motion.dc.html). Colours and timing: Theme.
enum PillMetrics {
    /// Room for the dog, the widest pill and the tallest card (three items with their values, the why lines).
    static let panelSize = CGSize(width: 600, height: 488)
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
                        if let plan = face.plan {
                            PlanCardView(plan: plan, routine: face.routine, proposes: face.proposes, runs: face.runs,
                                         open: face.why != nil, solid: solid, strong: contrast == .increased,
                                         onDrop: face.canDropRows ? scene.onDropRow : nil)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { scene.cardFrame = $0 }
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                        } else if let routine = face.card {
                            // A routine with two or more items: what Eti will touch stays with the pill.
                            // The why lines open inside this card (for one item they bring the card).
                            RoutineCardView(routine: routine, why: face.why, proposes: face.proposes, runs: face.runs,
                                            changed: face.valuesChanged, answered: face.answered,
                                            solid: solid, strong: contrast == .increased,
                                            confidence: face.confidence, review: face.review,
                                            refinements: face.refinements,
                                            onDrop: face.canDropRows ? scene.onDropRow : nil)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { scene.cardFrame = $0 }
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                        } else if let why = face.why {
                            WhyCardView(card: why, solid: solid, strong: contrast == .increased)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { scene.cardFrame = $0 }
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                        }
                    }
                    if let face = scene.face, scene.pillOpen {
                        RoutinePrompt(face: face, scene: scene, solid: solid, strong: contrast == .increased)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { scene.routineFrame = $0 }
                            .onDisappear { scene.routineFrame = .zero }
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
        .animation(reduceMotion ? Theme.fade : Theme.grow, value: scene.face?.plan?.title)
        .animation(reduceMotion ? Theme.fade : Theme.grow, value: scene.face?.valuesChanged)
        .animation(reduceMotion ? Theme.fade : Theme.grow, value: scene.pillOpen)
    }

    // MARK: Dog

    private var dog: some View {
        dogFigure
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { scene.dogFrame = $0 }
    }

    /// A click on the head gives Eti a treat. It is its own target: it never reaches the pill or Undo.
    private func head(spin: CGFloat = 0, level: CGFloat = 0) -> some View {
        DogHead(state: scene.dog, awake: scene.dogUp, solid: solid, contrast: contrast == .increased, spin: spin,
                listening: scene.dogListens, level: level, treats: scene.treats)
            .contentShape(Rectangle())
            .onTapGesture { if scene.canReward { scene.onReward() } }
    }

    @ViewBuilder private var dogFigure: some View {
        if reduceMotion {
            // Reduce Motion: the dog fades in place. No slide, no overshoot, no nod, no jump.
            head()
                .offset(y: PillMetrics.dogRest)
                .opacity(scene.dogUp ? 1 : 0)
                .animation(Theme.fade, value: scene.dogUp)
        } else {
            // The flip goes into the dog's pose, not a view rotation: glass does not follow those.
            KeyframeAnimator(initialValue: Salto(), trigger: scene.saltos) { salto in
                head(spin: salto.turn, level: scene.voiceLevel)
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
        .modifier(TreatAction(scene: scene))
    }

    /// A new id fades the old label out and the new one in. While rows are counted ("Row 2 of 3")
    /// the label stays the same view, so only the number rolls and Stop does not flicker.
    /// It also stays the same view while the mic is on: the heard words come and go inside it,
    /// and the mic chip keeps the press that holds it. What Eti understood is a new line.
    private static func labelID(_ face: PillLook) -> String {
        if case .progress(_, _, true) = face.accessory { return "run" }
        var said = face.text
        if case .eti(let line) = face.line { said = line }
        return said + String(describing: face.accessory)
    }
}

/// VoiceOver's way to the treat, only while a finished routine is on the pill.
private struct TreatAction: ViewModifier {
    let scene: PillScene

    func body(content: Content) -> some View {
        if scene.canReward {
            content.accessibilityAction(named: "Give Eti a treat") { scene.onReward() }
        } else {
            content
        }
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
            // White on real Liquid Glass. No outline (Kai, 12 Dec): a tight shadow plus a wide soft one hold it on a white window.
            content
                .background {
                    shape.fill(Theme.paperWash)
                        .shadow(color: Theme.paperShadow, radius: 2, y: 1)
                        .shadow(color: Theme.paperShadow, radius: 14, y: 6)
                }
                .etiGlass(in: shape)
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
            if face.mic != .none {
                MicChip(mic: face.mic, scene: scene, strong: strong)
                    .padding(.trailing, -2)
                    .transition(.opacity)
            }
            if let teachVoice = face.teachVoice {
                TeachMicButton(voice: teachVoice, strong: strong, onClick: scene.onTeachMic)
                    .padding(.trailing, -2)
                    .transition(.opacity)
            }
            line
            if let chip = face.answerChip {
                Text(chip).font(Theme.small(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Theme.honey, in: Capsule())
            }
            // No visible "Demo" tag (Kai, 12 Dec): demo runs are named in the window and the pitch instead.
            if let teach = face.teach {
                // Teach Eti records: the apps in use and the Done chip instead of a key.
                TeachPillAccessory(teach: teach, strong: strong, onDone: scene.onTeachDone)
                    .transition(.opacity)
            } else {
            switch face.accessory {
            case .none:
                Color.clear.frame(width: 2, height: 1)
            case .key(let yes):
                if !face.answered {
                    // Once Eti understood a spoken answer, yes is no longer a question. The × stays.
                    Text(yes ? "\(PillKey.yes.label) yes" : PillKey.yes.label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .modifier(Chip(strong: strong))
                        .accessibilityHidden(true)
                }
                closeButton
                    .padding(.leading, -6)
            case .dismiss:
                closeButton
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
                        Text(face.confidence == nil ? "\(PillKey.waveOff.label) stop" : "Esc stop")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .modifier(Chip(strong: strong))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop")
                    .accessibilityHint(face.confidence == nil ? "\(PillKey.waveOff.spoken) stops. What is already done stays until you undo it." : "Escape stops the run")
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
            }   // if let teach
        }
        .padding(.leading, face.mic == .none && face.teachVoice == nil ? 9 + 9 : 9)
        .padding(.trailing, 8)
        .frame(height: PillMetrics.pillHeight)
        .animation(Theme.fade, value: face.mic == .none)
    }

    private var closeButton: some View {
        Button(action: scene.onWaveOff) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(ink.opacity(0.75))
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Send Eti away")
        .accessibilityHint(face.confidence == nil ? PillKey.waveOff.spoken : "Escape")
    }

    /// The pill's one line. Eti's words are bold ink. While the person speaks, their words stand
    /// in the same place, quiet and in quotes, with the newest word always in view; the line's
    /// width does not change, so the pill holds still while it listens.
    private var line: some View {
        var shown = face.text
        var heard: String?
        switch face.line {
        case .eti(let words): shown = words
        case .person(let words): heard = words
        }
        return Text(shown)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(ink)
            .lineLimit(1)
            .monospacedDigit()
            .contentTransition(reduceMotion ? .opacity : .numericText())
            .animation(reduceMotion ? Theme.fade : .snappy(duration: 0.35), value: shown)
            .frame(maxWidth: face.teach != nil ? 176 : (face.voice != nil ? 210 : (face.confidence != nil ? 280 : nil)),
                   alignment: .leading)
            .frame(minWidth: heard == nil ? nil : Self.heardMinWidth, alignment: .leading)
            .opacity(heard == nil ? 1 : 0)
            .overlay(alignment: .leading) {
                if let heard {
                    Text("“\(heard)”")
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.quietInk)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .transition(.opacity)
                        .accessibilityLabel("Heard so far: \(heard)")
                }
            }
            .animation(Theme.fade, value: heard == nil)
            .accessibilityAddTraits(face.clickAccepts ? .isButton : [])
            .accessibilityHint(face.clickAccepts ? "\(PillKey.yes.spoken) says yes." : "")
    }

    /// Room for three or four heard words, also when Eti's own line is very short ("Row 2 of 3").
    private static let heardMinWidth: CGFloat = 140
}

/// The microphone's one spot on the pill: a honey chip in front of the line, next to the dog's ear.
/// - Mic on: the mic sign and a live wave. The wave runs out bar by bar until listening ends.
///   A click stops listening at once.
/// - Mic off, talking possible: the mic sign and the talk key. Hold the chip or the key, speak,
///   let go. Letting go beside the chip throws the words away.
/// When there is no microphone the chip is not there at all.
struct MicChip: View {
    let mic: PillLook.Mic
    let scene: PillScene
    var strong: Bool

    /// When the mic came on, and for which end. With `endsAt` this gives how much of the listening
    /// time is left. A new end (listening went on longer) starts the wave's countdown again.
    @State private var window = Window(key: nil, started: Date())

    private struct Window: Equatable {
        var key: Date?
        var started: Date
    }

    /// nil while the mic is off; else the end of listening (far away when there is none).
    private var windowKey: Date? {
        guard case .live(_, let endsAt) = mic else { return nil }
        return endsAt ?? .distantFuture
    }

    /// The frame in which the mic comes on is drawn before `window` knows about it: it counts from now.
    private var started: Date { window.key == windowKey ? window.started : Date() }
    /// This press turned the mic on, and it stays on until the press ends.
    @State private var held = false
    /// This press began on the live wave: it turns the mic off.
    @State private var stopping = false
    @State private var inside = true
    @State private var size = CGSize.zero

    private var isLive: Bool {
        if case .live = mic { return true }
        return false
    }

    /// Held by the mouse, or by the talk key (then the mic is on with no end).
    private var pressed: Bool {
        if case .live(_, nil) = mic { return true }
        return held
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "mic.fill")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 18, height: 18)
                .overlay {
                    if isLive {
                        Circle().fill(Theme.ink).frame(width: 5, height: 5)
                            .offset(x: 8, y: -7)
                            .accessibilityHidden(true)
                    }
                }
            ZStack {
                switch mic {
                case .live(let level, let endsAt):
                    LevelWave(level: level, startedAt: started, endsAt: endsAt)
                        .animation(.linear(duration: 0.1), value: level)
                case .settling:
                    LevelWave(level: 0, startedAt: started, endsAt: nil, live: false)
                case .talk:
                    Text(PillKey.talkLabel).font(.system(size: 13, weight: .semibold))
                case .none:
                    EmptyView()
                }
            }
            .frame(minWidth: LevelWave.size.width)
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Theme.ink.opacity(pressed ? 0.12 : 0), in: Capsule())
        .modifier(Chip(strong: strong || pressed, edged: mic != .settling))
        .contentShape(Capsule())
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .gesture(press)
        .onChange(of: windowKey, initial: true) { _, key in
            if key != nil { window = Window(key: key, started: Date()) }
        }
        .onDisappear {
            guard held else { return }
            scene.pressing = false
            scene.onTalk(.cancel)
        }
        .animation(Theme.fade, value: mic == .talk)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken.label)
        .accessibilityHint(spoken.hint)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if isLive { scene.onTalk(.cancel) } }
    }

    /// Press and hold. The press starts at once (no click delay); where it ends decides.
    private var press: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                inside = CGRect(origin: .zero, size: size).insetBy(dx: -10, dy: -10).contains(value.location)
                guard !held, !stopping else { return }
                switch mic {
                case .talk:
                    held = true
                    scene.pressing = true
                    scene.onTalk(.press)
                case .live:
                    stopping = true
                case .settling, .none:
                    break
                }
            }
            .onEnded { _ in
                if held {
                    held = false
                    scene.pressing = false
                    scene.onTalk(inside ? .release : .cancel)
                } else if stopping {
                    stopping = false
                    if inside { scene.onTalk(.cancel) }
                }
            }
    }

    private var spoken: (label: String, hint: String) {
        switch mic {
        case .live(_, let endsAt):
            return ("Microphone is on", endsAt == nil ? "Speak to answer. Click to stop listening." : "Eti listens for a few seconds. Click to stop listening.")
        case .settling:
            return ("Microphone is off", "")
        case .talk, .none:
            return ("Microphone is off. Hold to talk", "Hold \(PillKey.talkLabel) or \(PillKey.speak.spoken), speak, and let go.")
        }
    }
}

/// Five small bars: how loud the voice is, and how long Eti still listens. The bars run out from
/// the right, one after the other, until the time is up; with no end (the talk key is held) all
/// five stay. Reduce Motion: the bars stand still in one fixed shape and only step out.
struct LevelWave: View, Animatable {
    /// 0 quiet ... 1 loud.
    var level: Double
    var startedAt: Date
    var endsAt: Date?
    /// false: the mic is off again; flat, quiet bars.
    var live = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let bars = 5
    static let barWidth: CGFloat = 2.5
    static let size = CGSize(width: barWidth * CGFloat(bars * 2 - 1), height: 16)
    private static let lowest: CGFloat = 3
    /// The middle bar is the tallest. Each bar sways at its own speed, so it reads as a voice, not a pump.
    private static let shape: [Double] = [0.5, 0.82, 1, 0.74, 0.46]
    private static let speed: [Double] = [7.1, 9.4, 8.2, 10.3, 6.5]
    /// Reduce Motion: one fixed shape that says "sound".
    private static let fixed: [CGFloat] = [6, 11, 14, 9, 5]

    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    var body: some View {
        Group {
            if !live {
                bars(at: startedAt, moving: false)
            } else if reduceMotion {
                TimelineView(.periodic(from: startedAt, by: 1)) { bars(at: $0.date, moving: false) }
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { bars(at: $0.date, moving: true) }
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .accessibilityHidden(true)
    }

    private func bars(at now: Date, moving: Bool) -> some View {
        let t = now.timeIntervalSince(startedAt)
        let left = timeLeft(at: now)
        let loud = min(1, 1.3 * pow(min(1, max(0, level)), 0.6))   // a normal voice fills most of the height
        return Canvas { context, size in
            for index in 0..<Self.bars {
                var height = Self.lowest
                if live, moving {
                    let sway = 0.68 + 0.32 * sin(t * Self.speed[index] + Double(index) * 1.7)
                    height += (size.height - Self.lowest) * CGFloat(loud * Self.shape[index] * sway)
                } else if live {
                    height = Self.fixed[index]
                }
                let x = CGFloat(index) * Self.barWidth * 2
                let bar = CGRect(x: x, y: (size.height - height) / 2, width: Self.barWidth, height: height)
                // Bar 0 is the last one to go. A bar that has run out stays as a quiet mark.
                let alive = live ? min(1, max(0, left * Double(Self.bars) - Double(index))) : 0
                context.opacity = 0.26 + 0.74 * alive
                context.fill(Path(roundedRect: bar, cornerRadius: Self.barWidth / 2), with: .color(Theme.ink))
            }
        }
    }

    /// 1: the whole listening time is left ... 0: it is over. Always 1 when there is no end.
    private func timeLeft(at now: Date) -> Double {
        guard let endsAt else { return 1 }
        let whole = endsAt.timeIntervalSince(startedAt)
        guard whole > 0 else { return 0 }
        return min(1, max(0, endsAt.timeIntervalSince(now) / whole))
    }
}

/// Honey on the white pill: the key caps, Stop, Undo and the Demo tag. Ink on honey is 9:1.
/// `edged`: a bronze outline, for what can be pressed (honey alone is too close to white to show a shape).
struct Chip: ViewModifier {
    var strong: Bool
    var edged = true

    func body(content: Content) -> some View {
        content.background(Theme.honey, in: Capsule())
            .overlay(Capsule().stroke(Theme.ink, lineWidth: 1).opacity(strong ? 1 : 0))   // outline only for Increase Contrast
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
