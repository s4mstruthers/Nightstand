import Foundation
import Security

/// The Anthropic API key, kept in the login keychain rather than in Nightstand's settings.
enum APIKeyStore {
    private static let service = "Nightstand Anthropic API key"
    private static let account = "anthropic"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func load() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty
        else { return nil }
        return key
    }

    static var hasKey: Bool { load() != nil }

    /// Saves the key, or removes it when `key` is empty.
    @discardableResult
    static func save(_ key: String) -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        SecItemDelete(query as CFDictionary)
        guard !key.isEmpty else { return true }
        var item = query
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

/// The Claude models a book can be translated with, from the best to the cheapest, and what they cost.
enum ClaudeModel: String, Codable, CaseIterable, Identifiable, Sendable {
    case opus = "claude-opus-5-5"
    case sonnet = "claude-sonnet-5-5"
    case haiku = "claude-haiku-5-5"

    var id: String { rawValue }

    /// A model saved by an earlier version that is no longer offered reads as Opus.
    init(from decoder: Decoder) throws {
        self = ClaudeModel(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .opus
    }

    var label: String {
        switch self {
        case .opus: "Claude Opus 5.5"
        case .sonnet: "Claude Sonnet 5.5"
        case .haiku: "Claude Haiku 5.5"
        }
    }

    /// Whether Anthropic can re-run a request another model declined. Haiku has no fallback, and the
    /// request is rejected if it asks for one.
    var hasFallback: Bool { self != .haiku }

    /// US dollars per million tokens of input and output. Haiku costs more once a request is over
    /// 100,000 tokens, as one carrying a whole book usually is.
    func prices(promptTokens: Int) -> (input: Double, output: Double) {
        switch self {
        case .opus: (4, 20)
        case .sonnet: (2, 10)
        case .haiku: promptTokens > 100_000 ? (0.50, 2.50) : (0.10, 0.50)
        }
    }

    /// The longest book, in tokens, that goes whole with every passage. Each request reads the book back
    /// from the cache, so beyond this a long stretch around the passage costs less. Haiku's price goes up
    /// fivefold for a request over 100,000 tokens, so its requests are kept under that.
    var wholeBookTokens: Int { self == .haiku ? 64_000 : 200_000 }

    /// How much of a longer book goes with each passage, in tokens.
    var stretchTokens: Int { self == .haiku ? 64_000 : 120_000 }

    /// What one request cost. Writing to the five-minute cache costs 1.25 times the input price; reading
    /// from it a twentieth (Opus, Sonnet) or a tenth (Haiku).
    func cost(of usage: TokenUsage) -> Double {
        let prompt = usage.input + usage.cacheWrite + usage.cacheRead
        let (input, output) = prices(promptTokens: prompt)
        let read = input * (self == .haiku ? 0.1 : 0.05)
        return (Double(usage.input) * input + Double(usage.cacheWrite) * input * 1.25
            + Double(usage.cacheRead) * read + Double(usage.output) * output) / 1_000_000
    }
}

/// Tokens used by requests, and what they cost, so the cost so far can be shown.
struct TokenUsage: Codable, Hashable, Sendable {
    var input = 0
    var cacheWrite = 0
    var cacheRead = 0
    var output = 0
    /// How much of `output` was thinking, where Anthropic says, and how many requests these tokens are from:
    /// kept with a translation so its cost can be understood afterwards.
    var thinking = 0
    var requests = 0
    /// US dollars, worked out for each request as it finishes, since a request's price can depend on its size.
    var dollars: Double = 0

