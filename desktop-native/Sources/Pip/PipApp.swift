import AppKit
import PipCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var signals: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `kill` and Ctrl-C quit the normal way, so the two helper processes never outlive the app.
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signals.append(source)
        }
        // Run without the bundle (swift run), the Dock shows the same icon build.sh puts into Etc.app.
        if Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") == nil, let icon = DogImage.appIcon(pixels: 512) {
            NSApp.applicationIconImage = NSImage(data: icon)
        }
        // The menu names what macOS allows, so it is read again each time the menu opens.
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppModel.shared.refreshAccess() }
        }
        AppModel.shared.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false   // Etc. keeps watching from the menu bar
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.shutdown()
    }
}

@main
struct PipApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow

    init() {
        // build.sh runs `Pip --write-icon <folder>` to draw the app icon; no window, no watcher.
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--write-icon"), arguments.indices.contains(flag + 1) {
            exit(DogImage.writeIconSet(to: URL(fileURLWithPath: arguments[flag + 1])) ? 0 : 1)
        }
        // `Pip --write-treat <folder>` draws the treat's frames into one picture, to check them.
        if let flag = arguments.firstIndex(of: "--write-treat"), arguments.indices.contains(flag + 1) {
            exit(Treat.writeFrames(to: URL(fileURLWithPath: arguments[flag + 1])) ? 0 : 1)
        }
        // `Pip --write-voice-ui <folder>` draws the pill's voice and routine states, to check them.
        if let flag = arguments.firstIndex(of: "--write-voice-ui"), arguments.indices.contains(flag + 1) {
            exit(FrameCheck.writeVoiceUI(to: URL(fileURLWithPath: arguments[flag + 1])) ? 0 : 1)
        }
    }

    var body: some Scene {
        Window("Etc.", id: "home") {
            MainWindow(model: AppModel.shared)
                .tint(Theme.honey)               // the window's accent colour
                .preferredColorScheme(.light)    // the surface is always cream with ink text
        }
        .defaultSize(width: 1080, height: 720)
        .windowResizability(.contentSize)        // the new id also drops the size an older build saved
        .windowStyle(.hiddenTitleBar)

        MenuBarExtra {
            MenuBarMenu(model: AppModel.shared)
        } label: {
            Image(nsImage: DogImage.menuBarGlyph(dimmed: !AppModel.shared.watching))
        }
    }
}

/// The menu-bar menu: what Eti sees right now, the fix if something is blocked, Undo for the last
/// thing, Pause. Voice and the demos live in Settings.
struct MenuBarMenu: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let status = model.menuStatus
        Button(status.title) { show() }      // a button, because macOS greys plain text out
        Text(status.detail)
        Divider()
        if let fix = status.fix { fixButton(fix) }
        if let run = model.keptStory, run.canUndo {
            Button("Undo \(run.words.count(run.verifiedCount)) in \(run.place)") { model.undoRun() }
        }
        if let last = model.lastUndoable {
            Button("Undo: \(last.summary)") { model.undo(last) }
        }
        if model.welcomed {
            Button(model.watching ? "Pause Eti" : "Resume Eti") { model.watching.toggle() }
            if let files = model.documentFiles {
                Button("Stop Using \(files.name)") { model.stopUsingDocumentFiles() }
            }
            Button(model.documentFiles == nil ? "Use Files…" : "Use Other Files…") { model.chooseDocumentFiles() }
        }
        if model.liveDemo.isOn {
            Menu("Live demo") {
                Text(model.liveDemo.status)
                ForEach(LiveDemo.Scene.allCases) { scene in
                    Button("\(scene.key)  \(scene.title)") { model.liveDemo.play(scene) }
                }
                Button("⌃⌥0  Start over") { model.liveDemo.startOver() }
                Divider()
                Button("Show the notes") { show(.demo) }
                Button("Turn off") { model.liveDemo.setOn(false) }
            }
        }
        Divider()
        Button("Open Etc.") { show() }
        Button("Settings…") { show(.settings) }
            .keyboardShortcut(",")
        Button("Quit Etc.") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    @ViewBuilder
    private func fixButton(_ fix: MenuStatus.Fix) -> some View {
        switch fix {
        case .setUp: Button("Set up Eti…") { show(.welcome) }
        case .numbers: Button("Allow access to Numbers…") { model.openSettings(pane: "Privacy_Automation") }
        case .mailAccess: Button("Allow access to \(model.watchedApps)…") { model.openAccessibilitySettings() }
        case .mailSettings: Button("Fix in Settings…") { show(.settings) }
        }
    }

    private func show(_ tab: Tab? = nil) {
        if let tab { model.tab = tab }
        openWindow(id: "home")
        NSApp.activate()
    }
}
