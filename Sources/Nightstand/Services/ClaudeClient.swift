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

/// The Claude models a book can be translated with, and what they cost per million tokens.
enum ClaudeModel: String, Codable, CaseIterable, Identifiable, Sendable {
    case opus = "claude-opus-5-5"
    case fable = "claude-fable-5-2"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .opus: "Claude Opus 5.5"
        case .fable: "Claude Fable 5.2"
        }
    }

    var inputPrice: Double { self == .fable ? 8 : 4 }
    var outputPrice: Double { self == .fable ? 40 : 20 }
    /// Writing to the five-minute cache costs 1.25 times the input price.
    var cacheWritePrice: Double { inputPrice * 1.25 }
    var cacheReadPrice: Double { 0.20 }
}

/// Tokens used by requests, so the cost so far can be shown.
struct TokenUsage: Codable, Hashable, Sendable {
    var input = 0
    var cacheWrite = 0
    var cacheRead = 0
    var output = 0

    static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(input: a.input + b.input, cacheWrite: a.cacheWrite + b.cacheWrite,
                   cacheRead: a.cacheRead + b.cacheRead, output: a.output + b.output)
    }

    func cost(_ model: ClaudeModel) -> Double {
        (Double(input) * model.inputPrice + Double(cacheWrite) * model.cacheWritePrice
            + Double(cacheRead) * model.cacheReadPrice + Double(output) * model.outputPrice) / 1_000_000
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
    func send(system: [SystemBlock], user: String, maxTokens: Int = 64000, effort: String = "high",
              schema: [String: Any]? = nil) async throws -> Reply {
        var body: [String: Any] = [
            "model": model.rawValue,
            "max_tokens": maxTokens,
            "stream": true,
            // If a safety check declines the request, Anthropic re-runs it on the model it recommends.
            "fallbacks": "default",
            "system": system.map { block -> [String: Any] in
                var entry: [String: Any] = ["type": "text", "text": block.text]
                if block.cached { entry["cache_control"] = ["type": "ephemeral"] }
                return entry
            },
            "messages": [["role": "user", "content": user]],
        ]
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
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")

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
        default: return Reply(text: text, usage: usage)
        }
    }

    /// Usage figures are cumulative, so the largest seen wins.
    private static func read(_ found: [String: Any], into usage: inout TokenUsage) {
        func value(_ key: String) -> Int { (found[key] as? Int) ?? 0 }
        usage.input = max(usage.input, value("input_tokens"))
        usage.cacheWrite = max(usage.cacheWrite, value("cache_creation_input_tokens"))
        usage.cacheRead = max(usage.cacheRead, value("cache_read_input_tokens"))
        usage.output = max(usage.output, value("output_tokens"))
    }

    private static func message(in data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? [String: Any] else { return nil }
        return error["message"] as? String
    }
}
