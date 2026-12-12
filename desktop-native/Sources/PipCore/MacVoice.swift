#if os(macOS)
import AVFoundation
import Speech

/// No permission prompts in the initializer, on a feed event or from spoken offers.
@MainActor public final class MacVoice: NSObject, LocalVoice, AVSpeechSynthesizerDelegate {
    private let speaker = AVSpeechSynthesizer()
    private var spoken: (AVSpeechUtterance, @MainActor @Sendable () -> Void)?
    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var capture: UUID?
    public var onPreview: (@MainActor @Sendable (VoicePreview) -> Void)?

    private var permittedRecognizer: SFSpeechRecognizer? {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              SFSpeechRecognizer.authorizationStatus() == .authorized,
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else { return nil }
        return recognizer
    }

    public var isAvailable: Bool { permittedRecognizer != nil }

    public override init() {
        super.init()
        speaker.delegate = self
    }

    /// Only call from a deliberate request to enable dictation. The first press after
    /// a grant starts a new capture, so audio never starts on an old permission reply.
    public static func requestAccess() async -> Bool {
        guard ["NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription"].allSatisfy({
            (Bundle.main.object(forInfoDictionaryKey: $0) as? String)?.isEmpty == false
        }), let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
        recognizer.supportsOnDeviceRecognition else { return false }
        let status: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized else { return false }
        return await AVCaptureDevice.requestAccess(for: .audio)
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
        guard let recognizer = permittedRecognizer else { return false }
        let engine = AVAudioEngine()
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { return false }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = onPreview != nil
        let id = UUID()
        capture = id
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
            let good = transcript?.segments.contains { $0.confidence < 0.75 } == false
                && transcript?.segments.isEmpty == false
            let value = error == nil && good ? transcript?.formattedString : nil
            Task { @MainActor in
                guard let self, self.capture == id else { return }
                self.cancel()
                result(value)
            }
        }
        do {
            try Self.installTap(node, format: format, request: request) { [weak self] value in
                guard let self, self.capture == id else { return }
                self.onPreview?(.level(value))
            }
            self.engine = engine
            try engine.start()
            return true
        } catch {
            cancel()
            return false
        }
    }

    /// The audio engine delivers buffers off the main thread.
    private nonisolated static func installTap(_ node: AVAudioInputNode, format: AVAudioFormat,
                                               request: SFSpeechAudioBufferRecognitionRequest,
                                               level: @escaping @MainActor @Sendable (Double) -> Void) throws {
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            try node.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                let samples = AVAudioPCMBuffer(copying: buffer)
                request.append(samples)
                meter(samples, level)
            }
        } else {
            node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
                meter(buffer, level)
            }
        }
        #else
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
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

    public func end() {
        guard let engine else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
        request?.endAudio()
    }

    public func cancel() {
        capture = nil
        spoken = nil
        speaker.stopSpeaking(at: .immediate)
        end()
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
    }
}
#endif
