import Foundation
@preconcurrency import AVFoundation
@preconcurrency import Speech

public enum SpeechInputState: Equatable, Sendable {
    case idle
    case requestingPermission
    case listening
    case stopping
}

public enum SpeechInputError: Error, Equatable, Sendable, LocalizedError {
    case microphonePermissionDenied
    case speechRecognitionPermissionDenied
    case speechRecognizerUnavailable
    case audioInputUnavailable
    case audioEngineStartFailed
    case recognitionFailed

    public var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            String(localized: "Microphone access was denied.")
        case .speechRecognitionPermissionDenied:
            String(localized: "Speech recognition access was denied.")
        case .speechRecognizerUnavailable:
            String(localized: "Speech recognition is currently unavailable for the system language.")
        case .audioInputUnavailable:
            String(localized: "No usable audio input is available.")
        case .audioEngineStartFailed:
            String(localized: "The audio engine could not be started.")
        case .recognitionFailed:
            String(localized: "Speech recognition could not complete.")
        }
    }
}

public enum SpeechAuthorizationStatus: Equatable, Sendable {
    case notDetermined
    case denied
    case restricted
    case authorized
}

/// Sends each audio buffer directly from the audio tap to the recognition request.
/// Implementations must be safe to call from the audio engine's real-time callback.
public protocol SpeechAudioBufferConsumer: Sendable {
    func appendAudioBuffer(_ buffer: AVAudioPCMBuffer)
}

@MainActor
public protocol SpeechAuthorizationProviding: AnyObject {
    func requestSpeechRecognitionAuthorization() async -> SpeechAuthorizationStatus
    func requestMicrophoneAuthorization() async -> SpeechAuthorizationStatus
}

@MainActor
public protocol SpeechRecognitionSession: AnyObject {
    var audioBufferConsumer: any SpeechAudioBufferConsumer { get }
    func finishAudio()
    func cancel()
}

@MainActor
public protocol SpeechRecognizerProviding: AnyObject {
    var isAvailable: Bool { get }

    func makeSession(
        onTranscription: @escaping @MainActor @Sendable (String, Bool) -> Void,
        onFailure: @escaping @MainActor @Sendable () -> Void
    ) throws -> any SpeechRecognitionSession
}

/// Creates a recognizer for the current system locale for each listening session.
@MainActor
public protocol SpeechRecognizerFactory: AnyObject {
    func makeRecognizer() -> (any SpeechRecognizerProviding)?
}

@MainActor
public protocol SpeechAudioEngineDriving: AnyObject {
    func start(bufferConsumer: any SpeechAudioBufferConsumer) throws
    func stop()
}

/// Main-actor coordinator for native microphone capture and Speech transcription.
/// The containing app must supply the microphone and speech-recognition usage descriptions
/// in its own Info.plist before requesting the corresponding system permissions.
@MainActor
public final class SpeechInputService {
    public private(set) var state: SpeechInputState = .idle {
        didSet { if oldValue != state { onStateChange?(state) } }
    }
    public private(set) var lastError: SpeechInputError? {
        didSet { if let lastError { onError?(lastError) } }
    }
    public var onStateChange: (@MainActor @Sendable (SpeechInputState) -> Void)?
    public var onError: (@MainActor @Sendable (SpeechInputError) -> Void)?

    /// Receives the recognizer's latest partial or final transcription.
    public var onTranscription: (@MainActor @Sendable (String) -> Void)?

    private let authorizationProvider: any SpeechAuthorizationProviding
    private let recognizerFactory: any SpeechRecognizerFactory
    private let audioEngine: any SpeechAudioEngineDriving

    private var activeOperation: UUID?
    private var recognitionSession: (any SpeechRecognitionSession)?
    private var audioEngineNeedsStop = false
    private var stopTimeout: Task<Void, Never>?

    /// Creates a service backed by AVAudioEngine and Apple's Speech framework.
    public convenience init() {
        self.init(
            authorizationProvider: AppleSpeechAuthorizationProvider(),
            recognizerFactory: AppleSpeechRecognizerFactory(),
            audioEngine: AppleSpeechAudioEngine()
        )
    }

    /// Creates a service with injectable adapters, allowing tests to run without audio hardware.
    public init(
        authorizationProvider: any SpeechAuthorizationProviding,
        recognizerFactory: any SpeechRecognizerFactory,
        audioEngine: any SpeechAudioEngineDriving
    ) {
        self.authorizationProvider = authorizationProvider
        self.recognizerFactory = recognizerFactory
        self.audioEngine = audioEngine
    }

