import Foundation

public enum ASRClientError: LocalizedError, Equatable {
    case invalidResponse
    case httpFailure(statusCode: Int)
    case responseDecodeFailed
    case emptyTranscript
    case wrongLanguageOutput

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "ASR returned an invalid response"
        case .httpFailure(let statusCode):
            return "ASR request failed with HTTP \(statusCode)"
        case .responseDecodeFailed:
            return "Unable to decode ASR response"
        case .emptyTranscript:
            return "ASR returned an empty transcript"
        case .wrongLanguageOutput:
            return "ASR returned text in an unexpected language"
        }
    }
}

public final class ASRClient {
    private struct InferenceResponse: Decodable {
        let text: String?
    }

    /// Number of times to send the same request when the model returns
    /// Hebrew script for a language that isn't Hebrew. The Ivrit.ai model is
    /// Hebrew-biased (see docs/language-auto-detect-research.md), so a
    /// forced English request can still drift into Hebrew; one retry filters
    /// out most one-off drift without hiding a systematic failure.
    private static let maxAttemptsForWrongLanguageOutput = 2

    private let endpointURL: URL
    private let session: URLSession

    public init(endpointURL: URL, session: URLSession = .shared) {
        self.endpointURL = endpointURL
        self.session = session
    }

    public func transcribe(
        recording: RecordingResult,
        language: DictationLanguage,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        performTranscription(recording: recording, language: language, attempt: 1, completion: completion)
    }

    private func performTranscription(
        recording: RecordingResult,
        language: DictationLanguage,
        attempt: Int,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        let audioData: Data

        do {
            audioData = try Data(contentsOf: recording.url)
        } catch {
            completion(.failure(error))
            return
        }

        let boundary = "RisperBoundary-\(UUID().uuidString)"
        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.multipartBody(
            audioData: audioData,
            filename: recording.url.lastPathComponent,
            language: language.whisperCode,
            // Only let the decoder retry at a higher temperature when the
            // language is auto-detected. For an explicitly forced language,
            // fallback passes let the Hebrew-biased Ivrit.ai model drift into
            // Hebrew even when English (or Hebrew) was pinned, so keep the
            // decode greedy/deterministic instead.
            temperatureIncrement: language == .auto ? "0.2" : "0.0",
            boundary: boundary
        )

        session.dataTask(with: request) { [weak self] data, response, error in
            if let error {
                completion(.failure(error))
                return
            }

            guard let httpResponse = response as? HTTPURLResponse,
                  let data else {
                completion(.failure(ASRClientError.invalidResponse))
                return
            }

            guard httpResponse.statusCode == 200 else {
                completion(.failure(ASRClientError.httpFailure(statusCode: httpResponse.statusCode)))
                return
            }

            do {
                let decoded = try JSONDecoder().decode(InferenceResponse.self, from: data)
                let cleanedTranscript = TranscriptCleaner.clean(decoded.text ?? "")

                guard !cleanedTranscript.isEmpty else {
                    completion(.failure(ASRClientError.emptyTranscript))
                    return
                }

                // The model is only expected to emit Hebrew script when
                // Hebrew was requested (explicitly, or via auto-detect on
                // Hebrew speech). If English was forced but Hebrew script
                // came back, the Ivrit.ai model drifted — never paste it.
                if language == .english, TranscriptCleaner.containsHebrew(cleanedTranscript) {
                    guard let self, attempt < Self.maxAttemptsForWrongLanguageOutput else {
                        completion(.failure(ASRClientError.wrongLanguageOutput))
                        return
                    }

                    self.performTranscription(
                        recording: recording,
                        language: language,
                        attempt: attempt + 1,
                        completion: completion
                    )
                    return
                }

                completion(.success(cleanedTranscript))
            } catch is DecodingError {
                completion(.failure(ASRClientError.responseDecodeFailed))
            } catch {
                completion(.failure(error))
            }
        }.resume()
    }

    private static func multipartBody(
        audioData: Data,
        filename: String,
        language: String,
        temperatureIncrement: String,
        boundary: String
    ) -> Data {
        var body = Data()

        body.appendUTF8("--\(boundary)\r\n")
        body.appendUTF8("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n")
        body.appendUTF8("Content-Type: audio/wav\r\n\r\n")
        body.append(audioData)
        body.appendUTF8("\r\n")

        appendField("language", value: language, boundary: boundary, to: &body)
        appendField("translate", value: "false", boundary: boundary, to: &body)
        appendField("no_timestamps", value: "true", boundary: boundary, to: &body)
        appendField("temperature", value: "0.0", boundary: boundary, to: &body)
        appendField("temperature_inc", value: temperatureIncrement, boundary: boundary, to: &body)
        appendField("response_format", value: "json", boundary: boundary, to: &body)

        body.appendUTF8("--\(boundary)--\r\n")
        return body
    }

    private static func appendField(_ name: String, value: String, boundary: String, to body: inout Data) {
        body.appendUTF8("--\(boundary)\r\n")
        body.appendUTF8("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
        body.appendUTF8("\(value)\r\n")
    }
}

private extension Data {
    mutating func appendUTF8(_ string: String) {
        append(Data(string.utf8))
    }
}
