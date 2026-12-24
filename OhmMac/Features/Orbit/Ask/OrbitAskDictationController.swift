import AVFoundation
import Foundation
import Observation
import Speech

/// On-device macOS voice dictation controller for Ask.
///
/// Allocates `SFSpeechRecognizer` and `AVAudioEngine` lazily on start and releases them
/// completely on stop, keeping idle memory and background CPU at zero.
@MainActor
@Observable
final class OrbitAskDictationController {
    // MARK: - Variables

    private(set) var isRecording = false
    private(set) var partialTranscript = ""
    private(set) var errorMessage: String?

    @ObservationIgnored private let locale: Locale
    @ObservationIgnored private var recognizer: SFSpeechRecognizer?
    @ObservationIgnored private var audioEngine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var onPartial: ((String) -> Void)?
    @ObservationIgnored private var onFinal: ((String) -> Void)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var deliveredFinal = false

    // MARK: - Initializers

    init(locale: Locale = .current) {
        self.locale = locale
    }

    // MARK: - Actions - Dictation

    /// Starts dictation when idle, or stops and commits the current transcript when recording.
    func toggle(onPartial: ((String) -> Void)? = nil, onFinal: ((String) -> Void)? = nil) {
        if isRecording || startTask != nil {
            stop()
            return
        }
        start(onPartial: onPartial, onFinal: onFinal)
    }

    /// Stops recording, releases all audio and speech resources, and delivers any pending transcript.
    func stop() {
        let pendingFinal = !deliveredFinal ? partialTranscript.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let finalHandler = onFinal
        deliveredFinal = true
        teardown()
        if !pendingFinal.isEmpty {
            finalHandler?(pendingFinal)
        }
    }

    private func start(onPartial: ((String) -> Void)?, onFinal: ((String) -> Void)?) {
        generation += 1
        let activeGeneration = generation
        errorMessage = nil
        partialTranscript = ""
        deliveredFinal = false
        self.onPartial = onPartial
        self.onFinal = onFinal

        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let authorized = await Self.requestPermissions()
            guard !Task.isCancelled, self.generation == activeGeneration else { return }
            self.startTask = nil

            guard authorized else {
                self.errorMessage = String(localized: "Microphone or speech recognition permission is required.")
                self.teardown()
                return
            }
            self.beginCapture(generation: activeGeneration)
        }
    }

    private func beginCapture(generation activeGeneration: Int) {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            errorMessage = String(localized: "Dictation is unavailable right now.")
            teardown()
            return
        }
        guard recognizer.supportsOnDeviceRecognition else {
            errorMessage = String(localized: "On-device dictation isn't available for this language.")
            teardown()
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            errorMessage = String(localized: "No microphone input is available.")
            teardown()
            return
        }

        // Capture only the Sendable-bridged request locally so the realtime audio thread never touches self.
        nonisolated(unsafe) let bufferRequest = request
        inputNode.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
            bufferRequest.append(buffer)
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            errorMessage = String(localized: "Couldn't start audio capture.")
            teardown()
            return
        }

        self.recognizer = recognizer
        self.audioEngine = engine
        self.request = request
        self.isRecording = true

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let hasError = error != nil
            let errorDescription = error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self, self.generation == activeGeneration else { return }
                if let text {
                    self.partialTranscript = text
                    self.onPartial?(text)
                    if isFinal {
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        let handler = self.onFinal
                        self.deliveredFinal = true
                        self.teardown()
                        if !trimmed.isEmpty {
                            handler?(trimmed)
                        }
                        return
                    }
                }
                if hasError {
                    if !self.deliveredFinal {
                        self.errorMessage = errorDescription ?? String(localized: "Dictation stopped unexpectedly.")
                        self.deliveredFinal = true
                    }
                    self.teardown()
                }
            }
        }
    }

    private func teardown() {
        generation += 1
        startTask?.cancel()
        startTask = nil

        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        request?.endAudio()
        recognitionTask?.cancel()

        recognitionTask = nil
        request = nil
        audioEngine = nil
        recognizer = nil
        onPartial = nil
        onFinal = nil
        isRecording = false
    }

    private static func requestPermissions() async -> Bool {
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        let micGranted: Bool
        switch micStatus {
        case .authorized:
            micGranted = true
        case .notDetermined:
            micGranted = await AVCaptureDevice.requestAccess(for: .audio)
        default:
            micGranted = false
        }
        guard micGranted else { return false }

        let speechStatus = SFSpeechRecognizer.authorizationStatus()
        switch speechStatus {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        default:
            return false
        }
    }
}
