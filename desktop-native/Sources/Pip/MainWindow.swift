import PipCore
import SwiftUI

/// The app window: a sidebar and one cream sheet. The pages are in StoryWindow.swift, Settings is
/// below, and the first-start screen (Welcome.swift) has the window to itself.
/// Every line shows something real, or it is not there.
struct MainWindow: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            if model.tab == .welcome {
                WelcomeView(model: model)
                    .padding(.top, 36)
                    .background(Theme.cream)
            } else {
                HStack(spacing: 8) {
                    Sidebar(model: model).frame(width: 176)
                    page
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .background(Theme.cream)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
                }
                .padding(8)
                .background(Theme.sidebar)
                .overlay(alignment: .bottomTrailing) {
                    if model.liveDemo.isOn {       // the past in the window is made up, so the window says so
                        Tag("Live demo · sample history", on: false).padding(20)
                    }
                }
            }
        }
        .frame(minWidth: 1040, idealWidth: 1080, maxWidth: 1240, minHeight: 600, idealHeight: 720, maxHeight: 900)
        .foregroundStyle(Theme.ink)
        .ignoresSafeArea(.container, edges: .top)   // the sidebar reaches under the window's three buttons
        .background(Theme.sidebar.ignoresSafeArea())
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshAccess()                   // back from System Settings: show the new state
        }
    }

    @ViewBuilder private var page: some View {
        switch model.tab {
        case .story, .welcome: StoryView(model: model)
        case .knows: KnowsView(model: model)
        case .activity: ActivityView(model: model)
        case .routines: RoutinesView(model: model)
        case .connectors: ConnectorsView(model: model)
        case .demo: LiveDemoView(model: model)
        case .settings:
            VStack(alignment: .leading, spacing: 14) {
                Text("Settings")
                    .font(Theme.title)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 28)
                    .frame(height: 32)
                SettingsView(model: model).frame(maxWidth: 620)
            }
            .padding(.top, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct Sidebar: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Image(nsImage: DogImage.icon).resizable().frame(width: 38, height: 38)
                Text("Etc.").font(.system(size: 21, weight: .bold, design: .rounded))
            }
            .padding(.leading, 4)
            .padding(.top, 34)
            .padding(.bottom, 14)
            .accessibilityElement(children: .combine)
            .contentShape(Rectangle())
            .onTapGesture { if NSEvent.modifierFlags.contains(.option) { model.tab = .demo } }   // the hidden live demo
            item("Home", "house", .story)
            item("What Eti knows", "book", .knows)
            item("Activity", "clock", .activity)
            item("Routines", "arrow.triangle.2.circlepath", .routines)
            item("Connectors", "puzzlepiece.extension", .connectors)
            Spacer()
            item("Settings", "slider.horizontal.3", .settings)
                .keyboardShortcut(",", modifiers: .command)
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 6)
    }

    private func item(_ title: String, _ symbol: String, _ tab: Tab) -> some View {
        let here = model.tab == tab
        return Button { model.tab = tab } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 13.5, weight: .medium)).frame(width: 18)
                Text(title).font(Theme.body(here ? .semibold : .medium))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(here ? Theme.ink.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(here ? .isSelected : [])
    }
}

/// One settings row: a label left, a value or a control right. No hairline: space keeps the rows apart.
struct Line<Trailing: View>: View {
    var label: String
    var detail: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(Theme.body())
                if let detail, !detail.isEmpty {
                    Text(detail).font(Theme.small()).foregroundStyle(Theme.quietInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.vertical, 7)
        .frame(minHeight: 40)
    }
}

extension Line where Trailing == Text {
    init(_ label: String, value: String, detail: String? = nil) {
        self.init(label: label, detail: detail) {
            Text(value).font(Theme.body(.semibold))
        }
    }
}

struct QuietButton: View {
    var title: String
    var action: () -> Void

    var body: some View {
        Button(title, action: action)
            .buttonStyle(EtiButtonStyle())
    }
}

/// A small quiet word above a group of rows.
struct SectionLabel: View {
    var title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(Theme.small())
            .foregroundStyle(Theme.quietInk)
            .padding(.top, 14)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A switch in Eti's honey, without its own label (the row names it).
struct HoneySwitch: View {
    var label: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(label, isOn: $isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(Theme.honey)
    }
}

// MARK: Settings, first part: watching, routines, what macOS allows

/// The rows above the keys: is Eti watching (and what it needs to), the routines with their
/// pause switch, the permissions with their real state, the login item, the first-start screen.
struct SetupLines: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Line(label: model.watching ? "Watching" : "Paused", detail: watchingDetail) {
                HoneySwitch(label: "Watching", isOn: $model.watching)
                    .accessibilityHint("Turns Eti's watching on or off")
            }
            if let problem {
                Line(label: problem.title, detail: problem.explain) {
                    QuietButton(title: problem.button, action: problem.run)
                }
            }