    /// Requests both permissions and starts dictation. A concurrent or repeated start is a no-op.
    /// If stop() is called while a permission prompt is in flight, the late permission result is ignored.
    public func start() async throws {
        guard state == .idle else { return }

        state = .requestingPermission
        lastError = nil
        let operation = UUID()
        activeOperation = operation

        let speechStatus = await authorizationProvider.requestSpeechRecognitionAuthorization()
        guard isRequestCurrent(operation) else { return }
        guard speechStatus == .authorized else {
            throw failStart(.speechRecognitionPermissionDenied)
        }

        let microphoneStatus = await authorizationProvider.requestMicrophoneAuthorization()
        guard isRequestCurrent(operation) else { return }
        guard microphoneStatus == .authorized else {
            throw failStart(.microphonePermissionDenied)
        }

        guard let recognizer = recognizerFactory.makeRecognizer(), recognizer.isAvailable else {
            throw failStart(.speechRecognizerUnavailable)
        }

        let session: any SpeechRecognitionSession
        do {
            session = try recognizer.makeSession(
                onTranscription: { [weak self] text, isFinal in
                    self?.receiveTranscription(text, isFinal: isFinal, operation: operation)
                },
                onFailure: { [weak self] in
                    self?.receiveRecognitionFailure(operation: operation)
                }
            )
        } catch let error as SpeechInputError {
            throw failStart(error)
        } catch {
            throw failStart(.recognitionFailed)
        }

        recognitionSession = session
        audioEngineNeedsStop = true
        do {
            try audioEngine.start(bufferConsumer: session.audioBufferConsumer)
        } catch let error as SpeechInputError {
            throw failStart(error)
        } catch {
            throw failStart(.audioEngineStartFailed)
        }
        state = .listening
    }

    /// Stops capture and asks Speech to finish the buffered utterance. Repeated stops are no-ops.
    public func stop() {
        guard state != .idle, state != .stopping else { return }

        let shouldWaitForFinal = state == .listening && recognitionSession != nil
        state = .stopping

        if audioEngineNeedsStop {
            audioEngine.stop()
            audioEngineNeedsStop = false
        }

        guard shouldWaitForFinal, let operation = activeOperation, let recognitionSession else {
            activeOperation = nil
            releaseSession()
            state = .idle
            return
        }

        recognitionSession.finishAudio()
        stopTimeout = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            self?.finishStopping(operation: operation, cancelSession: true)
        }
    }

    /// Ends capture immediately and invalidates all late permission/recognizer callbacks.
    /// Used when sending, navigating away, or replacing the current draft.
    public func cancel() {
        activeOperation = nil
        stopTimeout?.cancel()
        stopTimeout = nil
        releaseSession()
        state = .idle
    }

    private func isRequestCurrent(_ operation: UUID) -> Bool {
        activeOperation == operation && state == .requestingPermission
    }

    private func failStart(_ error: SpeechInputError) -> SpeechInputError {
        state = .stopping
        activeOperation = nil
        lastError = error
        stopTimeout?.cancel()
        stopTimeout = nil
        releaseSession()
        state = .idle
        return error
    }

    private func releaseSession() {
        if audioEngineNeedsStop {
            audioEngine.stop()
            audioEngineNeedsStop = false
        }
        recognitionSession?.cancel()
        recognitionSession = nil
    }

    private func receiveTranscription(_ text: String, isFinal: Bool, operation: UUID) {
        guard activeOperation == operation, state == .listening || state == .stopping else { return }
        onTranscription?(text)
        guard activeOperation == operation else { return }
        if isFinal {
            if audioEngineNeedsStop {
                audioEngine.stop()
                audioEngineNeedsStop = false
            }
            state = .stopping
            finishStopping(operation: operation, cancelSession: false)
        }
    }

    private func receiveRecognitionFailure(operation: UUID) {
        guard activeOperation == operation, state == .listening || state == .stopping else { return }
        _ = failStart(.recognitionFailed)
    }

    private func finishStopping(operation: UUID, cancelSession: Bool) {
        guard activeOperation == operation, state == .stopping else { return }
        stopTimeout?.cancel()
        stopTimeout = nil
        activeOperation = nil
        if cancelSession {
            recognitionSession?.cancel()
        }
        recognitionSession = nil
        state = .idle
    }
}

