import Foundation

/// Network-layer abstraction.
///
/// Exists so tests and the `--apitest` diagnostic can verify request construction, response
/// decoding and error mapping without reaching the real endpoint.
protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionTransport: HTTPTransport {
    let session: URLSession

    init(timeout: TimeInterval = 60) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.httpAdditionalHeaders = [:]
        session = URLSession(configuration: configuration)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AnthropicError.malformedResponse("not an HTTP response")
            }
            return (data, http)
        } catch let error as AnthropicError {
            throw error
        } catch {
            throw AnthropicError.network(error.localizedDescription)
        }
    }
}

enum AnthropicError: LocalizedError, Equatable {
    case missingKey
    case unauthorized
    case rateLimited(retryAfterSeconds: Int?)
    case overloaded
    case server(status: Int, message: String)
    case network(String)
    case malformedResponse(String)

    var errorDescription: String? {
        switch self {
        case .missingKey:
            return "No API key. Add one in Settings."
        case .unauthorized:
            return "The API key is invalid or expired (401)."
        case .rateLimited(let retryAfter):
            if let retryAfter {
                return "Rate limited (429). Try again in \(retryAfter) seconds."
            }
            return "Rate limited (429). Try again shortly."
        case .overloaded:
            return "The server is busy right now (529). Try again shortly."
        case .server(let status, let message):
            return "API error (\(status)): \(message)"
        case .network(let message):
            return "Network error: \(message)"
        case .malformedResponse(let message):
            return "Couldn't make sense of the response: \(message)"
        }
    }

    /// Is retrying meaningful? (Used to decide whether to show a "Try again" button.)
    var isRetryable: Bool {
        switch self {
        case .rateLimited, .overloaded, .network, .server:
            return true
        case .missingKey, .unauthorized, .malformedResponse:
            return false
        }
    }
}

/// Client for the Anthropic Messages API.
///
/// No third-party dependency — `URLSession` and `JSONSerialization` are enough.
struct AnthropicClient {
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let apiVersion = "2023-06-01"
    static let maxTokens = 400

    /// The language the summary is written in. The interface is English, so summaries are too,
    /// even though the transcripts may be in another language. Change this one constant to
    /// switch languages.
    static let summaryLanguage = "English"

    /// The summarizing instruction. Short, and focused on "what was done / where it was left".
    static let systemPrompt = """
        You will be given a trimmed record of a Claude Code session: the user's prompts, a few \
        of Claude's replies, and where available the recap Claude Code wrote itself.

        Your task: summarize what this session was about in **\(summaryLanguage)**, in 2-4 \
        sentences. Focus on what was being attempted, what was done, and where things were left.

        Rules:
        - Write only the summary; no lead-in sentence, no heading, no bullets, no markdown.
        - Invent nothing that is not in the record; if information is missing, keep it short.
        - Keep file names and technical terms exactly as they appear.
        - Do not address the reader; use third-person narration.
        """

    let transport: HTTPTransport

    init(transport: HTTPTransport = URLSessionTransport()) {
        self.transport = transport
    }

    /// Produces the summary. If the key is empty, **no request is sent at all**.
    func summarize(digest: SessionDigest, model: SummaryModel, apiKey: String?) async throws -> String {
        guard let apiKey, !apiKey.isEmpty else { throw AnthropicError.missingKey }

        let (data, response) = try await transport.send(
            try Self.makeRequest(digest: digest, model: model, apiKey: apiKey)
        )

        switch response.statusCode {
        case 200:
            return try Self.parseText(from: data)
        case 401, 403:
            throw AnthropicError.unauthorized
        case 429:
            let retryAfter = response.value(forHTTPHeaderField: "retry-after").flatMap(Int.init)
            throw AnthropicError.rateLimited(retryAfterSeconds: retryAfter)
        case 529:
            throw AnthropicError.overloaded
        default:
            throw AnthropicError.server(
                status: response.statusCode,
                message: Self.parseErrorMessage(from: data) ?? "no details"
            )
        }
    }

    // MARK: - Request

    static func makeRequest(
        digest: SessionDigest,
        model: SummaryModel,
        apiKey: String
    ) throws -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")

        let body: [String: Any] = [
            "model": model.rawValue,
            "max_tokens": maxTokens,
            "system": systemPrompt,
            "messages": [["role": "user", "content": digest.text]],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    // MARK: - Response

    static func parseText(from data: Data) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AnthropicError.malformedResponse("not JSON")
        }
        guard let blocks = object["content"] as? [[String: Any]] else {
            throw AnthropicError.malformedResponse("no content field")
        }

        let text = blocks
            .compactMap { block -> String? in
                guard block["type"] as? String == "text" else { return nil }
                return block["text"] as? String
            }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !text.isEmpty else {
            throw AnthropicError.malformedResponse("empty text block")
        }
        return text
    }

    static func parseErrorMessage(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = object["error"] as? [String: Any],
              let message = error["message"] as? String
        else { return nil }
        return message
    }
}
