import Foundation

/// The Anthropic Notes backend: the native Messages API (`POST …/v1/messages`), non-streaming.
public struct AnthropicNotes: NotesBackend {
    public var address: String
    public var model: String
    public var apiKey: String?
    public var contextTokens: Int
    public var client: CloudClient

    public var name: String { "anthropic:\(model)" }
    public static let defaultModel = "claude-opus-5-5"

    public init(_ setup: BackendSetup<NotesBackendType>, session: URLSession = URLSession(configuration: .ephemeral)) {
        address = setup.address ?? "https://api.anthropic.com"
        model = setup.model ?? Self.defaultModel
        apiKey = setup.apiKey?.isEmpty == false ? setup.apiKey : nil
        contextTokens = setup.contextTokens
        client = CloudClient(backend: "Anthropic", session: session)
    }

    /// Accepts `host`, `host/v1` or the full `…/v1/messages`.
    var endpoint: URL? {
        var s = address.trimmingCharacters(in: .whitespaces)
        while s.hasSuffix("/") { s.removeLast() }
        for suffix in ["/messages", "/v1"] where s.hasSuffix(suffix) { s.removeLast(suffix.count) }
        guard let url = URL(string: s + "/v1/messages"), url.scheme?.hasPrefix("http") == true, url.host() != nil else { return nil }
        return url
    }

    public func complete(system: String, user: String) async throws -> String {
        guard let url = endpoint else { throw CloudError.badAddress(address) }
        guard let apiKey else { throw CloudError.invalidKey(backend: client.backend) }
        // 16k output fits long meeting notes and stays under a non-streaming request's timeout. On Claude's 5-series
        // models a refused request is retried server-side on a fallback model (`fallbacks: "default"`).
        var body: [String: Any] = ["model": model, "max_tokens": 16_000, "system": system, "messages": [["role": "user", "content": user]]]
        let fallbacks = Self.supportsFallbacks(model)
        if fallbacks { body["fallbacks"] = "default" }
        var request = URLRequest(url: url, timeoutInterval: 600)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        if fallbacks { request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data = try await client.send(request)
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        if json?["stop_reason"] as? String == "refusal" { throw NotesError.refused }
        guard let content = json?["content"] as? [[String: Any]] else { throw CloudError.badResponse(backend: client.backend) }
        let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw NotesError.empty }
        return text
    }

    /// Models that take the server-side `fallbacks` parameter.
    static func supportsFallbacks(_ model: String) -> Bool {
        ["claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5", "claude-fable-5-1", "claude-fable-5-2"].contains(model)
    }
}