@MainActor
private final class AppleSpeechAuthorizationProvider: SpeechAuthorizationProviding {
    func requestSpeechRecognitionAuthorization() async -> SpeechAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in
                let result: SpeechAuthorizationStatus
                switch status {
                case .authorized:
                    result = .authorized
                case .denied:
                    result = .denied
                case .restricted:
                    result = .restricted
                case .notDetermined:
                    result = .notDetermined
                @unknown default:
                    result = .denied
                }
                continuation.resume(returning: result)
            }
        }
    }

    func requestMicrophoneAuthorization() async -> SpeechAuthorizationStatus {
        let currentStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        switch currentStatus {
        case .authorized:
            return .authorized
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { @Sendable granted in
                    continuation.resume(returning: granted ? .authorized : .denied)
                }
            }
        @unknown default:
            return .denied
        }
    }
}

@MainActor
private final class AppleSpeechRecognizerFactory: SpeechRecognizerFactory {
    func makeRecognizer() -> (any SpeechRecognizerProviding)? {
        // Resolve the current system locale on each start instead of pinning English or Chinese.
        guard let recognizer = SFSpeechRecognizer(locale: .autoupdatingCurrent) else { return nil }
        return AppleSpeechRecognizer(recognizer: recognizer)
    }
}

@MainActor
private final class AppleSpeechRecognizer: SpeechRecognizerProviding {
    private let recognizer: SFSpeechRecognizer

    init(recognizer: SFSpeechRecognizer) {
        self.recognizer = recognizer
    }

    var isAvailable: Bool { recognizer.isAvailable }

    func makeSession(
        onTranscription: @escaping @MainActor @Sendable (String, Bool) -> Void,
        onFailure: @escaping @MainActor @Sendable () -> Void
    ) throws -> any SpeechRecognitionSession {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation

        let session = AppleSpeechRecognitionSession(
            request: request,
            onTranscription: onTranscription,
            onFailure: onFailure
        )
        let task = recognizer.recognitionTask(with: request) { @Sendable [weak session] result, error in
            if error != nil {
                Task { @MainActor [weak session] in session?.reportFailure() }
                return
            }
            guard let result else { return }
            let text = result.bestTranscription.formattedString
            let isFinal = result.isFinal
            Task { @MainActor [weak session] in
                session?.reportTranscription(text, isFinal: isFinal)
            }
        }
        session.setTask(task)
        return session
    }
}

/// AVAudioPCMBuffer is consumed synchronously on the audio tap, not transferred to another executor.
private final class AppleSpeechAudioBufferConsumer: SpeechAudioBufferConsumer, @unchecked Sendable {
    private let request: SFSpeechAudioBufferRecognitionRequest

    init(request: SFSpeechAudioBufferRecognitionRequest) {
        self.request = request
    }

    func appendAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        request.append(buffer)
    }

    func finishAudio() {
        request.endAudio()
    }
}

@MainActor
private final class AppleSpeechRecognitionSession: SpeechRecognitionSession {
    let audioBufferConsumer: any SpeechAudioBufferConsumer

    private let bufferConsumer: AppleSpeechAudioBufferConsumer
    private let onTranscription: @MainActor @Sendable (String, Bool) -> Void
    private let onFailure: @MainActor @Sendable () -> Void
    private var task: SFSpeechRecognitionTask?

    init(
        request: SFSpeechAudioBufferRecognitionRequest,
        onTranscription: @escaping @MainActor @Sendable (String, Bool) -> Void,
        onFailure: @escaping @MainActor @Sendable () -> Void
    ) {
        let consumer = AppleSpeechAudioBufferConsumer(request: request)
        bufferConsumer = consumer
        audioBufferConsumer = consumer
        self.onTranscription = onTranscription
        self.onFailure = onFailure
    }

    func setTask(_ task: SFSpeechRecognitionTask) {
        self.task = task
    }

    func reportTranscription(_ text: String, isFinal: Bool) {
        onTranscription(text, isFinal)
    }

    func reportFailure() {
        onFailure()
    }

    func finishAudio() {
        bufferConsumer.finishAudio()
        task?.finish()
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

@MainActor
private final class AppleSpeechAudioEngine: SpeechAudioEngineDriving {
    private let engine = AVAudioEngine()
    private var tapInstalled = false

    func start(bufferConsumer: any SpeechAudioBufferConsumer) throws {
        guard !engine.isRunning else { throw SpeechInputError.audioEngineStartFailed }

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw SpeechInputError.audioInputUnavailable
        }

        input.installTap(onBus: 0, bufferSize: 1_024, format: format) { @Sendable buffer, _ in
            bufferConsumer.appendAudioBuffer(buffer)
        }
        tapInstalled = true

        do {
            try engine.start()
        } catch {
            stop()
            throw SpeechInputError.audioEngineStartFailed
        }
    }

    func stop() {
        if engine.isRunning {
            engine.stop()
        }
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
    }
}
