#if os(macOS)
import AVFoundation
import Speech

/// No permission prompts in the initializer or on a feed event. `OfferInput` asks once, when an
/// offer appears with listening on and macOS has not been asked yet. Transcripts are never stored.
///
/// Recognition streams word by word. First choice: `SpeechAnalyzer` with `SpeechTranscriber`
/// (on-device, volatile and final results), when the US English model is installed on this Mac.
/// Otherwise `SFSpeechRecognizer` with partial results, on-device when the Mac supports it.
@MainActor public final class MacVoice: NSObject, LocalVoice, AVSpeechSynthesizerDelegate {
    // A previous macOS grant is not consent to use voice in this app. This also covers
    // push-to-talk, teaching and any new capture sites outside the listening pill.
    private nonisolated static let consentKey = "etiVoiceConsent"
    private static let instances = NSHashTable<MacVoice>.weakObjects()
    public static var microphoneEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: consentKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: consentKey)
            if !newValue { instances.allObjects.forEach { $0.cancel() } }
        }
    }

    private nonisolated static let language = Locale(identifier: "en-US")
    private let speaker = AVSpeechSynthesizer()
    private var spoken: (AVSpeechUtterance, @MainActor @Sendable () -> Void)?
    private var engine: AVAudioEngine?
    private var capture: UUID?
    // SFSpeechRecognizer
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    // SpeechAnalyzer
    private var finishAnalyzer: (() -> Void)?
    private var cancelAnalyzer: (() -> Void)?
    private var results: Task<Void, Never>?
    /// Known only when the on-device model is installed (looked up at start, no prompt, no download).
    private var analyzerSetup: (locale: Locale, format: AVAudioFormat)?
    public var onPreview: (@MainActor @Sendable (VoicePreview) -> Void)?

    /// Which recognizer the next capture uses (for the log; never the words).
    public var engineName: String { analyzerSetup == nil ? "SFSpeechRecognizer" : "SpeechAnalyzer" }

    private var permitted: Bool {
        Self.microphoneEnabled && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            && SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    private var permittedRecognizer: SFSpeechRecognizer? {
        guard permitted, let recognizer = SFSpeechRecognizer(locale: Self.language), recognizer.isAvailable else { return nil }
        return recognizer
    }

    public var isAvailable: Bool { permitted && (analyzerSetup != nil || permittedRecognizer != nil) }
    public private(set) var lastCaptureFailure: OfferInput.Diagnostic?

    public var unavailableReason: OfferInput.Diagnostic {
        guard Self.microphoneEnabled else { return .consentOff }
        guard Self.usageTextsPresent else { return .usageTextMissing }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        let speech = SFSpeechRecognizer.authorizationStatus()
        if mic == .denied { return .micDenied }
        if speech == .denied { return .speechDenied }
        if mic == .restricted { return .micRestricted }
        if speech == .restricted { return .speechRestricted }
        if mic == .notDetermined { return .micNotAsked }
        if speech == .notDetermined { return .speechNotAsked }
        guard SFSpeechRecognizer(locale: Self.language) != nil else { return .localeUnavailable }
        return .recognizerUnavailable
    }

    #if compiler(>=6.2)
    @available(macOS 26, *)
    private static func transcriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
                          attributeOptions: [.transcriptionConfidence])
    }

    /// Looks for an installed on-device model. Asks nothing and downloads nothing.
    @available(macOS 26, *)
    private func lookForAnalyzer() {
        Task { [weak self] in
            guard SpeechTranscriber.isAvailable,
                  let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Self.language) else { return }
            let installed = await SpeechTranscriber.installedLocales
            guard installed.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }),
                  let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [Self.transcriber(locale)])
            else { return }
            self?.analyzerSetup = (locale, format)
        }
    }

    #endif

    private nonisolated static var usageTextsPresent: Bool {
        ["NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription"].allSatisfy {
            (Bundle.main.object(forInfoDictionaryKey: $0) as? String)?.isEmpty == false
        }
    }

    /// Both answers are still open, or one is yes and the other open. A no or a restriction: never again.
    public var canAskForAccess: Bool {
        guard Self.microphoneEnabled, Self.usageTextsPresent else { return false }   // without them macOS ends the app
        let speech = SFSpeechRecognizer.authorizationStatus()
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        guard [.authorized, .notDetermined].contains(speech), [.authorized, .notDetermined].contains(mic) else { return false }
        return speech == .notDetermined || mic == .notDetermined
    }

    /// One request at a time; everyone who asked hears when it is over.
    private static var waiting: [@MainActor @Sendable () -> Void] = []

    public func askForAccess(_ done: @escaping @MainActor @Sendable () -> Void) {
        guard Self.microphoneEnabled else { done(); return }
        Self.waiting.append(done)
        guard Self.waiting.count == 1 else { return }
        Task { @MainActor in
            _ = await Self.requestAccess()
            let all = Self.waiting
            Self.waiting = []
            all.forEach { $0() }
        }
    }

    public override init() {
        super.init()
        Self.instances.add(self)
        speaker.delegate = self
        #if compiler(>=6.2)
        if #available(macOS 26, *) { lookForAnalyzer() }
        #endif
    }

    /// Shows macOS's prompts for what is still open: speech recognition, then the microphone.
    /// The first capture after a grant is a new one, so audio never starts on a permission reply.
    /// Nonisolated: macOS answers on its own queue.
    public nonisolated static func requestAccess() async -> Bool {
        guard UserDefaults.standard.bool(forKey: consentKey), usageTextsPresent, SFSpeechRecognizer(locale: language) != nil else { return false }
        var speech = SFSpeechRecognizer.authorizationStatus()
        if speech == .notDetermined {
            speech = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
        }
        guard speech == .authorized, UserDefaults.standard.bool(forKey: consentKey) else { return false }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    public func speak(_ cue: OfferCue) {
        speak(cue, finished: {})
    }

    public func speak(_ cue: OfferCue, finished: @escaping @MainActor @Sendable () -> Void) {
        guard capture == nil, let voice = AVSpeechSynthesisVoice(language: "en-US") else { return }
        speaker.stopSpeaking(at: .immediate)
        let text = AVSpeechUtterance(string: cue.phrase)
        text.voice = voice
        spoken = (text, finished)
        speaker.speak(text)
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                              didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, let (cue, finished) = self.spoken, ObjectIdentifier(cue) == id else { return }
            self.spoken = nil
            finished()
        }
    }

    public func begin(_ result: @escaping @MainActor @Sendable (String?) -> Void) -> Bool {
        cancel()
        lastCaptureFailure = nil
        guard permitted else { lastCaptureFailure = unavailableReason; return false }
        let engine = AVAudioEngine()
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            lastCaptureFailure = .inputUnavailable
            return false
        }
        let id = UUID()
        capture = id
        var selected: (@Sendable (AVAudioPCMBuffer) -> Void)?
        #if compiler(>=6.2)
        if #available(macOS 26, *), let setup = analyzerSetup, let converter = AVAudioConverter(from: format, to: setup.format) {
            selected = startAnalyzer(id, setup.locale, setup.format, converter, result)
        }
        #endif
        let sink: @Sendable (AVAudioPCMBuffer) -> Void
        if let selected { sink = selected }
        else if let recognizer = permittedRecognizer {
            sink = startRecognizer(id, recognizer, result)
        } else {
            capture = nil
            lastCaptureFailure = unavailableReason
            return false
        }
        do {
            try Self.installTap(node, format: format, sink: sink) { [weak self] value in
                guard let self, self.capture == id else { return }
                self.onPreview?(.level(value))
            }
            self.engine = engine
            try engine.start()
            return true
        } catch {
            lastCaptureFailure = .engineStartFailed
            cancel()
            return false
        }
    }

    #if compiler(>=6.2)
    /// Volatile words are shown at once and replaced when they settle; the result is the settled text
    /// when the input ends (`end()`).
    @available(macOS 26, *)
    private func startAnalyzer(_ id: UUID, _ locale: Locale, _ target: AVAudioFormat, _ converter: AVAudioConverter,
                               _ result: @escaping @MainActor @Sendable (String?) -> Void) -> @Sendable (AVAudioPCMBuffer) -> Void {
        let transcriber = Self.transcriber(locale)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        finishAnalyzer = {
            input.finish()
            Task { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
        }
        cancelAnalyzer = {
            input.finish()
            Task { await analyzer.cancelAndFinishNow() }
        }
        results = Task { [weak self] in
            var settled = "", live = "", sure = [Double](), failed = false
            do {
                try await analyzer.start(inputSequence: stream)
                for try await part in transcriber.results {
                    guard let self, self.capture == id else { return }
                    let words = String(part.text.characters)
                    if part.isFinal {
                        settled += words
                        live = ""
                        sure += part.text.runs.compactMap { $0.transcriptionConfidence }
                    } else {
                        live = words
                    }
                    let shown = (settled + live).trimmingCharacters(in: .whitespaces)
                    if !shown.isEmpty { self.onPreview?(.partial(shown)) }
                }
            } catch {
                failed = true
            }
            guard let self, self.capture == id else { return }
            let text = settled.trimmingCharacters(in: .whitespaces)
            if failed {
                self.lastCaptureFailure = .analyzerFailed
                // Avoid repeating a failed analyzer session on the next bounded retry.
                self.analyzerSetup = nil
            }
            self.cancel()
            result(!failed && !text.isEmpty && TranscriptCheck.accepts(sure) ? text : nil)
        }
        return { buffer in
            if let converted = Self.convert(buffer, with: converter, to: target) { input.yield(AnalyzerInput(buffer: converted)) }
        }
    }

    #endif

    private func startRecognizer(_ id: UUID, _ recognizer: SFSpeechRecognizer,
                                 _ result: @escaping @MainActor @Sendable (String?) -> Void) -> @Sendable (AVAudioPCMBuffer) -> Void {
        let request = SFSpeechAudioBufferRecognitionRequest()
        // Never leave the Mac when it can recognise here.
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.shouldReportPartialResults = true
        self.request = request
        self.recognizer = recognizer
        task = recognizer.recognitionTask(with: request) { [weak self] answer, error in
            let transcript = answer?.bestTranscription
            if error == nil, answer?.isFinal != true {
                guard let text = transcript?.formattedString else { return }
                Task { @MainActor in
                    guard let self, self.capture == id else { return }
                    self.onPreview?(.partial(text))
                }
                return
            }
            let segments = transcript?.segments ?? []
            let good = !segments.isEmpty && TranscriptCheck.accepts(segments.map { Double($0.confidence) })
            let failed = error != nil
            let value = !failed && good ? transcript?.formattedString : nil
            Task { @MainActor in
                guard let self, self.capture == id else { return }
                if failed { self.lastCaptureFailure = .recognizerFailed }
                self.cancel()
                result(value)
            }
        }
        return { buffer in request.append(buffer) }
    }

    private nonisolated static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter,
                                            to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        let source = Source(buffer)
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, state in
            guard let next = source.take() else {
                state.pointee = .noDataNow
                return nil
            }
            state.pointee = .haveData
            return next
        }
        return status == .error || out.frameLength == 0 ? nil : out
    }

    /// Hands the converter one buffer, once.
    private final class Source: @unchecked Sendable {
        private var buffer: AVAudioPCMBuffer?
        init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
        func take() -> AVAudioPCMBuffer? {
            defer { buffer = nil }
            return buffer
        }
    }

    /// The audio engine delivers buffers off the main thread.
    private nonisolated static func installTap(_ node: AVAudioInputNode, format: AVAudioFormat,
                                               sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
                                               level: @escaping @MainActor @Sendable (Double) -> Void) throws {
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            try node.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                let samples = AVAudioPCMBuffer(copying: buffer)
                sink(samples)
                meter(samples, level)
            }
        } else {
            node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                sink(buffer)
                meter(buffer, level)
            }
        }
        #else
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            sink(buffer)
            meter(buffer, level)
        }
        #endif
    }

    /// Only a scalar leaves the tap for display. Do not retain or log audio buffers.
    private nonisolated static func meter(_ buffer: AVAudioPCMBuffer,
                                          _ publish: @escaping @MainActor @Sendable (Double) -> Void) {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        let count = Int(buffer.frameLength)
        var energy: Float = 0
        for i in 0..<count {
            let sample = channel[i * buffer.stride]
            energy += sample * sample
        }
        let rms = Double(energy / Float(count)).squareRoot()
        Task { @MainActor in publish(rms) }
    }

    private func stopAudio() {
        guard let engine else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
    }

    /// That was everything: the recognizer settles the last words and delivers the result.
    public func end() {
        stopAudio()
        request?.endAudio()
        finishAnalyzer?()
        finishAnalyzer = nil
    }

    public func cancel() {
        capture = nil
        spoken = nil
        speaker.stopSpeaking(at: .immediate)
        stopAudio()
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
        finishAnalyzer = nil
        results?.cancel()
        results = nil
        cancelAnalyzer?()
        cancelAnalyzer = nil
    }
}
#endif
