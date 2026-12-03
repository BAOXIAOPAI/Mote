import AVFoundation
import Foundation
import Testing
@testable import LightAIBar

@Suite
@MainActor
struct SpeechInputServiceTests {
    @Test func speechRecognitionPermissionDenialReturnsToIdle() async {
        let authorization = MockSpeechAuthorizationProvider()
        authorization.speechStatus = .denied
        let recognizerFactory = MockSpeechRecognizerFactory()
        let audioEngine = MockSpeechAudioEngine()
        let service = makeService(authorization, recognizerFactory, audioEngine)

        await #expect(throws: SpeechInputError.speechRecognitionPermissionDenied) {
            try await service.start()
        }

        #expect(service.state == .idle)
        #expect(service.lastError == .speechRecognitionPermissionDenied)
        #expect(authorization.speechRequestCount == 1)
        #expect(authorization.microphoneRequestCount == 0)
        #expect(recognizerFactory.makeCount == 0)
        #expect(audioEngine.startCount == 0)
        #expect(audioEngine.stopCount == 0)
    }

    @Test func microphonePermissionDenialReturnsToIdle() async {
        let authorization = MockSpeechAuthorizationProvider()
        authorization.microphoneStatus = .restricted
        let recognizerFactory = MockSpeechRecognizerFactory()
        let audioEngine = MockSpeechAudioEngine()
        let service = makeService(authorization, recognizerFactory, audioEngine)

        await #expect(throws: SpeechInputError.microphonePermissionDenied) {
            try await service.start()
        }

        #expect(service.state == .idle)
        #expect(service.lastError == .microphonePermissionDenied)
        #expect(authorization.speechRequestCount == 1)
        #expect(authorization.microphoneRequestCount == 1)
        #expect(recognizerFactory.makeCount == 0)
        #expect(audioEngine.startCount == 0)
        #expect(audioEngine.stopCount == 0)
    }

    @Test func authorizedStartStreamsPartialAndFinalTranscriptions() async throws {
        let authorization = MockSpeechAuthorizationProvider()
        let recognizerFactory = MockSpeechRecognizerFactory()
        let audioEngine = MockSpeechAudioEngine()
        let service = makeService(authorization, recognizerFactory, audioEngine)
        var transcriptions: [String] = []
        service.onTranscription = { text in transcriptions.append(text) }

        try await service.start()

        #expect(service.state == .listening)
        #expect(authorization.speechRequestCount == 1)
        #expect(authorization.microphoneRequestCount == 1)
        #expect(recognizerFactory.makeCount == 1)
        #expect(recognizerFactory.recognizer.makeSessionCount == 1)
        #expect(audioEngine.startCount == 1)

        recognizerFactory.recognizer.lastSession?.emit("你好", isFinal: false)
        recognizerFactory.recognizer.lastSession?.emit("你好，世界", isFinal: false)
        #expect(transcriptions == ["你好", "你好，世界"])

        service.stop()

        #expect(service.state == .stopping)
        #expect(audioEngine.stopCount == 1)
        #expect(recognizerFactory.recognizer.lastSession?.finishCount == 1)
        #expect(recognizerFactory.recognizer.lastSession?.cancelCount == 0)
        recognizerFactory.recognizer.lastSession?.emit("你好，世界。", isFinal: true)
        #expect(transcriptions == ["你好", "你好，世界", "你好，世界。"])
        #expect(service.state == .idle)
    }

    @Test func repeatedStartAndStopAreIdempotent() async throws {
        let authorization = MockSpeechAuthorizationProvider()
        let recognizerFactory = MockSpeechRecognizerFactory()
        let audioEngine = MockSpeechAudioEngine()
        let service = makeService(authorization, recognizerFactory, audioEngine)

        try await service.start()
        try await service.start()

        #expect(service.state == .listening)
        #expect(authorization.speechRequestCount == 1)
        #expect(authorization.microphoneRequestCount == 1)
        #expect(recognizerFactory.makeCount == 1)
        #expect(audioEngine.startCount == 1)

        service.stop()
        service.stop()

        #expect(service.state == .stopping)
        #expect(audioEngine.stopCount == 1)
        #expect(recognizerFactory.recognizer.lastSession?.finishCount == 1)
        recognizerFactory.recognizer.lastSession?.emit("finished", isFinal: true)
        #expect(service.state == .idle)
    }

    @Test func stoppingDuringPermissionRequestIgnoresLateAuthorization() async throws {
        let authorization = MockSpeechAuthorizationProvider()
        authorization.holdSpeechRequest = true
        let recognizerFactory = MockSpeechRecognizerFactory()
        let audioEngine = MockSpeechAudioEngine()
        let service = makeService(authorization, recognizerFactory, audioEngine)

        let startTask = Task { try await service.start() }
        while authorization.pendingSpeechContinuation == nil {
            await Task.yield()
        }
        #expect(service.state == .requestingPermission)

        service.stop()
        authorization.resolveSpeechRequest(.authorized)
        try await startTask.value

        #expect(service.state == .idle)
        #expect(recognizerFactory.makeCount == 0)
        #expect(audioEngine.startCount == 0)
    }

    @Test func deniedPermissionCanRecoverOnNextStart() async throws {
        let authorization = MockSpeechAuthorizationProvider()
        authorization.speechStatus = .denied
        let recognizerFactory = MockSpeechRecognizerFactory()
        let audioEngine = MockSpeechAudioEngine()
        let service = makeService(authorization, recognizerFactory, audioEngine)

        await #expect(throws: SpeechInputError.speechRecognitionPermissionDenied) {
            try await service.start()
        }
        #expect(service.state == .idle)

        authorization.speechStatus = .authorized
        try await service.start()

        #expect(service.state == .listening)
        #expect(service.lastError == nil)
        #expect(recognizerFactory.makeCount == 1)
        service.stop()
        recognizerFactory.recognizer.lastSession?.emit("finished", isFinal: true)
    }

    @Test func unavailableRecognizerReturnsToIdle() async {
        let authorization = MockSpeechAuthorizationProvider()
        let recognizerFactory = MockSpeechRecognizerFactory()
        recognizerFactory.recognizer.isAvailable = false
        let audioEngine = MockSpeechAudioEngine()
        let service = makeService(authorization, recognizerFactory, audioEngine)

        await #expect(throws: SpeechInputError.speechRecognizerUnavailable) {
            try await service.start()
        }

        #expect(service.state == .idle)
        #expect(service.lastError == .speechRecognizerUnavailable)
        #expect(recognizerFactory.makeCount == 1)
        #expect(audioEngine.startCount == 0)
    }

    @Test func audioEngineStartFailureCanRecoverOnRetry() async throws {
        let authorization = MockSpeechAuthorizationProvider()
        let recognizerFactory = MockSpeechRecognizerFactory()
        let audioEngine = MockSpeechAudioEngine()
        audioEngine.shouldFailStart = true
        let service = makeService(authorization, recognizerFactory, audioEngine)

        await #expect(throws: SpeechInputError.audioEngineStartFailed) {
            try await service.start()
        }

        #expect(service.state == .idle)
        #expect(service.lastError == .audioEngineStartFailed)
        #expect(audioEngine.startCount == 1)
        #expect(audioEngine.stopCount == 1)
        #expect(recognizerFactory.recognizer.lastSession?.cancelCount == 1)

        audioEngine.shouldFailStart = false
        try await service.start()

        #expect(service.state == .listening)
        #expect(service.lastError == nil)
        #expect(audioEngine.startCount == 2)
        service.stop()
        recognizerFactory.recognizer.lastSession?.emit("finished", isFinal: true)
    }

    @Test func recognitionFailureReturnsToIdleAndAllowsRestart() async throws {
        let authorization = MockSpeechAuthorizationProvider()
        let recognizerFactory = MockSpeechRecognizerFactory()
        let audioEngine = MockSpeechAudioEngine()
        let service = makeService(authorization, recognizerFactory, audioEngine)

        try await service.start()
        recognizerFactory.recognizer.lastSession?.emitFailure()

        #expect(service.state == .idle)
        #expect(service.lastError == .recognitionFailed)
        #expect(audioEngine.stopCount == 1)
        #expect(recognizerFactory.recognizer.lastSession?.cancelCount == 1)

        try await service.start()

        #expect(service.state == .listening)
        #expect(service.lastError == nil)
        #expect(recognizerFactory.recognizer.makeSessionCount == 2)
        service.stop()
        recognizerFactory.recognizer.lastSession?.emit("finished", isFinal: true)
    }

    @Test func finalTranscriptionEndsCaptureWithoutLeavingTheMicrophoneRunning() async throws {
        let authorization = MockSpeechAuthorizationProvider()
        let factory = MockSpeechRecognizerFactory()
        let engine = MockSpeechAudioEngine()
        let service = makeService(authorization, factory, engine)
        var states: [SpeechInputState] = []
        var text = ""
        service.onStateChange = { states.append($0) }
        service.onTranscription = { text = $0 }
        try await service.start()
        factory.recognizer.lastSession?.emit("final", isFinal: true)
        #expect(text == "final")
        #expect(service.state == .idle)
        #expect(engine.stopCount == 1)
        #expect(states == [.requestingPermission, .listening, .stopping, .idle])
    }

    @Test func immediateCancelInvalidatesLateTextAndErrorCallbacks() async throws {
        let authorization = MockSpeechAuthorizationProvider()
        let factory = MockSpeechRecognizerFactory()
        let engine = MockSpeechAudioEngine()
        let service = makeService(authorization, factory, engine)
        var texts: [String] = []
        var failures: [SpeechInputError] = []
        service.onTranscription = { texts.append($0) }
        service.onError = { failures.append($0) }
        try await service.start()
        let stale = factory.recognizer.lastSession
        service.cancel()
        service.cancel()
        stale?.emit("late", isFinal: true)
        stale?.emitFailure()
        #expect(texts.isEmpty)
        #expect(failures.isEmpty)
        #expect(service.state == .idle)
        #expect(engine.stopCount == 1)
        #expect(stale?.cancelCount == 1)
    }

    @Test func cancelDuringPermissionsIgnoresAuthorizationThatArrivesLater() async throws {
        let authorization = MockSpeechAuthorizationProvider()
        authorization.holdSpeechRequest = true
        let factory = MockSpeechRecognizerFactory()
        let engine = MockSpeechAudioEngine()
        let service = makeService(authorization, factory, engine)
        let pending = Task { try await service.start() }
        while authorization.pendingSpeechContinuation == nil { await Task.yield() }
        service.cancel()
        authorization.resolveSpeechRequest(.authorized)
        try await pending.value
        #expect(service.state == .idle)
        #expect(engine.startCount == 0)
        #expect(factory.makeCount == 0)
    }

    private func makeService(
        _ authorization: MockSpeechAuthorizationProvider,
        _ recognizerFactory: MockSpeechRecognizerFactory,
        _ audioEngine: MockSpeechAudioEngine
    ) -> SpeechInputService {
        SpeechInputService(
            authorizationProvider: authorization,
            recognizerFactory: recognizerFactory,
            audioEngine: audioEngine
        )
    }
}

