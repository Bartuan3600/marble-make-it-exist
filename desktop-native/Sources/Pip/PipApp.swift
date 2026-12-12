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
    }

    var body: some Scene {
        Window("Etc.", id: "main") {
            MainWindow(model: AppModel.shared)
                .tint(Theme.honey)               // the window's accent colour
                .preferredColorScheme(.light)    // the surface is always cream with ink text
        }
        .defaultSize(width: 760, height: 600)
        .windowResizability(.contentSize)        // 720 to 960 wide; a narrower frame from an older build grows
        .windowStyle(.hiddenTitleBar)

        MenuBarExtra {
            MenuBarMenu(model: AppModel.shared)
        } label: {
            Image(nsImage: DogImage.menuBarGlyph())
        }
    }
}

/// The menu-bar item: Watching on/off, Undo for the last thing, Open Etc., Quit.
struct MenuBarMenu: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Toggle("Watching", isOn: $model.watching)
        Toggle("Listen after offers", isOn: $model.listenAfterOffers)
        if let run = model.keptStory, run.canUndo {
            Button("Undo: \(run.headline)") { model.undoRun() }
        }
        if let last = model.lastUndoable {
            Button("Undo: \(last.summary)") { model.undo(last) }
        }
        if model.demoMode {
            Button("Show demo offer") { model.showDemoOffer() }
        }
        if let demo = model.routineDemo {
            Button("Play \(demo.kind.app) demo") { model.playRoutineDemo(.filled) }
            Button("Play \(demo.kind.app) demo: one fails") { model.playRoutineDemo(.fail) }
            Button("Play \(demo.kind.app) demo: one cannot be checked") { model.playRoutineDemo(.unverified) }
        }
        Divider()
        Button("Open Etc.") {
            openWindow(id: "main")
            NSApp.activate()
        }
        Button("Settings…") {
            model.tab = .settings
            openWindow(id: "main")
            NSApp.activate()
        }
        Button("Quit Etc.") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