    init(input: Int = 0, cacheWrite: Int = 0, cacheRead: Int = 0, output: Int = 0, thinking: Int = 0,
         requests: Int = 0, dollars: Double = 0) {
        self.input = input
        self.cacheWrite = cacheWrite
        self.cacheRead = cacheRead
        self.output = output
        self.thinking = thinking
        self.requests = requests
        self.dollars = dollars
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        input = try container.decodeIfPresent(Int.self, forKey: .input) ?? 0
        cacheWrite = try container.decodeIfPresent(Int.self, forKey: .cacheWrite) ?? 0
        cacheRead = try container.decodeIfPresent(Int.self, forKey: .cacheRead) ?? 0
        output = try container.decodeIfPresent(Int.self, forKey: .output) ?? 0
        thinking = try container.decodeIfPresent(Int.self, forKey: .thinking) ?? 0
        requests = try container.decodeIfPresent(Int.self, forKey: .requests) ?? 0
        dollars = try container.decodeIfPresent(Double.self, forKey: .dollars) ?? 0
    }

    static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(input: a.input + b.input, cacheWrite: a.cacheWrite + b.cacheWrite,
                   cacheRead: a.cacheRead + b.cacheRead, output: a.output + b.output,
                   thinking: a.thinking + b.thinking, requests: a.requests + b.requests,
                   dollars: a.dollars + b.dollars)
    }
}

/// A minimal client for the Claude Messages API. Swift has no official Anthropic SDK, so this speaks the
/// HTTP API directly: requests are streamed, so long replies don't hit a timeout.
struct ClaudeClient: Sendable {
    enum Failure: LocalizedError, Equatable {
        case noKey
        case invalidKey
        case refused
        case truncated
        case server(String)

        var errorDescription: String? {
            switch self {
            case .noKey: "Add your Anthropic API key in Settings → Translation first."
            case .invalidKey: "Anthropic didn't accept the API key. Check it in Settings → Translation."
            case .refused: "Claude declined to translate this passage."
            case .truncated: "The reply was too long and was cut off."
            case .server(let message): message
            }
        }
    }

    /// A block of the system prompt. `cached` puts a cache breakpoint after it.
    struct SystemBlock: Sendable {
        var text: String
        var cached = false
    }

    struct Reply: Sendable {
        var text: String
        var usage: TokenUsage
    }

    let key: String
    let model: ClaudeModel
    var endpoint = URL(string: "https://api.anthropic.com")!

    /// Sends one request and returns the text of the reply. Busy and rate-limited responses are retried.
    /// `schema` asks for JSON matching it.
    func send(system: [SystemBlock], user: String, maxTokens: Int = 64000, effort: String = "medium",
              schema: [String: Any]? = nil) async throws -> Reply {
        var body: [String: Any] = [
            "model": model.rawValue,
            "max_tokens": maxTokens,
            "stream": true,
            "system": system.map { block -> [String: Any] in
                var entry: [String: Any] = ["type": "text", "text": block.text]
                if block.cached { entry["cache_control"] = ["type": "ephemeral"] }
                return entry
            },
            "messages": [["role": "user", "content": user]],
        ]
        // If a safety check declines the request, Anthropic re-runs it on the model it recommends.
        if model.hasFallback { body["fallbacks"] = "default" }
        var outputConfig: [String: Any] = ["effort": effort]
        if let schema { outputConfig["format"] = ["type": "json_schema", "schema": schema] }
        body["output_config"] = outputConfig
        let payload = try JSONSerialization.data(withJSONObject: body)

        var attempt = 0
        while true {
            do {
                return try await stream(payload)
            } catch let error as Retry {
                attempt += 1
                guard attempt <= 6 else { throw Failure.server(error.message) }
                let wait = error.after ?? min(60, pow(2, Double(attempt)))
                try await Task.sleep(for: .seconds(wait))
            } catch let error as URLError where [.timedOut, .networkConnectionLost, .notConnectedToInternet,
                                                 .cannotConnectToHost].contains(error.code) {
                attempt += 1
                guard attempt <= 6 else { throw error }
                try await Task.sleep(for: .seconds(min(60, pow(2, Double(attempt)))))
            }
        }
    }

    /// Checks the key without spending anything, by listing the models it can use.
    func check() async throws {
        var request = URLRequest(url: endpoint.appending(path: "v1/models"))
        headers(&request)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 { throw Failure.invalidKey }
        guard status == 200 else { throw Failure.server(Self.message(in: data) ?? "Anthropic replied with error \(status).") }
    }

