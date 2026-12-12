import AppKit
import PipCore
import SwiftUI

/// A borderless panel that never becomes key or main: the person's app keeps the keyboard.
final class PillPanel: NSPanel {
    init() {
        super.init(contentRect: CGRect(origin: .zero, size: PillMetrics.panelSize),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        level = .statusBar                       // set after isFloatingPanel, which resets the level; above windows and the Dock
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true                // click-through; opened only over the pill (see PillController)
        animationBehavior = .none
        isExcludedFromWindowsMenu = true
        setAccessibilityTitle("Eti")
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A click on the pill must work at once, although the panel is never the key window.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Shows and hides the pill panel, places it, and keeps it click-through outside the pill.
@MainActor
final class PillController {
    let scene = PillScene()
    private let panel = PillPanel()
    private var mouseTimer: Timer?
    private var showing = false
    private var generation = 0
    private var lastHover = false
    var onHover: (Bool) -> Void = { _ in }
    /// Until when the last treat plays. The pill does not leave in the middle of it.
    private var treatEnds = Date.distantPast
    private var leavesAfterTreat = false
    /// Counts the results shown, so an older "step back" timer does nothing.
    private var restRun = 0
    private var lastInside = Date.distantPast
    /// How long a result's item card stays before it steps back, and the grace when the pointer leaves.
    static let cardRestSeconds = 1.5
    static let hoverGrace = 0.4
    /// "Save as …?" waits this long for an answer. Then it is a Not now: the rows stay, nothing is
    /// saved, and the question no longer holds the keys. The pointer on the pill pauses it; a name
    /// being said starts it again.
    static let saveSeconds = 10.0
    private var saveAsked: String?
    /// The result stands alone this long before the pill asks to save it.
    static let saveQuestionWait = 2.5
    private var saveRun = 0
    /// Heard words leave this long after the last word (or after what Eti made of them came).
    static let heardSeconds = 1.5
    private var heardKey: String?
    private var heardRun = 0
    private var saveLeft = saveSeconds
    private var saveTick = Date()

    init() {
        let host = FirstClickHostingView(rootView: PillRootView(scene: scene))
        host.frame = CGRect(origin: .zero, size: PillMetrics.panelSize)
        panel.contentView = host
    }

    /// Draw this look (nil: nothing on screen). `nod`: the dog nods once (on yes).
    func show(_ face: PillLook?, nod: Bool) {
        if let face {
            leavesAfterTreat = false
            if face.dismissable != (scene.face?.dismissable ?? false) {
                // A result just came (or went): its item card stays a moment, then only the pill is left.
                restRun += 1
                scene.resultRested = false
                if face.dismissable {
                    let run = restRun
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.cardRestSeconds) { [weak self] in
                        guard let self, run == self.restRun, self.scene.face?.dismissable == true else { return }
                        self.scene.resultRested = true
                    }
                }
            }
            if (face.saveRoutineName != nil) != (scene.face?.saveRoutineName != nil) {
                // A run with something to save just finished (or the question was answered). The
                // result stands alone first; then the same pill asks. One question at a time.
                saveRun += 1
                scene.saveQuestionDue = false
                if face.saveRoutineName != nil {
                    let run = saveRun
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.saveQuestionWait) { [weak self] in
                        guard let self, run == self.saveRun, self.scene.face?.saveRoutineName != nil else { return }
                        self.scene.saveQuestionDue = true
                    }
                }
            }
            var said: String?
            if case .heard(let words, let understood) = face.prompt { said = words + "\n" + (understood ?? "") }
            if said != heardKey {
                heardKey = said
                heardRun += 1
                scene.heardFaded = false
                if said != nil {
                    let run = heardRun
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.heardSeconds) { [weak self] in
                        guard let self, run == self.heardRun else { return }
                        self.scene.heardFaded = true
                    }
                }
            }
            scene.face = face
            scene.dog = face.dog
            if nod { scene.nods += 1 }
            guard !showing else { return }
            showing = true
            let run = bringUp()
            // Dog first, then the pill grows out of it (Motion.dc.html).
            after(0.22, run) { [self] in scene.pillOpen = true }
        } else {
            guard showing else { return }
            let wait = treatEnds.timeIntervalSinceNow
            if wait > 0 {
                // Eti is still chewing: leave as usual right after.
                guard !leavesAfterTreat else { return }
                leavesAfterTreat = true
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                    guard let self, self.leavesAfterTreat else { return }
                    self.leavesAfterTreat = false
                    self.show(nil, nod: false)
                }
                return
            }
            leavesAfterTreat = false
            showing = false
            generation += 1
            scene.pillOpen = false               // the pill shrinks back, then the dog sinks
            scene.dog = .leaving
            after(0.25, generation) { [self] in scene.dogUp = false }
            after(0.85, generation) { [self] in takeDown() }
        }
    }

    /// The person throws Eti a treat while a finished routine is on the pill. Only the dog moves.
    /// false: there is no finished routine on the pill, or Eti is still chewing the last one.
    @discardableResult
    func reward() -> Bool {
        guard showing, scene.canReward, treatEnds.timeIntervalSinceNow <= 0 else { return false }
        treatEnds = Date().addingTimeInterval(Double(Treat.seconds) + 0.1)
        scene.treats += 1
        return true
    }

    /// Watching was turned on: the dog jumps up with a flip, looks, and goes down again.
    func greet() {
        guard !showing else { return }
        scene.dog = .hello
        let run = bringUp()
        scene.saltos += 1
        after(1.6, run) { [self] in scene.dogUp = false }
        after(2.2, run) { [self] in takeDown() }
    }

    /// Watching was turned off: the dog shows itself with its ears down and sinks slowly.
    func sayGoodbye() {
        guard !showing else { return }
        scene.dog = .asleep
        let run = bringUp()
        after(0.9, run) { [self] in
            scene.slowSink = true
            scene.dogUp = false
        }
        after(2.6, run) { [self] in takeDown() }
    }

    /// Puts the panel on screen and lets the dog rise. Returns the run that later steps belong to.
    private func bringUp() -> Int {
        generation += 1
        let run = generation
        scene.slowSink = false
        place()
        panel.orderFrontRegardless()             // shows without activating the app
        startMouseTracking()
        after(0, run) { [self] in scene.dogUp = true }
        return run
    }

    private func takeDown() {
        stopMouseTracking()
        panel.orderOut(nil)                      // watching: nothing of Eti is on screen
        scene.face = nil
        scene.hovering = false
        scene.resultRested = false
        scene.saveQuestionDue = false
        scene.heardFaded = false
        heardKey = nil
        heardRun += 1
        saveRun += 1
        restRun += 1
        scene.slowSink = false
    }

    /// Runs `step` later, unless something newer started in the meantime.
    private func after(_ seconds: Double, _ run: Int, _ step: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, run == self.generation else { return }
            step()
        }
    }

    var isOnScreen: Bool { panel.isVisible }

    // MARK: Placement

    /// On the bottom edge of the screen that holds the front app's window: on top of the Dock
    /// area, or on the real edge when that window is full screen. The slot (centre, right or
    /// left) is the first one that does not cover the control the person is typing in. It is
    /// chosen once, when the pill appears, and stays for as long as the pill is visible.
    private func place() {
        let front = FrontApp.window()
        guard let screen = front?.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let area = screen.visibleFrame            // excludes the Dock (bottom, left or right) and the menu bar
        let bottom = front?.coversBottomEdge == true ? screen.frame.minY : area.minY
        let slot = PillPlacement.pick(area: area, bottom: bottom, focus: FrontApp.focusedControlFrame(),
                                      canReadFocus: FrontApp.canReadFocus)
        let group = PillPlacement.groupRect(slot, area: area, bottom: bottom)
        let size = PillMetrics.panelSize
        // The slot is sized for a short pill. A long line or a card is wider, so the
        // panel moves in far enough that nothing of it is cut off at the screen's edge.
        let x = max(area.minX, min(group.minX - PillMetrics.dogLeft, area.maxX - size.width))
        panel.setFrame(CGRect(x: x, y: bottom, width: size.width, height: size.height), display: true)
        Log.write("pill slot \(slot.rawValue) frame \(Int(x)) \(Int(bottom)) \(Int(size.width)) \(Int(size.height))")
    }

    /// The middle of the yes or Undo button, counted from the top left of the first screen as the pointer is.
    /// For the live demo. nil: no pill.
    func place(ofYes yes: Bool) -> CGPoint? {
        guard scene.pillOpen, !scene.pillFrame.isEmpty, let first = NSScreen.screens.first else { return nil }
        let pill = scene.pillFrame, chip = scene.treat.chipFrame
        let at = yes && !chip.isEmpty ? CGPoint(x: chip.midX, y: chip.midY) : CGPoint(x: pill.maxX - (yes ? 72 : 38), y: pill.midY)
        return CGPoint(x: panel.frame.minX + at.x, y: first.frame.maxY - panel.frame.maxY + at.y)
    }

    // MARK: Click-through and hover

    /// The panel ignores the mouse except over the pill and the why card. A cheap poll, running
    /// only while the pill is on screen, decides that and reports hover.
    private func startMouseTracking() {
        stopMouseTracking()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackMouse() }
        }
        RunLoop.main.add(timer, forMode: .common)
        mouseTimer = timer
    }

    private func stopMouseTracking() {
        mouseTimer?.invalidate()
        mouseTimer = nil
        panel.ignoresMouseEvents = true
        if lastHover {
            lastHover = false
            onHover(false)
        }
    }

    /// Runs with the mouse poll. An unanswered "Save as …?" becomes a Not now.
    private func countSaveQuestion() {
        let now = Date()
        defer { saveTick = now }
        guard scene.pillOpen, scene.asksSave, let name = scene.face?.saveRoutineName else {
            saveAsked = nil
            return
        }
        let asked = name + "\n" + (scene.face?.heardWords ?? "")
        if asked != saveAsked {
            // A new question, or the words of a name are coming in: the full time again.
            saveAsked = asked
            saveLeft = Self.saveSeconds
        } else if !scene.hovering, !scene.pressing {
            saveLeft -= now.timeIntervalSince(saveTick)
            if saveLeft <= 0 {
                saveAsked = nil
                scene.onWaveOff()   // on the save card this is "Not now" (AppModel: declineSave)
            }
        }
    }

    private func trackMouse() {
        let mouse = NSEvent.mouseLocation
        // The head takes a click only while a finished routine is on the pill (a treat). The part of
        // the dog's box above the edge: the box is pushed down by `dogRest`.
        let dog = scene.dogFrame
        let head = scene.canReward && !dog.isEmpty
            ? CGRect(x: dog.minX + 6, y: dog.minY + PillMetrics.dogRest, width: dog.width - 12,
                     height: dog.height - PillMetrics.dogRest)
            : .zero
        let inside = scene.pillOpen && [scene.pillFrame, scene.cardFrame, scene.routineFrame, head].contains { frame in
            guard !frame.isEmpty else { return false }
            // SwiftUI frames have a top-left origin inside the panel.
            let onScreen = CGRect(x: panel.frame.minX + frame.minX, y: panel.frame.maxY - frame.maxY,
                                  width: frame.width, height: frame.height)
            return onScreen.insetBy(dx: -3, dy: -3).contains(mouse)
        }
        if inside {
            lastInside = Date()
            if !scene.hovering { scene.hovering = true }
        } else if scene.hovering, Date().timeIntervalSince(lastInside) > Self.hoverGrace {
            scene.hovering = false
        }
        // No item card on screen (none at all, the small prompt card stands in its place, or a
        // result's card has stepped back).
        if scene.shownPrompt != nil || scene.hidesItemCard
            || (scene.face?.why == nil && scene.face?.card == nil && scene.face?.plan == nil) {
            scene.cardFrame = .zero
        }
        panel.ignoresMouseEvents = !(inside || scene.pressing)   // a held talk chip keeps the mouse until it lets go
        countSaveQuestion()
        if inside != lastHover {
            lastHover = inside
            onHover(inside)
        }
    }
}
