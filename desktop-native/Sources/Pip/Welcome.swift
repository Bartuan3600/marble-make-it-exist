import AppKit
import PipCore
import SwiftUI

/// First start, with the window to itself: what Eti watches and needs, the walk past the work apps
/// on this Mac, and where it can start (SetupWalk.swift). Shown once (UserDefaults "welcomed");
/// Eti watches nothing until "Start watching". Settings opens it again.
struct WelcomeView: View {
    private enum Step: Equatable { case access, voice, walk, review, ready }

    @Bindable var model: AppModel
    @State private var step = Step.access
    @State private var tour = SetupTour.empty
    @State private var approved = 0

    var body: some View {
        Group {
            switch step {
            case .access: WelcomeAccess(model: model) { step = .voice }.frame(maxWidth: 460)
            case .voice:
                // A build with voice on from the start only says what it does. Any other build asks
                // here, and macOS asks for the microphone itself. The words are the same in both.
                let on = model.listenAfterOffers
                VStack(spacing: 16) {
                    WindowDog(state: .hello, size: 72)
                    Text(on ? "You can talk to Eti" : "Talk to Eti?").font(Theme.title)
                    Text("While an offer is on screen, I listen. Say yes, no, a change or a rule. The keys always work.")
                        .font(Theme.body()).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 3) {
                        Text("I do not keep the sound.")
                        if !Permissions.speechStaysOnMac {
                            Text("Apple may process your speech.")
                        }
                    }
                    .font(Theme.small())
                    .foregroundStyle(Theme.quietInk)
                    if on {
                        Button("Continue") { walk() }
                            .buttonStyle(EtiButtonStyle(kind: .honey, wide: true))
                            .keyboardShortcut(.defaultAction)
                    } else {
                        Button("Yes, use my microphone") {
                            model.setAnswersByVoice(true)
                            walk()
                        }
                        .buttonStyle(EtiButtonStyle(kind: .honey, wide: true))
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.access.microphone == .later || model.askingForVoice)
                    }
                    Button("Use keys only") { model.setAnswersByVoice(false); walk() }
                        .buttonStyle(.plain)
                        .font(Theme.small(.semibold))
                        .accessibilityHint("The microphone stays off. Settings turns it on.")
                }.frame(maxWidth: 360)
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
                VStack(spacing: 8) {
                    card("What I watch") {
                        note("Only the window in front, and only in these apps. Never password fields.")
                        HStack(spacing: 6) {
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
                    card("What I need") {
                        ForEach(PermissionKind.allCases.filter { $0 != .microphone }) { kind in
                            HStack(spacing: 8) {
                                Text("\(Text(kind.name).fontWeight(.semibold)) \(Text(kind.purpose).foregroundStyle(Theme.quietInk))")
                                    .font(Theme.small())
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                PermissionControl(model: model, kind: kind)
                            }
                            .frame(minHeight: 28)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    card("What leaves this Mac") {
                        note(model.usesOpenAI
                             ? "Only what I’m unsure about, to OpenAI. You turned that on in Settings."
                             : Permissions.speechStaysOnMac
                             ? "Nothing. I think on this Mac."
                             : "Nothing while you use the keys. If you answer by voice, macOS may send the sound to Apple to turn it into text.")
                    }
                    card("What I do alone") {
                        HStack(spacing: 6) {
                            note("Nothing at first. I ask, you say")
                            KeyChip(label: PillKey.yes.label)
                            note("for yes or")
                            KeyChip(label: PillKey.waveOff.label)
                            note("for no.")
                        }
                    }
                }
                .padding(.horizontal, StoryView.side)
            }
            .scrollIndicators(.never)

            Button("Continue", action: next)
                .buttonStyle(EtiButtonStyle(kind: .honey, wide: true))
                .keyboardShortcut(.defaultAction)
                .padding(.horizontal, StoryView.side)
                .padding(.top, 12)
                .padding(.bottom, 22)
        }
        .onAppear { model.refreshAccess() }
    }

    /// The apps Eti really looks at: Numbers for the table routine, and the list from Settings.
    private var watched: [String] {
        ["Numbers", "Preview"] + model.watchedApps.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !["Numbers", "Preview"].contains($0) }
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

/// The four things macOS decides. Shown on the first-start screen and in Settings, with their real state.
enum PermissionKind: CaseIterable, Identifiable {
    case accessibility, numbers, reminders, microphone

    var id: Self { self }

    var name: String {
        switch self {
        case .accessibility: return "Accessibility"
        case .numbers: return "Numbers"
        case .reminders: return "Reminders"
        case .microphone: return "Microphone"
        }
    }

    var purpose: String {
        switch self {
        case .accessibility: return "to read the window in front"
        case .numbers: return "to read and fill your table"
        case .reminders: return "to save a follow-up after your yes"
        case .microphone: return "only if you want to answer by voice"
        }
    }

    func grant(_ access: Access) -> Grant {
        switch self {
        case .accessibility: return access.accessibility
        case .numbers: return access.numbers
        case .reminders: return access.reminders
        case .microphone: return access.microphone
        }
    }

    /// Why macOS cannot be asked right now.
    var laterNote: String {
        switch self {
        case .numbers: return "macOS asks when Numbers is open."
        case .microphone: return "This build cannot ask for it."
        case .accessibility, .reminders: return ""
        }
    }

    /// The row's small line in Settings.
    func detail(_ access: Access) -> String {
        let purpose = purpose.prefix(1).uppercased() + purpose.dropFirst()
        return grant(access) == .later ? "\(purpose). \(laterNote)" : purpose + "."
    }

    /// The pane in System Settings › Privacy & Security.
    var pane: String {
        switch self {
        case .accessibility: return "Privacy_Accessibility"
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
        switch kind.grant(model.access) {
        case .allowed:
            if connects { Tag("Connected", on: true) } else { state("On") }
        case .later:
            if connects, kind == .numbers {
                // macOS answers for Numbers only while it runs. Coming back to Etc. reads the state again.
                Button("Open Numbers") { Task { await TableRoutine.bringNumbersFront() } }.buttonStyle(EtiButtonStyle(kind: .honey))
            } else {
                state("Later").help(kind.laterNote)
            }
        case .notAsked:
            Button(connects ? "Connect" : "Allow…") { ask() }
                .buttonStyle(EtiButtonStyle(kind: .honey))
                .accessibilityLabel("Allow \(kind.name)")
        case .denied:
            Button("Open settings") { model.openSettings(pane: kind.pane) }
                .buttonStyle(EtiButtonStyle())
                .accessibilityLabel("\(kind.name) is off. Open settings")
        }
    }

    private func state(_ word: String) -> some View {
        Text(word)
            .font(Theme.small(.semibold))
            .foregroundStyle(word == "On" ? Theme.ink : Theme.quietInk)
            .frame(height: 26)
    }

    /// macOS shows its own question (or, for Accessibility, its list). Nothing is switched on here.
    private func ask() {
        switch kind {
        case .accessibility: model.openAccessibilitySettings()
        case .numbers: model.askForNumbers()
        case .reminders: model.askForReminders()
        case .microphone: model.askForMicrophone()
        }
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
