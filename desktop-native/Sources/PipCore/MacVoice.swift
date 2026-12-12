#if os(macOS)
import AVFoundation
import Speech

/// No permission prompts in the initializer, on a feed event or from spoken offers.
@MainActor public final class MacVoice: LocalVoice {
    private let speaker = AVSpeechSynthesizer()
    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var capture: UUID?

    public init() {}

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
        guard capture == nil, let voice = AVSpeechSynthesisVoice(language: "en-US") else { return }
        speaker.stopSpeaking(at: .immediate)
        let text = AVSpeechUtterance(string: cue.phrase)
        text.voice = voice
        speaker.speak(text)
    }

    public func begin(_ result: @escaping @MainActor (String?) -> Void) -> Bool {
        cancel()
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              SFSpeechRecognizer.authorizationStatus() == .authorized,
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else { return false }
        let engine = AVAudioEngine()
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { return false }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        let id = UUID()
        capture = id
        self.request = request
        self.recognizer = recognizer
        task = recognizer.recognitionTask(with: request) { [weak self] answer, error in
            guard error != nil || answer?.isFinal == true else { return }
            let transcript = answer?.bestTranscription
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
            try Self.installTap(node, format: format, request: request)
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
                                               request: SFSpeechAudioBufferRecognitionRequest) throws {
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            try node.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(AVAudioPCMBuffer(copying: buffer))
            }
        } else {
            node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }
        }
        #else
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        #endif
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
        speaker.stopSpeaking(at: .immediate)
        end()
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
    }
}
#endif