@MainActor
final class MockSpeechAuthorizationProvider: SpeechAuthorizationProviding {
    var speechStatus: SpeechAuthorizationStatus = .authorized
    var microphoneStatus: SpeechAuthorizationStatus = .authorized
    var speechRequestCount = 0
    var microphoneRequestCount = 0
    var holdSpeechRequest = false
    var pendingSpeechContinuation: CheckedContinuation<SpeechAuthorizationStatus, Never>?

    func requestSpeechRecognitionAuthorization() async -> SpeechAuthorizationStatus {
        speechRequestCount += 1
        guard holdSpeechRequest else { return speechStatus }
        return await withCheckedContinuation { continuation in
            pendingSpeechContinuation = continuation
        }
    }

    func requestMicrophoneAuthorization() async -> SpeechAuthorizationStatus {
        microphoneRequestCount += 1
        return microphoneStatus
    }

    func resolveSpeechRequest(_ status: SpeechAuthorizationStatus) {
        let continuation = pendingSpeechContinuation
        pendingSpeechContinuation = nil
        continuation?.resume(returning: status)
    }
}

@MainActor
final class MockSpeechRecognizerFactory: SpeechRecognizerFactory {
    let recognizer = MockSpeechRecognizer()
    private(set) var makeCount = 0

    func makeRecognizer() -> (any SpeechRecognizerProviding)? {
        makeCount += 1
        return recognizer
    }
}