    /// How many tokens this model counts in a text. Counting is free.
    func countTokens(in text: String) async throws -> Int {
        var request = URLRequest(url: endpoint.appending(path: "v1/messages/count_tokens"))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model.rawValue,
            "messages": [["role": "user", "content": text]],
        ] as [String: Any])
        headers(&request)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = json["input_tokens"] as? Int
        else { throw Failure.server(Self.message(in: data) ?? "Anthropic replied with error \(status).") }
        return tokens
    }

    // MARK: Streaming

    private struct Retry: Error {
        var message: String
        var after: Double?
    }

    private func headers(_ request: inout URLRequest) {
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
    }

    private func stream(_ payload: Data) async throws -> Reply {
        var request = URLRequest(url: endpoint.appending(path: "v1/messages"))
        request.httpMethod = "POST"
        request.httpBody = payload
        request.timeoutInterval = 600
        headers(&request)
        if model.hasFallback {
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        }

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            let message = Self.message(in: data) ?? "Anthropic replied with error \(status)."
            switch status {
            case 401, 403: throw Failure.invalidKey
            case 408, 409, 429, 500...599:
                let after = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "retry-after").flatMap(Double.init)
                throw Retry(message: message, after: after)
            default: throw Failure.server(message)
            }
        }

        var text = ""
        var usage = TokenUsage()
        var textBlocks = Set<Int>()
        var stopReason: String?
        for try await line in bytes.lines {
            guard line.hasPrefix("data:"),
                  let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces).data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = event["type"] as? String else { continue }
            switch type {
            case "message_start":
                if let found = (event["message"] as? [String: Any])?["usage"] as? [String: Any] {
                    Self.read(found, into: &usage)
                }
            case "content_block_start":
                guard let index = event["index"] as? Int,
                      let block = event["content_block"] as? [String: Any] else { break }
                switch block["type"] as? String {
                case "text": textBlocks.insert(index)
                // Another model took over after a safety check declined: what came before is discarded.
                case "fallback": text = ""
                default: break
                }
            case "content_block_delta":
                guard let index = event["index"] as? Int, textBlocks.contains(index),
                      let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                      let piece = delta["text"] as? String else { break }
                text += piece
            case "message_delta":
                if let reason = (event["delta"] as? [String: Any])?["stop_reason"] as? String { stopReason = reason }
                if let found = event["usage"] as? [String: Any] { Self.read(found, into: &usage) }
            case "error":
                let error = event["error"] as? [String: Any]
                let message = error?["message"] as? String ?? "The connection to Anthropic failed."
                if ["overloaded_error", "rate_limit_error", "api_error"].contains(error?["type"] as? String ?? "") {
                    throw Retry(message: message, after: nil)
                }
                throw Failure.server(message)
            default:
                break
            }
        }
        switch stopReason {
        case "refusal": throw Failure.refused
        case "max_tokens": throw Failure.truncated
        case nil: throw Retry(message: "The reply from Anthropic stopped part way.", after: nil)
        default:
            usage.requests = 1
            usage.dollars = model.cost(of: usage)
            return Reply(text: text, usage: usage)
        }
    }

    /// Usage figures are cumulative, so the largest seen wins.
    private static func read(_ found: [String: Any], into usage: inout TokenUsage) {
        func value(_ key: String) -> Int { (found[key] as? Int) ?? 0 }
        usage.input = max(usage.input, value("input_tokens"))
        usage.cacheWrite = max(usage.cacheWrite, value("cache_creation_input_tokens"))
        usage.cacheRead = max(usage.cacheRead, value("cache_read_input_tokens"))
        usage.output = max(usage.output, value("output_tokens"))
        if let details = found["output_tokens_details"] as? [String: Any], let thinking = details["thinking_tokens"] as? Int {
            usage.thinking = max(usage.thinking, thinking)
        }
    }

    private static func message(in data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? [String: Any] else { return nil }
        return error["message"] as? String
    }
}
