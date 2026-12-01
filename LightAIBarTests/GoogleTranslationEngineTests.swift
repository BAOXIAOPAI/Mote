import Foundation
import os
import XCTest
@testable import LightAIBar

final class GoogleTranslationEngineTests: XCTestCase {
    override func setUp() {
        super.setUp()
        GoogleEndpointURLProtocol.reset()
    }

    func testTranslateUsesAvailableChromeDictionaryEndpoint() async throws {
        let engine = makeEngine()

        let result = try await engine.translate(
            text: "hello world",
            from: .english,
            to: .simplifiedChinese
        )

        let request = try XCTUnwrap(GoogleEndpointURLProtocol.capturedRequest)
        let requestURL = try XCTUnwrap(request.url)
        let components = try XCTUnwrap(URLComponents(url: requestURL, resolvingAgainstBaseURL: false))
        let queryItems = Dictionary(
            uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
                item.value.map { (item.name, $0) }
            }
        )

        XCTAssertEqual(components.host, "clients5.google.com")
        XCTAssertEqual(components.path, "/translate_a/t")
        XCTAssertEqual(queryItems["client"], "dict-chrome-ex")
        XCTAssertEqual(queryItems["sl"], "en")
        XCTAssertEqual(queryItems["tl"], "zh-CN")
        XCTAssertEqual(queryItems["q"], "hello world")
        XCTAssertEqual(result.translatedText, "你好世界")
        XCTAssertNil(result.detectedSourceLanguage)
        XCTAssertEqual(result.engineType, .google)
    }

    func testTranslateParsesAutoDetectedLanguageResponse() async throws {
        GoogleEndpointURLProtocol.configure(body: #"[["Hello","zh-TW"]]"#)
        let engine = makeEngine()

        let result = try await engine.translate(
            text: "你好",
            from: .auto,
            to: .english
        )

        XCTAssertEqual(result.translatedText, "Hello")
        XCTAssertEqual(result.detectedSourceLanguage, .traditionalChinese)
    }

    func testTranslateRejectsInvalidResponseBodies() async {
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
                XCTFail("Expected \(body) to fail parsing")
            } catch {
                XCTAssertEqual(error as? EngineError, .parseError)
            }
        }
    }

    func testTranslateSurfacesHTTPFailure() async {
        GoogleEndpointURLProtocol.configure(statusCode: 429, body: "rate limited")
        let engine = makeEngine()

        do {
            _ = try await engine.translate(
                text: "hello",
                from: .english,
                to: .simplifiedChinese
            )
            XCTFail("Expected HTTP 429 to fail")
        } catch {
            XCTAssertEqual(error as? EngineError, .apiError(429))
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