@MainActor
final class MockSpeechRecognizer: SpeechRecognizerProviding {
    var isAvailable = true
    private(set) var makeSessionCount = 0
    private(set) var lastSession: MockSpeechRecognitionSession?

    func makeSession(
        onTranscription: @escaping @MainActor @Sendable (String, Bool) -> Void,
        onFailure: @escaping @MainActor @Sendable () -> Void
    ) throws -> any SpeechRecognitionSession {
        makeSessionCount += 1
        let session = MockSpeechRecognitionSession(
            onTranscription: onTranscription,
            onFailure: onFailure
        )
        lastSession = session
        return session
    }
}

@MainActor
final class MockSpeechRecognitionSession: SpeechRecognitionSession {
    let audioBufferConsumer: any SpeechAudioBufferConsumer = MockSpeechAudioBufferConsumer()
    private let onTranscription: @MainActor @Sendable (String, Bool) -> Void
    private let onFailure: @MainActor @Sendable () -> Void
    private(set) var finishCount = 0
    private(set) var cancelCount = 0

    init(
        onTranscription: @escaping @MainActor @Sendable (String, Bool) -> Void,
        onFailure: @escaping @MainActor @Sendable () -> Void
    ) {
        self.onTranscription = onTranscription
        self.onFailure = onFailure
    }

    func emit(_ text: String, isFinal: Bool) {
        onTranscription(text, isFinal)
    }

    func emitFailure() {
        onFailure()
    }

    func finishAudio() {
        finishCount += 1
    }

    func cancel() {
        cancelCount += 1
    }
}

private struct MockSpeechAudioBufferConsumer: SpeechAudioBufferConsumer {
    func appendAudioBuffer(_ buffer: AVAudioPCMBuffer) {}
}

@MainActor
final class MockSpeechAudioEngine: SpeechAudioEngineDriving {
    var shouldFailStart = false
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var bufferConsumer: (any SpeechAudioBufferConsumer)?

    func start(bufferConsumer: any SpeechAudioBufferConsumer) throws {
        startCount += 1
        self.bufferConsumer = bufferConsumer
        if shouldFailStart {
            throw SpeechInputError.audioEngineStartFailed
        }
    }

    func stop() {
        stopCount += 1
        bufferConsumer = nil
    }
}
