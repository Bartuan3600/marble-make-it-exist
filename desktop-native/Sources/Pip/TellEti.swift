import Foundation
import PipCore

/// "Tell Eti": the person says or types what to do while nothing is offered. This class only listens and
/// shows one line on the pill. The work itself comes as the same offer as always, with the same yes.
@MainActor
final class TellEti {
    enum Stage: Equatable { case off, listening, looking, note }

    /// nil: nothing to draw any more.
    var onChange: (PillLook?) -> Void = { _ in }
    /// The words were understood as words. The host finds the work.
    var onTold: (String) -> Void = { _ in }
    /// The microphone is not allowed yet. true: macOS is asking now.
    var askForMicrophone: () -> Bool = { false }
    /// The line for a pill that is listening and has heard nothing yet.
    static let prompt = "Tell me what to do"

    private(set) var stage = Stage.off
    private let input: OfferInput
    private var text = ""
    private var voice: VoiceFace?
    private var token = 0
    static let noteSeconds = 4.0

    init(input: OfferInput) {
        self.input = input
        input.onStatus = { [weak self] status in self?.heard(status) }
        input.onInstruction = { [weak self] _ in self?.finished() }
    }

    var isOnScreen: Bool { stage != .off }

    func talk(_ event: TalkEvent) {
        switch event {
        case .press:
            token += 1
            stage = .listening
            text = Self.prompt
            input.show(.open(UUID()))
            input.press()
        case .release:
            if stage == .listening { input.release() }
        case .cancel:
            if stage == .listening { leave() }
        }
    }

    /// Eti is getting the table. Ends with the offer, or with a note.
    func look(_ line: String) { show(line, .looking) }

    func say(_ line: String) {
        show(line, .note)
        let mine = token
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.noteSeconds))
            if let self, self.token == mine { self.leave() }
        }
    }

    /// Off the pill, the microphone off. `quietly`: something else has drawn on the pill already.
    func leave(quietly: Bool = false) {
        guard stage != .off else { return }
        token += 1
        stage = .off
        voice = nil
        input.show(nil)
        if !quietly { onChange(nil) }
    }

    private func show(_ line: String, _ next: Stage) {
        token += 1
        stage = next
        text = line
        voice = nil
        input.show(nil)
        publish()
    }

    private func heard(_ status: OfferInput.Status) {
        guard stage == .listening else { return }
        switch status.state {
        case .listening, .finishing:
            voice = VoiceFace(listening: status.listening, level: status.level, heard: status.heard, micAvailable: true)
            publish()
        case .unavailable:
            if status.micAvailable { say(VoiceFace.unclearLine) }
            else if askForMicrophone() { say("Allow the microphone, then hold the key again") }
            else { say("The microphone is off. You can type it in Etc.") }
        case .idle:
            break
        }
    }

    private func finished() {
        guard stage == .listening, let words = input.status.heard else { return }
        onTold(words)
        if stage == .listening { leave() }     // the host had nothing to say
    }

    private func publish() {
        onChange(PillLook(text: text, accessory: .none, dog: stage == .looking ? .working : .question, demo: false, voice: voice))
    }
}

/// Where each kind of work was filled in last, so "log these" can open it. Only the file's path.
enum KnownTables {
    private static let key = "knownTables"

    static func remember(_ path: String, for process: KnownProcess) {
        guard path.hasPrefix("/"), path.hasSuffix(".numbers"), self.path(for: process) != path else { return }
        var all = saved
        all[process.id] = path
        UserDefaults.standard.set(all, forKey: key)
    }

    /// nil: never filled, or the file is gone.
    static func path(for process: KnownProcess) -> String? {
        saved[process.id].flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
    }

    static var saved: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}
