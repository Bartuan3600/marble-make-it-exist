import AppKit
import PipCore
import SwiftUI

/// First start, with the window to itself: what Eti watches and needs, the walk past the work apps
/// on this Mac, and where it can start (SetupWalk.swift). Shown once (UserDefaults "welcomed");
/// Eti watches nothing until "Start watching". Settings opens it again.
struct WelcomeView: View {
    private enum Step: Equatable { case access, walk, review, ready }

    @Bindable var model: AppModel
    @State private var step = Step.access
    @State private var tour = SetupTour.empty
    @State private var approved = 0

    var body: some View {
        Group {
            switch step {
            case .access: WelcomeAccess(model: model, next: walk).frame(maxWidth: 920)
            case .walk: SetupWalkView(tour: tour) { step = tour.isPreview ? .review : .ready }
            case .review: SetupReviewView(tour: tour) { approved = $0; step = .ready }
            case .ready: SetupReadyView(model: model, tour: tour, approved: approved)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { if model.setupDemo { walk() } }   // `--demo-setup` starts with the walk
    }

    private func walk() {
        tour = model.setupDemo ? .preview : .thisMac(watched: model.watchedApps) {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
        }
        step = tour.stops.isEmpty ? .ready : .walk
    }
}

/// The first screen: what Eti watches, what it needs, what leaves this Mac, what it does alone.
private struct WelcomeAccess: View {
    @Bindable var model: AppModel
    var next: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                WindowDog(state: .hello, size: 58)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Hi, I am Eti.")
                        .font(Theme.title)
                        .tracking(-0.2)
                        .accessibilityAddTraits(.isHeader)
                    Text("I see when you repeat a task, and offer to finish it.")
                        .font(Theme.body())
                        .foregroundStyle(Theme.quietInk)
                }
            }
            .padding(.horizontal, StoryView.side - 4)
            .padding(.bottom, 14)

            ScrollView {
                HStack(alignment: .top, spacing: 16) {
                    checklist
                    VStack(spacing: 10) {
                        card("What I watch") {
                            Toggle("Watch / record all apps", isOn: Binding(
                                get: { model.watchAllApps }, set: { model.setWatchAllApps($0) }))
                                .toggleStyle(.switch)
                                .tint(Theme.honey)
                                .font(Theme.small(.semibold))
                            note("Eti reads foreground text and skips detected password fields. Recording a routine saves window images locally.")
                            ChipFlow(spacing: 6) {
                                ForEach(watched, id: \.self) { app in
                                    Text(app)
                                        .font(Theme.small(.semibold))
                                        .padding(.horizontal, 10)
                                        .frame(height: 22)
                                        .background(Theme.honey, in: Capsule())
                                }
                            }
                            .padding(.top, 4)
                        }
                        card("Voice is optional") {
                            note(Permissions.speechStaysOnMac
                                 ? "Speech recognition runs on this Mac. The keyboard always works."
                                 : "macOS may send audio to Apple for speech recognition. You can use the keyboard instead.")
                            if model.access.microphone == .allowed {
                                Toggle("Listen after offers", isOn: $model.listenAfterOffers)
                                    .toggleStyle(.switch)
                                    .font(Theme.small(.semibold))
                            }
                        }
                        card("You approve each action") {
                            note("Check the proposed change. Press Control-Return to approve or Escape to stop.")
                        }
                    }
                    .frame(width: 350)
                }
                .padding(.horizontal, StoryView.side)
            }

            HStack {
                note("You can revisit permissions in Settings.")
                Spacer()
                Button("Continue", action: next)
                    .buttonStyle(EtiButtonStyle(kind: model.nextPermission == nil ? .honey : .quiet))
                    .disabled(model.permissionInProgress != nil)
            }
            .padding(.horizontal, StoryView.side)
            .padding(.vertical, 16)
        }
    }

    private var checklist: some View {
        card("Set up permissions") {
            note(model.access.recordingReady
                 ? "All three recording permissions are on."
                 : "The first three permissions let Teach Eti record and replay routines. The others enable additional features.")
            ForEach(PermissionKind.allCases) { kind in
                Divider().padding(.vertical, 2)
                HStack(spacing: 10) {
                    Image(systemName: kind.grant(model.access) == .allowed ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(kind.grant(model.access) == .allowed ? Theme.ink : Theme.quietInk)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(kind.name).font(Theme.body(.semibold))
                        note(kind.detail(model.access))
                    }
                    Spacer(minLength: 4)
                    PermissionControl(model: model, kind: kind)
                }
                .frame(minHeight: 40)
                .accessibilityElement(children: .contain)
            }
            if let kind = model.nextPermission {
                Button(kind.nextTitle(model.access)) { model.requestPermission(kind) }
                    .buttonStyle(EtiButtonStyle(kind: .honey, wide: true))
                    .disabled(model.permissionInProgress != nil)
                    .padding(.top, 8)
            }
            if !model.access.recordingReady && !model.attemptedPermissions.isEmpty {
                note("If a switch is on in System Settings but still missing here, quit and reopen this copy of Etc.")
            }
        }
    }

    /// The apps Eti really looks at: Numbers for the table routine, and the list from Settings.
    private var watched: [String] {
        if model.watchAllApps { return ["All eligible apps"] }
        let names = model.watchedApps.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return BackendPlan.uniqueApps(["Numbers", "Preview"] + names)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Theme.small())
            .foregroundStyle(Theme.quietInk)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(Theme.body(.semibold))
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.tint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Labels and macOS destinations shared by setup, Settings and Connectors.
extension PermissionKind {
    var name: String {
        switch self {
        case .accessibility: return "Accessibility"
        case .screenRecording: return "Screen Recording"
        case .inputMonitoring: return "Input Monitoring"
        case .numbers: return "Numbers"
        case .reminders: return "Reminders"
        case .microphone: return "Microphone"
        }
    }

