import XCTest
@testable import RisperTranscription

/// Serves a canned response for every request, in order, so tests can
/// simulate the whisper-server drifting into Hebrew without any network,
/// model, or AppKit dependency.
private final class StubURLProtocol: URLProtocol {
    static var responseQueue: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let text = StubURLProtocol.responseQueue.isEmpty ? "" : StubURLProtocol.responseQueue.removeFirst()
        let body = "{\"text\": \"\(text)\"}".data(using: .utf8)!
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!

        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class ASRClientGuardrailTests: XCTestCase {
    private func makeClient() -> ASRClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        return ASRClient(endpointURL: URL(string: "http://127.0.0.1:8178/inference")!, session: session)
    }

    private func makeRecording() throws -> RecordingResult {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        try Data([0x00]).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return RecordingResult(url: url, duration: 1.0, peakLevel: 0.5, averageLevel: 0.3)
    }

    func testRetriesOnceAndSucceedsWhenSecondAttemptIsEnglish() throws {
        StubURLProtocol.responseQueue = ["שלום", "Hello there"]
        let client = makeClient()
        let recording = try makeRecording()
        let expectation = expectation(description: "transcribe")

        client.transcribe(recording: recording, language: .english) { result in
            switch result {
            case .success(let text):
                XCTAssertEqual(text, "Hello there")
            case .failure(let error):
                XCTFail("expected success, got \(error)")
            }
            expectation.fulfill()
        }

        wait(for: [expectation], timeout: 5)
    }

    func testFailsClosedWhenBothAttemptsReturnHebrew() throws {
        StubURLProtocol.responseQueue = ["שלום", "שלום שוב"]
        let client = makeClient()
        let recording = try makeRecording()
        let expectation = expectation(description: "transcribe")

        client.transcribe(recording: recording, language: .english) { result in
            switch result {
            case .success(let text):
                XCTFail("expected failure, got success with \(text)")
            case .failure(let error):
                XCTAssertEqual(error as? ASRClientError, ASRClientError.wrongLanguageOutput)
            }
            expectation.fulfill()
        }

        wait(for: [expectation], timeout: 5)
    }

    func testHebrewOutputIsAcceptedWhenHebrewWasRequested() throws {
        StubURLProtocol.responseQueue = ["שלום"]
        let client = makeClient()
        let recording = try makeRecording()
        let expectation = expectation(description: "transcribe")

        client.transcribe(recording: recording, language: .hebrew) { result in
            switch result {
            case .success(let text):
                XCTAssertEqual(text, "שלום")
            case .failure(let error):
                XCTFail("expected success, got \(error)")
            }
            expectation.fulfill()
        }

        wait(for: [expectation], timeout: 5)
    }
}
