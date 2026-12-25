import Foundation

enum TranslationFailure: Error, Equatable, LocalizedError {
    case usageLimit
    case notEligible
    case refused(status: Int, detail: String)
    case streamEndedEarly
    case offline(String)
    case notInstalled(Language, Language)

    var errorDescription: String? {
        switch self {
        case .usageLimit:
            "The ChatGPT usage limit is reached. An app-specific limit can also apply."
        case .notEligible:
            "This ChatGPT account or workspace may not share its plan with apps."
        case .refused(let status, let detail):
            "OpenAI refused the request (HTTP \(status)). \(detail)".trimmingCharacters(in: .whitespaces)
        case .streamEndedEarly:
            "The connection closed before the translation was complete."
        case .offline(let detail):
            "Could not reach OpenAI. \(detail)"
        case .notInstalled(let source, let target):
            "Apple Translation is not downloaded for \(source.name) to \(target.name)."
        }
    }

    init(status: Int, body: Data) {
        let text = String(decoding: body, as: UTF8.self)
        if text.contains("usage_limit_exceeded") { self = .usageLimit; return }
        if text.contains("subscription_sharing_user_not_eligible") { self = .notEligible; return }
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let response = json["response"] as? [String: Any]
        let error = json["error"] as? [String: Any] ?? response?["error"] as? [String: Any] ?? [:]
        let incomplete = (response?["incomplete_details"] as? [String: Any])?["reason"]
        let detail = [error["code"], error["message"], incomplete, json["code"], json["message"], json["detail"]]
            .compactMap { $0 as? String }.first ?? ""
        self = .refused(status: status, detail: String(detail.prefix(200)))
    }
}

/// Reads the Responses API's event stream byte by byte.
///
/// Bytes rather than `URLSession`'s `lines`, which also breaks on separators that JSON allows
/// inside strings.
struct ResponsesStream {
    enum Event: Equatable {
        case delta(String)
        case completed(TokenUsage)
    }

    private var line: [UInt8] = []

    mutating func add(_ byte: UInt8) throws -> Event? {
        guard byte == 0x0A else {
            line.append(byte)
            return nil
        }
        defer { line.removeAll(keepingCapacity: true) }
        if line.last == 0x0D { line.removeLast() }
        return try Self.parse(line)
    }

    private static func parse(_ line: [UInt8]) throws -> Event? {
        let prefix = Array("data:".utf8)
        guard line.starts(with: prefix) else { return nil }
        let data = Data(line.dropFirst(prefix.count))
        guard let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        switch event["type"] as? String {
        case "response.output_text.delta":
            return (event["delta"] as? String).map(Event.delta)
        case "response.completed":
            return .completed(usage(event["response"] as? [String: Any] ?? [:]))
        case "response.failed", "response.incomplete", "error":
            throw TranslationFailure(status: 200, body: data)
        default:
            return nil
        }
    }

    private static func usage(_ response: [String: Any]) -> TokenUsage {
        let usage = response["usage"] as? [String: Any] ?? [:]
        func detail(_ group: String, _ key: String) -> Int {
            (usage[group] as? [String: Any])?[key] as? Int ?? 0
        }
        return TokenUsage(
            model: response["model"] as? String ?? "",
            inputTokens: usage["input_tokens"] as? Int ?? 0,
            cachedTokens: detail("input_tokens_details", "cached_tokens"),
            outputTokens: usage["output_tokens"] as? Int ?? 0,
            reasoningTokens: detail("output_tokens_details", "reasoning_tokens"))
    }
}
