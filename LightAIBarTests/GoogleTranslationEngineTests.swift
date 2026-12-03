import Foundation
import os
import Testing
@testable import LightAIBar

@Suite(.serialized)
struct GoogleTranslationEngineTests {
    init() {
        GoogleEndpointURLProtocol.reset()
    }

    @Test func testTranslateUsesAvailableChromeDictionaryEndpoint() async throws {
        let engine = makeEngine()

        let result = try await engine.translate(
            text: "hello world",
            from: .english,
            to: .simplifiedChinese
        )

        let request = try #require(GoogleEndpointURLProtocol.capturedRequest)
        let requestURL = try #require(request.url)
        let components = try #require(URLComponents(url: requestURL, resolvingAgainstBaseURL: false))
        let queryItems = Dictionary(
            uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
                item.value.map { (item.name, $0) }
            }
        )

        #expect(components.host == "clients5.google.com")
        #expect(components.path == "/translate_a/t")
        #expect(queryItems["client"] == "dict-chrome-ex")
        #expect(queryItems["sl"] == "en")
        #expect(queryItems["tl"] == "zh-CN")
        #expect(queryItems["q"] == "hello world")
        #expect(result.translatedText == "你好世界")
        #expect(result.detectedSourceLanguage == nil)
        #expect(result.engineType == .google)
    }

    @Test func testTranslateParsesAutoDetectedLanguageResponse() async throws {
        GoogleEndpointURLProtocol.configure(body: #"[["Hello","zh-TW"]]"#)
        let engine = makeEngine()

        let result = try await engine.translate(
            text: "你好",
            from: .auto,
            to: .english
        )

        #expect(result.translatedText == "Hello")
        #expect(result.detectedSourceLanguage == .traditionalChinese)
    }

    @Test func testTranslateRejectsInvalidResponseBodies() async {
        let invalidBodies = [
            "[]",
            #"[""]"#,
            "not JSON",
        ]

        for body in invalidBodies {
            GoogleEndpointURLProtocol.configure(body: body)
            let engine = makeEngine()

            do {
                _ = try await engine.translate(
                    text: "hello",
                    from: .english,
                    to: .simplifiedChinese
                )
                Issue.record("Expected \(body) to fail parsing")
            } catch {
                #expect(error as? EngineError == .parseError)
            }
        }
    }

    @Test func testTranslateSurfacesHTTPFailure() async {
        GoogleEndpointURLProtocol.configure(statusCode: 429, body: "rate limited")
        let engine = makeEngine()

        do {
            _ = try await engine.translate(
                text: "hello",
                from: .english,
                to: .simplifiedChinese
            )
            Issue.record("Expected HTTP 429 to fail")
        } catch {
            #expect(error as? EngineError == .apiError(429))
        }
    }

    private func makeEngine() -> GoogleTranslationEngine {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GoogleEndpointURLProtocol.self]
        return GoogleTranslationEngine(session: URLSession(configuration: configuration))
    }
}

private final class GoogleEndpointURLProtocol: URLProtocol, @unchecked Sendable {
    private static let requestLock = OSAllocatedUnfairLock<URLRequest?>(initialState: nil)
    private static let responseLock = OSAllocatedUnfairLock(
        initialState: StubResponse(
            statusCode: 200,
            body: #"["你好世界"]"#
        )
    )

    static var capturedRequest: URLRequest? {
        requestLock.withLock { $0 }
    }

    static func reset() {
        requestLock.withLock { $0 = nil }
        configure(body: #"["你好世界"]"#)
    }

    static func configure(statusCode: Int = 200, body: String) {
        responseLock.withLock {
            $0 = StubResponse(statusCode: statusCode, body: body)
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.requestLock.withLock { $0 = request }

        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let stub = Self.responseLock.withLock { $0 }
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: stub.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(stub.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private struct StubResponse: Sendable {
    let statusCode: Int
    let body: String
}
