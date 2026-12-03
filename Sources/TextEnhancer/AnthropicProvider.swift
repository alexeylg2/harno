import Foundation

/// Claude через Messages API (https://api.anthropic.com). Официального Swift SDK нет — запросы по HTTP.
struct AnthropicProvider: LLMProvider {
    var apiKey: String?
    var base = "https://api.anthropic.com/v1"
    /// Пробный период: вместо ключа — номер установки, ключ подставляет посредник Harno (`Trial`).
    var trialInstall: String?
    /// С этой версии temperature/top_p/top_k запрещены — их не отправляем.
    private static let apiVersion = "2026-10-21"
    /// Модели, которые принимают output_config.effort.
    private static let effortPrefixes = [
        "claude-fable", "claude-mythos", "claude-opus-5", "claude-sonnet-5", "claude-haiku-5",
        "claude-opus-4-6", "claude-opus-4-7", "claude-opus-4-8", "claude-sonnet-4-6",
    ]
    /// Модели с серверным переключением на другую модель при отказе классификатора.
    private static let fallbackModels: Set = ["claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5"]

    private func headers() throws -> [String: String] {
        if let trialInstall { return ["x-harno-install": trialInstall, "anthropic-version": Self.apiVersion] }
        guard let apiKey, !apiKey.isEmpty else { throw LLMError.noKey("Claude") }
        return ["x-api-key": apiKey, "anthropic-version": Self.apiVersion]
    }

    func listModels() async throws -> [String] {
        if trialInstall != nil { return [Trial.model] } // модель пробного периода выбирает посредник
        var request = URLRequest(url: URL(string: base + "/models?limit=100")!)
        for (name, value) in try headers() { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw LLMError.http(http.statusCode, String(decoding: data, as: UTF8.self))
        }
        struct List: Decodable { struct Model: Decodable { let id: String }; let data: [Model] }
        return try JSONDecoder().decode(List.self, from: data).data.map(\.id)
    }

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let model = request.model
                    let system: Any = request.cacheSystem
                        ? [["type": "text", "text": request.system, "cache_control": ["type": "ephemeral"]]]
                        : request.system
                    let minimal: [String: Any] = [
                        "model": model,
                        "max_tokens": 8192,
                        "stream": true,
                        "system": system,
                        "messages": [["role": "user", "content": request.user]],
                    ]
                    var full = minimal
                    full["max_tokens"] = 64000
                    var fullHeaders = try headers()
                    if trialInstall != nil, request.creative { fullHeaders["x-harno-creative"] = "1" }
                    // У Opus 5.5 размышления не отключаются — глубину задаёт effort.
                    if request.disableReasoning, Self.effortPrefixes.contains(where: model.hasPrefix) {
                        full["output_config"] = ["effort": "low"]
                    }
                    if Self.fallbackModels.contains(model) {
                        full["fallbacks"] = "default"
                        fullHeaders["anthropic-beta"] = "server-side-fallback-2026-07-01"
                    }
                    let endpoint = URL(string: base + "/messages")!
                    let bytes = try await HTTPStream.open(
                        try HTTPStream.jsonRequest(endpoint, headers: fullHeaders, body: full),
                        fallback: try HTTPStream.jsonRequest(endpoint, headers: fullHeaders.filter { $0.key != "anthropic-beta" },
                                                             body: minimal)
                    )

                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:"),
                              let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces).data(using: .utf8),
                              let event = try? JSONDecoder().decode(StreamEvent.self, from: data) else { continue }
                        switch event.type {
                        case "content_block_start" where event.content_block?.type == "thinking":
                            continuation.yield(.thinking)
                        case "content_block_delta":
                            if event.delta?.type == "thinking_delta" { continuation.yield(.thinking) }
                            if event.delta?.type == "text_delta", let text = event.delta?.text, !text.isEmpty {
                                continuation.yield(.text(text))
                            }
                        case "message_delta" where event.delta?.stop_reason == "refusal":
                            throw LLMError.refusal
                        case "error":
                            throw LLMError.http(500, String(decoding: data, as: UTF8.self))
                        case "message_stop":
                            continuation.finish()
                            return
                        default:
                            break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct StreamEvent: Decodable {
        struct Block: Decodable { let type: String }
        struct Delta: Decodable { let type: String?; let text: String?; let stop_reason: String? }
        let type: String
        let content_block: Block?
        let delta: Delta?
    }
}
