import AVFoundation
import Foundation
import Observation
import Speech

/// On-device voice-to-prompt dictation controller for `AgentRemoteControlView`.
/// Uses `SFSpeechRecognizer` + `AVAudioEngine` and safely guards `AVAudioSession` on Mac Catalyst.
@Observable
@MainActor
final class AgentVoiceDictationController {
    private(set) var isRecording = false
    private(set) var isRequestingPermission = false
    var errorMessage: String?

    @ObservationIgnored private var audioEngine = AVAudioEngine()
    @ObservationIgnored private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?
    @ObservationIgnored private let speechRecognizer: SFSpeechRecognizer?
    @ObservationIgnored private var basePrefix: String = ""
    @ObservationIgnored private var hasInstalledTap = false
    @ObservationIgnored private(set) var recordingGeneration: UInt64 = 0

    init(locale: Locale = .current) {
        self.speechRecognizer = SFSpeechRecognizer(locale: locale)
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }

    /// Evaluates whether a queued speech-recognition callback still belongs to the active recording session.
    static func shouldAcceptRecognitionCallback(
        isRecording: Bool,
        currentGeneration: UInt64,
        callbackGeneration: UInt64
    ) -> Bool {
        isRecording && currentGeneration == callbackGeneration
    }

    /// Merges live spoken transcription onto any pre-existing composer draft text cleanly.
    static func mergeTranscript(existingPrefix: String, spokenText: String) -> String {
        let spoken = spokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return existingPrefix }
        guard !existingPrefix.isEmpty else { return spoken }
        if existingPrefix.last?.isWhitespace == true {
            return existingPrefix + spoken
        }
        return existingPrefix + " " + spoken
    }

    func toggleRecording(
        existingText: String,
        onTranscript: @escaping @MainActor (String) -> Void
    ) async {
        if isRecording {
            stopRecording()
        } else {
            await startRecording(existingText: existingText, onTranscript: onTranscript)
        }
    }

    func startRecording(
        existingText: String,
        onTranscript: @escaping @MainActor (String) -> Void
    ) async {
        guard !isRecording, !isRequestingPermission else { return }
        errorMessage = nil
        isRequestingPermission = true
        defer { isRequestingPermission = false }

        guard let speechRecognizer else {
            errorMessage = "Speech recognition is unavailable for this locale."
            return
        }

        let speechStatus = await requestSpeechAuthorization()
        guard speechStatus == .authorized else {
            switch speechStatus {
            case .denied:
                errorMessage = "Speech recognition permission was denied. Enable it in Settings to dictate prompts."
            case .restricted:
                errorMessage = "Speech recognition is restricted on this device."
            default:
                errorMessage = "Speech recognition permission is required to dictate prompts."
            }
            return
        }

        let micGranted = await requestMicrophonePermission()
        guard micGranted else {
            errorMessage = "Microphone access was denied. Enable it in Settings to dictate prompts."
            return
        }

        guard speechRecognizer.isAvailable else {
            errorMessage = "Speech recognizer is temporarily unavailable."
            return
        }

        stopRecording()
        basePrefix = existingText

        do {
            try configureAudioSessionIfNeeded()

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            if speechRecognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }
            recognitionRequest = request

            let inputNode = audioEngine.inputNode
            let recordingFormat = inputNode.outputFormat(forBus: 0)
            guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
                errorMessage = "No active microphone input was found."
                stopRecording()
                return
            }

            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak request] buffer, _ in
                request?.append(buffer)
            }
            hasInstalledTap = true

            audioEngine.prepare()
            try audioEngine.start()
            recordingGeneration &+= 1
            let generation = recordingGeneration
            isRecording = true

            recognitionTask = speechRecognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    guard Self.shouldAcceptRecognitionCallback(
                        isRecording: self.isRecording,
                        currentGeneration: self.recordingGeneration,
                        callbackGeneration: generation
                    ) else { return }

                    if let result {
                        let spoken = result.bestTranscription.formattedString
                        let merged = Self.mergeTranscript(existingPrefix: self.basePrefix, spokenText: spoken)
                        onTranscript(merged)
                        if result.isFinal {
                            self.stopRecording()
                        }
                    }

                    if let error {
                        // Ignore cancellation errors triggered by our own stopRecording().
                        if Self.shouldAcceptRecognitionCallback(
                            isRecording: self.isRecording,
                            currentGeneration: self.recordingGeneration,
                            callbackGeneration: generation
                        ) {
                            self.errorMessage = error.localizedDescription
                            self.stopRecording()
                        }
                    }
                }
            }
        } catch {
            errorMessage = "Could not start dictation: \(error.localizedDescription)"
            stopRecording()
        }
    }

    func stopRecording() {
        let wasRecording = isRecording
        recordingGeneration &+= 1
        isRecording = false
        basePrefix = ""

        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if hasInstalledTap {
            audioEngine.inputNode.removeTap(onBus: 0)
            hasInstalledTap = false
        }

        recognitionRequest?.endAudio()
        recognitionRequest = nil

        recognitionTask?.cancel()
        recognitionTask = nil

        if wasRecording {
            deactivateAudioSessionIfNeeded()
        }
    }

    // MARK: - Private Helpers

    private func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current != .notDetermined {
            return current
        }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    private func requestMicrophonePermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    private func configureAudioSessionIfNeeded() throws {
        #if !targetEnvironment(macCatalyst)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        #endif
    }

    private func deactivateAudioSessionIfNeeded() {
        #if !targetEnvironment(macCatalyst)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
}
