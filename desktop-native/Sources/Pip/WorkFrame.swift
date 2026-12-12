import AppKit
import SwiftUI

/// A honey frame around the window Eti works in, with its head and a few words: "Eti is filling this in".
/// It is there only while Eti really changes that window, or just prepared it. It takes no clicks, and it
/// leaves when another app comes to the front, so it never frames something Eti does not touch.
@MainActor
final class WorkFrame {
    private let mark = WorkMark()
    private var panel: NSPanel?
    private var timer: Timer?
    private var apps: [String] = []
    private var until: Date?
    private var title: String?

    /// `seconds` nil: until `hide()`. `title`: only the window with this title, so another mail is never
    /// marked as Eti's. Reading a title needs Accessibility; without it there is then no frame.
    func show(_ text: String, in apps: [String], title: String? = nil, for seconds: TimeInterval? = nil) {
        mark.text = text
        self.apps = apps
        self.title = title
        until = seconds.map { Date().addingTimeInterval($0) }
        follow()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func hide() {
        timer?.invalidate()
        timer = nil
        until = nil
        panel?.orderOut(nil)
    }

    private func follow() {
        if let until, Date() > until { return hide() }
        guard let front = NSWorkspace.shared.frontmostApplication, apps.contains(front.bundleIdentifier ?? ""),
              title == nil || FrontApp.focusedWindowTitle(of: front.processIdentifier) == title,
              let frame = FrontApp.windowFrame(of: front.processIdentifier) else {
            panel?.orderOut(nil)
            return
        }
        let panel = panel ?? make()
        let around = frame.insetBy(dx: -WorkMarkView.outside, dy: -WorkMarkView.outside)
        if panel.frame != around { panel.setFrame(around, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func make() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating          // under the pill
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: WorkMarkView(mark: mark))
        self.panel = panel
        return panel
    }
}

@MainActor @Observable
private final class WorkMark {
    var text = ""
}

private struct WorkMarkView: View {
    let mark: WorkMark
    static let outside: CGFloat = 3

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bright = false

    var body: some View {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
            .strokeBorder(Theme.honey, lineWidth: 5)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(Theme.honey.opacity(bright ? 0.5 : 0.2), lineWidth: 14)
                    .blur(radius: 5))
            .overlay(alignment: .top) { tag }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { bright = true }
            }
    }

    private var tag: some View {
        HStack(spacing: 7) {
            WindowDog(state: .working, awake: true, size: 30)
            Text(mark.text).font(.system(size: 14, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.ink)
        }
        .padding(.leading, 8)
        .padding(.trailing, 15)
        .frame(height: 38)
        .background(Theme.honey, in: UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 14,
                                                            bottomTrailingRadius: 14, topTrailingRadius: 0, style: .continuous))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}
