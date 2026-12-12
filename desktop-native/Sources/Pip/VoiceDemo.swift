import Foundation

/// PREVIEW: the voice part of the routine demo (RoutineDemo.swift plays it). There is no microphone
/// and no speech recognition here: the level and the "heard" words are made up, word by word, so
/// the pill can be seen and judged. The pill has no visible Demo tag; the window names the demo.
///
///     --demo-voice=approve           Eti listens after the offer, hears "yes, do it", says "Yes, all 3", works
/// Other answers: decline, narrow ("only the first two"), info ("make it Tuesday"), unclear, quiet (nobody speaks).
/// More words, after a comma; the words of --demo-routine work here too (and the other way round):
///     nomic           no microphone: no mic chip, the offer looks and acts as it does without voice
///     talk            Eti does not listen by itself; the scene holds the talk key, speaks, and lets go
///     stop            while item 1 is written, the scene holds the talk key and says "stop"
///     hold-listen     stays in the middle of the sentence (with `talk`: the key stays held)
///     hold-heard      stays on what Eti understood
/// For example: --demo-voice=narrow,hold-heard    --demo-routine=reminders,two --demo-voice=info
/// "Listen after offers" off (Settings, or `-listenAfterOffers NO`): the same as `nomic`.
struct VoiceScene: Equatable {
    enum Answer: String, Equatable {
        case approve, decline, narrow, info, unclear
        /// Nobody says anything: Eti listens until the time is up, then the offer waits for a key.
        case quiet
    }

    var answer = Answer.approve
    /// false: no microphone, or the person turned it off.
    var micAvailable = true
    var talk = false
    var stop = false

    /// How long Eti listens by itself after an offer.
    static let listenSeconds = 6.0
    static let tick = 0.05
    static let secondsPerWord = 0.34
    /// The pause before the first word: after the offer, and after the talk key goes down.
    static let firstWord = (afterOffer: 1.1, afterPress: 0.5)
    /// From the last word to "that was everything".
    static let endOfSpeech = 0.45
    /// From the last word to what Eti understood (in the real app: the time the backend needs).
    static let thinkSeconds = 0.45
    /// How long "what Eti understood" stays before it goes on.
    static let heardSeconds = 1.5
    static let unclearSeconds = 2.8

    /// How many items "only the first …" keeps.
    static func kept(of total: Int) -> Int { min(2, max(1, total - 1)) }

    /// What the made-up person says, word by word.
    static func words(_ answer: Answer, _ kind: RoutineDemo.Kind, items total: Int) -> [String] {
        switch answer {
        case .approve: return ["yes,", "do", "it"]
        case .decline: return ["no,", "not", "now"]
        case .narrow: return kept(of: total) == 1 ? ["only", "the", "first"] : ["only", "the", "first", "two"]
        case .info: return kind == .finder ? ["put", "them", "in", "January"] : ["make", "it", "Tuesday"]
        case .unclear: return ["um,", "maybe", "the", "other"]
        case .quiet: return []
        }
    }

    /// The word for the talk key while items are being written.
    static let stopWords = ["stop"]

    /// The pill's line for what Eti understood. The backend's job later (`intentSummary`).
    static func summary(_ answer: Answer, _ kind: RoutineDemo.Kind, _ routine: RoutineLook) -> String {
        let total = routine.items.count
        switch answer {
        case .approve: return total == 1 ? "Yes" : "Yes, all \(total)"
        case .decline: return "Not now"
        case .narrow:
            let keep = kept(of: total)
            return keep <= 2 ? "Only " + routine.items.prefix(keep).map(\.id).joined(separator: ", ") : "Only the first \(keep)"
        case .info: return kind == .finder ? "Into January" : "Tuesday instead"
        case .unclear, .quiet: return VoiceFace.unclearLine
        }
    }

    static let stopSummary = "Stop"

    /// A made-up input level: a little room noise, and one swell per word while someone speaks.
    static func level(at t: Double, speaking: Bool) -> Double {
        let room = 0.05 + 0.02 * sin(t * 3.1)
        guard speaking else { return room }
        let swell = 0.5 - 0.5 * cos(t * 2 * .pi / secondsPerWord)
        return min(1, max(room, 0.3 + 0.5 * swell + 0.12 * sin(t * 23)))
    }
}
