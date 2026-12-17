import AVFoundation
import Speech

/// What turns speech into text. The demo and the tests use a made-up one, so the microphone stays off.
@MainActor public protocol Ears: AnyObject {
    /// Starts listening, or throws a DictationError. `heard` gets the words so far, again and again; `true` with the last one.
    func open(_ heard: @escaping (String, Bool) -> Void) async throws
    /// Microphone off at once; the last words may still come.
    func close()
}

public struct DictationError: Error, Equatable { public let text: String }

/// The microphone button. It listens only between two presses, and what was said becomes text in the box. Nothing is sent by speaking.
@MainActor public final class Dictation: ObservableObject {
    public enum State: Equatable { case off, starting, listening, finishing, failed(String) }
    @Published public private(set) var state = State.off
    static let lastWords = 1.5   // seconds to wait for the last words

    private let ears: Ears
    private let quiet: Double   // seconds without a new word, then the microphone goes off
    private var current = 0   // an older session may not write any more
    private var waiting: Task<Void, Never>?
    private var gotWords = false
    var longest = 60.0   // seconds
    static let nothing = "I didn't catch any words. I only understand English for now. If you did speak English, turn the microphone up in System Settings > Sound > Input."

    public init(ears: Ears = MacEars(), quiet: Double = 10) { self.ears = ears; self.quiet = quiet }

    public var isOn: Bool { [.starting, .listening, .finishing].contains(state) }

    /// Press: listen. Press again: stop. The words are added after what is already in the box.
    public func press(_ draft: String, write: @escaping (String) -> Void) {
        if isOn { return finish() }
        current += 1
        let id = current
        state = .starting
        gotWords = false
        Task {
            do {
                try await ears.open { [weak self] text, last in
                    guard let self, id == self.current else { return }
                    if !text.isEmpty { self.gotWords = true; write(Self.joined(draft, text)) }
                    if last { self.end() } else if self.state == .listening { self.stop(after: self.quiet) }
                }
                guard id == current else { return ears.close() }   // stopped while the Mac was asking for permission
                state = .listening
                stop(after: quiet)
                try? await Task.sleep(nanoseconds: UInt64(longest * 1_000_000_000))   // never on for longer, also with a television in the room
                if id == current, state == .listening { finish() }
            } catch {
                guard id == current else { return }
                state = .failed((error as? DictationError)?.text ?? "I could not listen. Try again.")
            }
        }
    }

    /// Microphone off; the last words may still arrive for a moment.
    public func finish() {
        guard state == .listening else { return cancel() }
        ears.close()
        state = .finishing
        wait(Self.lastWords) { $0.end() }
    }

    /// The end of listening. Hearing nothing is said, never a button that just goes dark.
    private func end() {
        cancel()
        if !gotWords { state = .failed(Self.nothing) }
    }

    /// Off, and nothing more is written: after sending, or when the user leaves.
    public func cancel() {
        guard isOn else { return }
        current += 1
        waiting?.cancel()
        ears.close()
        state = .off
    }

    private func stop(after seconds: Double) { wait(seconds) { $0.finish() } }

    private func wait(_ seconds: Double, then act: @escaping @MainActor (Dictation) -> Void) {
        waiting?.cancel()
        waiting = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled, let self { act(self) }
        }
    }

    nonisolated static func joined(_ draft: String, _ said: String) -> String {
        draft.isEmpty || draft.last?.isWhitespace == true ? draft + said : draft + " " + said
    }
}

/// The recognizer may start again from nothing after a pause; what was said before the pause is kept.
struct Heard {
    private var kept = "", last = "", ended = false

    /// `ends`: the recognizer says that a sentence is over.
    mutating func add(_ text: String, ends: Bool) -> String {
        guard !text.isEmpty else { return Dictation.joined(kept, last) }   // the end, without new words
        let goesOn = text.lowercased().hasPrefix(last.lowercased().prefix(last.count / 2))
        if ended && !goesOn || last.count > 10 && text.count * 2 < last.count { kept = Dictation.joined(kept, last) }
        last = text; ended = ends
        return Dictation.joined(kept, last)
    }
}

/// The Mac's own speech recognition, only on this Mac: when it cannot do that, Sabai does not listen.
@MainActor public final class MacEars: Ears {
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var session = 0   // closed or opened again while the Mac was asking: the older one never starts the microphone

    nonisolated public init() {}

    public func open(_ heard: @escaping (String, Bool) -> Void) async throws {
        session += 1
        let mine = session
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else { throw DictationError(text: "Speaking works only in the installed app.") }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), recognizer.supportsOnDeviceRecognition else {
            throw DictationError(text: "This Mac can't turn English speech into text by itself yet, so I did not listen. Turning on Dictation in System Settings > Keyboard may help.")
        }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw DictationError(text: "I can't use the microphone. You can allow it in System Settings > Privacy & Security > Microphone.") }
        guard await Self.mayRecognize() else { throw DictationError(text: "I can't turn speech into text. You can allow it in System Settings > Privacy & Security > Speech Recognition.") }
        guard mine == session else { throw CancellationError() }
        task?.cancel()
        let engine = AVAudioEngine(), request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true   // the voice never leaves the Mac
        request.addsPunctuation = true
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw DictationError(text: "I found no microphone.") }
        Self.feed(engine, request)
        engine.prepare()
        do { try engine.start() } catch { throw DictationError(text: "The microphone did not start. Another app may be using it.") }
        self.engine = engine; self.request = request
        var words = Heard()
        task = recognizer.recognitionTask(with: request) { result, error in
            let text = result?.bestTranscription.formattedString, ends = result?.speechRecognitionMetadata != nil, last = result?.isFinal == true || error != nil
            Task { @MainActor in heard(words.add(text ?? "", ends: ends), last) }
        }
    }

    public func close() {
        session += 1
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        request?.endAudio()
        request = nil
    }

    /// Runs on the sound thread, so it may not belong to the main actor.
    nonisolated private static func feed(_ engine: AVAudioEngine, _ request: SFSpeechAudioBufferRecognitionRequest) {
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { sound, _ in request.append(sound) }
    }

    nonisolated private static func mayRecognize() async -> Bool {
        await withCheckedContinuation { done in SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0 == .authorized) } }
    }
}

/// Made up for the demo: the microphone stays off.
@MainActor public final class DemoEars: Ears {
    nonisolated public init() {}
    public func open(_ heard: @escaping (String, Bool) -> Void) async throws { Task { heard("Which subscriptions do I hardly use?", false) } }
    public func close() {}
}