            SectionLabel("Routines")
            ForEach(RoutineKind.allCases) { routine in
                let paused = model.isPaused(routine)
                Line(label: routine.title, detail: paused ? "Paused. It makes no offers." : routine.detail) {
                    HoneySwitch(label: routine.title,
                                isOn: Binding(get: { !model.isPaused(routine) }, set: { model.setPaused(!$0, routine) }))
                        .accessibilityHint("Off pauses this routine")
                }
            }

            if !model.savedNumbers.isEmpty {
                SectionLabel("Offers in matching workbooks")
                ForEach(model.savedNumbers) { item in
                    Line(label: item.name, detail: "Offer on a blank log with matching tables and columns. Always ask first.") {
                        HoneySwitch(label: item.name, isOn: Binding(
                            get: { item.allowsCopies },
                            set: { model.setRoutineCopies(item.id, allowed: $0) }))
                    }
                }
                if let error = model.routineError { Quiet(error) }
            }

            SectionLabel("When the rules are not enough")
            ModelLines(model: model)

            SectionLabel("What macOS allows")
            ForEach(PermissionKind.allCases) { kind in
                Line(label: kind.name, detail: kind.detail(model.access)) {
                    PermissionControl(model: model, kind: kind)
                }
            }

            SectionLabel("This Mac")
            Line(label: "Open at login", detail: model.loginNote) {
                HoneySwitch(label: "Open at login",
                            isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
            }
            Line(label: "First start", detail: "What Eti watches, what it needs, what it does alone.") {
                QuietButton(title: "Show") { model.tab = .welcome }
            }
            if model.demoMode {
                Line(label: "Demo offer", detail: "A sample, not from a mail. It saves a real reminder only if you say yes.") {
                    QuietButton(title: "Show it") { model.showDemoOffer() }
                }
            }
            if let demo = model.routineDemo {
                Line(label: "\(demo.kind.app) demo", detail: "Made-up items. Nothing is written anywhere.") {
                    QuietButton(title: "Play it") { model.playRoutineDemo() }
                }
            }

            SectionLabel("Apps and keys")
        }
        .onAppear { model.refreshAccess() }
    }

    private var watchingDetail: String {
        guard model.watching else { return "Eti sees nothing." }
        var apps: [String] = []
        if !model.tableFillPaused { apps.append("Numbers") }
        switch model.backend {
        case .watching(let watched): if !model.remindersPaused { apps.append(watched) }
        case .starting, .off: apps.append("\(model.watchedApps) is starting")
        default: break
        }
        return apps.isEmpty ? "Both routines are paused." : apps.joined(separator: ", ")
    }

    private struct Problem {
        var title: String
        var explain: String
        var button: String
        var run: () -> Void
    }

    /// The mail watcher cannot run, and what the person can do about it.
    private var problem: Problem? {
        guard model.watching else { return nil }
        switch model.backend {
        case .needsAccessibility(let app):
            // The name macOS shows in its list is the bundle's real name, whatever the app is called here.
            let bundle = Bundle.main.bundleURL.deletingPathExtension().lastPathComponent
            let name = app.isEmpty ? bundle : (app as NSString).lastPathComponent
            return Problem(title: "\(model.watchedApps) needs Accessibility",
                           explain: "It lets Eti read the window in front in the apps you allow. Turn \(name) on in the list, and Eti starts by itself.",
                           button: "Open settings…") { model.openAccessibilitySettings() }
        case .noRepo:
            return Problem(title: "Eti cannot find its local brain",
                           explain: "Etc. looks for the project folder with backend/ above the app, in PIP_REPO_ROOT, or where you point it.",
                           button: "Choose folder…") { model.chooseRepo() }
        case .serverStopped(let code):
            return Problem(title: "The local brain stopped",
                           explain: "It ended with code \(code). The log is in the Etc. data folder under logs.",
                           button: "Start again") { model.startBackend() }
        case .watcherStopped(let code):
            return Problem(title: "The mail watcher stopped",
                           explain: "It ended with code \(code). The log is in the Etc. data folder under logs.",
                           button: "Start again") { model.startBackend() }
        case .failed(let reason):
            return Problem(title: "The mail watcher is not running", explain: reason,
                           button: "Start again") { model.startBackend() }
        case .off, .paused, .starting, .watching:
            return nil
        }
    }
}

// MARK: Settings

struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var apps = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SetupLines(model: model)
                Line(label: "Eti may look at", detail: "App names, with commas. Changing this restarts the watcher.") {
                    TextField("Mail", text: $apps)
                        .textFieldStyle(.plain)
                        .font(Theme.body())
                        .padding(.horizontal, 9)
                        .frame(width: 170, height: 26)
                        .background(Theme.tint, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .onSubmit { model.setWatchedApps(apps); apps = model.watchedApps }
                        .accessibilityLabel("Apps Eti may look at")
                }
                Line(PillKey.yes.meaning, value: "\(PillKey.yes.label) or click")
                Line(PillKey.why.meaning, value: "\(PillKey.why.label) or hover")
                Line(PillKey.waveOff.meaning, value: "\(PillKey.waveOff.label) or ×")
                Line(label: "Listen after offers", detail: listenDetail) {
                    Toggle("Listen after offers", isOn: Binding(get: { model.listenAfterOffers }, set: { model.setAnswersByVoice($0) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(Theme.honey)
                }
                if model.voicePreparationNote != nil, model.listenAfterOffers {
                    Button("Retry English voice setup") { model.prepareVoiceIfNeeded(retry: true) }
                }
                Line(label: "Talk key", detail: "Hold it in any app, say what to do, let go. The microphone is on only while you hold it."
                     + (Permissions.speechStaysOnMac ? "" : " Apple turns the speech into text.")) {
                    Picker("Talk key", selection: $model.talkKey) {
                        ForEach(TalkKeyChoice.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if model.routineDemo?.script.voice?.micAvailable == true {
                    Line(PillKey.speak.meaning, value: "\(PillKey.speak.label) or the mic chip · Demo",
                         detail: "Hold, speak, let go. \(PillKey.waveOff.label) while holding forgets the words.")
                }
                ForEach(model.keyFailures, id: \.self) { failure in
                    Line(failure, value: "Not working", detail: "Another app may hold this key. Click the pill instead.")
                }
                Line(label: "Your data", detail: model.paths.root.path) {
                    QuietButton(title: "Show in Finder") { model.showDataFolder() }
                }
                if model.hasOwnEngine {
                    Line("Local brain", value: "Built into Etc.")
                } else {
                    Line(label: "Local brain", detail: model.repoRoot?.path ?? "Not found") {
                        QuietButton(title: "Choose folder…") { model.chooseRepo() }
                    }
                }
                Text("The talk key works in every app, the other keys only while the pill is on screen. "
                     + (model.usesOpenAI ? "Eti decides on this Mac and asks OpenAI only when its rules are not enough. It "
                        : "Eti decides on this Mac only, ") + "skips password fields, and reads only Numbers, Preview and the apps listed above.")
                    .font(Theme.small()).foregroundStyle(Theme.quietInk).padding(.top, 16)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, StoryView.side)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
        .onAppear { apps = model.watchedApps }
    }

    private var listenDetail: String {
        guard model.listenAfterOffers else { return "The microphone is off. Only the talk key turns it on." }
        if model.access.microphone != .allowed { return "Allow Microphone and Speech Recognition in macOS to answer by voice." }
        let status = model.voicePreparationNote ?? model.voiceModel.line
        return status + " While an offer is on screen, Eti listens. A honey mic dot on the pill shows it. Click the dot to stop."
    }
}

/// The one switch that lets text leave this Mac, with what is sent and whether it works.
private struct ModelLines: View {
    @Bindable var model: AppModel
    @State private var key = ""
    @State private var refused = false

    var body: some View {
        Line(label: "Ask OpenAI when unsure", detail: detail) {
            if model.hasOpenAIKey {
                HoneySwitch(label: "Ask OpenAI when unsure", isOn: $model.usesOpenAI)
            } else {
                SecureField("sk-…", text: $key)
                    .textFieldStyle(.plain)
                    .font(Theme.body())
                    .padding(.horizontal, 9)
                    .frame(width: 130, height: 26)
                    .background(Theme.tint, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .onSubmit(save)
                    .accessibilityLabel("OpenAI key")
                QuietButton(title: "Save", action: save)
            }
        }
        if model.hasOpenAIKey {
            Line(label: "OpenAI key", detail: model.usesOpenAI ? model.modelLine : "In your Keychain. Not used while this is off.") {
                QuietButton(title: "Forget") { model.forgetOpenAIKey() }
            }
            .task(id: model.usesOpenAI) {
                while model.usesOpenAI, !Task.isCancelled {
                    await model.refreshModelLine()
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        }
    }

    private var detail: String {
        if refused { return "That is not an OpenAI key. It starts with sk-." }
        if model.usesOpenAI {
            return "Eti sends only what it is unsure about: the latest reply in a mail, the rows you want changed, or the "
                + "button names of a replay. Card and account numbers are removed. You still approve everything."
        }
        return model.hasOpenAIKey ? "Off. Eti uses its rules and sends nothing."
            : "Off. Eti uses its rules and sends nothing. Add your own key to turn it on; it stays in your Keychain."
    }

    private func save() {
        refused = !model.saveOpenAIKey(key)
        if !refused { key = "" }
    }
}