    var purpose: String {
        switch self {
        case .accessibility: return "Read controls and replay approved clicks"
        case .screenRecording: return "Save window images and locate visual targets"
        case .inputMonitoring: return "Recognize clicks and copy/paste during recording"
        case .numbers: return "Automate tables in Numbers"
        case .reminders: return "Save follow-ups you approve"
        case .microphone: return "Use speech recognition for voice replies"
        }
    }

    func nextTitle(_ access: Access) -> String {
        switch grant(access) {
        case .later: return "Open Numbers"
        case .denied: return "Open settings for \(name)"
        default: return "Allow next · \(name)"
        }
    }

    /// Why macOS cannot be asked right now.
    var laterNote: String {
        switch self {
        case .numbers: return "macOS asks when Numbers is open."
        case .microphone: return "This build cannot ask for it."
        case .accessibility, .screenRecording, .inputMonitoring, .reminders: return ""
        }
    }

    /// The row's small line in Settings.
    func detail(_ access: Access) -> String {
        return grant(access) == .later ? "\(purpose). \(laterNote)" : purpose + "."
    }

    /// The pane in System Settings › Privacy & Security.
    var pane: String {
        switch self {
        case .accessibility: return "Privacy_Accessibility"
        case .screenRecording: return "Privacy_ScreenCapture"
        case .inputMonitoring: return "Privacy_ListenEvent"
        case .numbers: return "Privacy_Automation"
        case .reminders: return "Privacy_Reminders"
        case .microphone: return Permissions.microphonePane()
        }
    }
}

/// The state of one permission, or the button that lets macOS ask. The app never answers for the person.
struct PermissionControl: View {
    let model: AppModel
    var kind: PermissionKind
    /// On the Connectors page the same states read as a connection.
    var connects = false

    var body: some View {
        Group {
            if model.permissionInProgress == kind {
                state("Waiting…")
            } else {
                switch kind.grant(model.access) {
                case .allowed:
                    if connects { Tag("Connected", on: true) } else { state("On") }
                case .later:
                    if kind == .numbers, model.numbersInstalled {
                        Button("Open Numbers") { model.requestPermission(kind) }
                            .buttonStyle(EtiButtonStyle(kind: .honey))
                    } else {
                        state(kind == .numbers ? "Not installed" : "Unavailable").help(kind.laterNote)
                    }
                case .notAsked:
                    if model.attemptedPermissions.contains(kind),
                       [.accessibility, .screenRecording, .inputMonitoring].contains(kind) {
                        settingsButton
                    } else {
                        Button(connects ? "Connect" : "Allow…") { model.requestPermission(kind) }
                            .buttonStyle(EtiButtonStyle(kind: .honey))
                            .accessibilityLabel("Allow \(kind.name)")
                    }
                case .denied:
                    settingsButton
                }
            }
        }
        .disabled(model.permissionInProgress != nil)
    }

    private var settingsButton: some View {
        Button("Open settings") { model.openSettings(pane: kind.pane) }
            .buttonStyle(EtiButtonStyle())
            .accessibilityLabel("\(kind.name) is off. Open settings")
    }

    private func state(_ word: String) -> some View {
        Text(word)
            .font(Theme.small(.semibold))
            .foregroundStyle(word == "On" ? Theme.ink : Theme.quietInk)
            .frame(height: 26)
    }
}

/// Which voice model turns speech into text, as the first-start screen says it.
enum VoiceModelState: Equatable {
    /// macOS's own speech recognition.
    case basic
    case downloading
    case ready

    var line: String {
        switch self {
        case .basic: return "Using basic voice"
        case .downloading: return "Downloading voice model…"
        case .ready: return "Voice ready"
        }
    }
}
