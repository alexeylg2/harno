import Foundation

/// DeepL API — только перевод: системный промпт не нужен, нужен целевой язык (`LLMRequest.translationTarget`).
struct DeepLProvider: LLMProvider {
    var apiKey: String?

    private static let freeHost = "https://api-free.deepl.com", proHost = "https://api.deepl.com"

    /// Бесплатные ключи оканчиваются на «:fx»; если угадали неверно, DeepL ответит 403 — пробуем другой адрес.
    private var hosts: [String] {
        (apiKey ?? "").hasSuffix(":fx") ? [Self.freeHost, Self.proHost] : [Self.proHost, Self.freeHost]
    }

    private func key() throws -> String {
        guard let apiKey, !apiKey.isEmpty else { throw LLMError.noKey("DeepL") }
        return apiKey
    }

    /// Языковые коды DeepL: английский как целевой — только с регионом.
    static func code(_ language: String) -> String {
        switch language {
        case "en": return "EN-US"
        case "pt": return "PT-PT"
        default: return language.uppercased()
        }
    }

    /// Проверка ключа: «Использовано 12 345 из 500 000 символов».
    func usage() async throws -> String {
        let key = try key()
        struct Usage: Decodable { let character_count: Int; let character_limit: Int }
        var lastError: Error = LLMError.badURL
        for host in hosts {
            var request = URLRequest(url: URL(string: host + "/v2/usage")!)
            request.setValue("DeepL-Auth-Key \(key)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 403 { lastError = LLMError.http(403, String(decoding: data, as: UTF8.self)); continue }
            if status >= 400 { throw LLMError.http(status, String(decoding: data, as: UTF8.self)) }
            let usage = try JSONDecoder().decode(Usage.self, from: data)
            let format = IntegerFormatStyle<Int>().grouping(.automatic)
            return String(localized: "Использовано \(usage.character_count.formatted(format)) из \(usage.character_limit.formatted(format)) символов")
        }
        throw lastError
    }

    /// Моделей у DeepL нет — выбирать нечего.
    func listModels() async throws -> [String] { [] }

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let key = try key()
                    guard let target = request.translationTarget else {
                        throw LLMError.http(400, #"{"message": "DeepL умеет только переводить — выберите другую модель для этого стиля"}"#)
                    }
                    let minimal: [String: Any] = ["text": [request.user], "target_lang": Self.code(target)]
                    var full = minimal
                    full["preserve_formatting"] = true
                    full["model_type"] = "prefer_quality_optimized"

                    var lastError: Error = LLMError.badURL
                    for host in hosts {
                        let endpoint = URL(string: host + "/v2/translate")!
                        let headers = ["Authorization": "DeepL-Auth-Key \(key)"]
                        do {
                            let bytes = try await HTTPStream.open(
                                try HTTPStream.jsonRequest(endpoint, headers: headers, body: full),
                                fallback: try HTTPStream.jsonRequest(endpoint, headers: headers, body: minimal)
                            )
                            var data = Data()
                            for try await byte in bytes { data.append(byte) }
                            struct Response: Decodable { struct Item: Decodable { let text: String }; let translations: [Item] }
                            let text = try JSONDecoder().decode(Response.self, from: data).translations.map(\.text).joined()
                            continuation.yield(.text(text))
                            continuation.finish()
                            return
                        } catch LLMError.http(403, let body) {
                            lastError = LLMError.http(403, body) // возможно, ключ от другого тарифа
                        }
                    }
                    throw lastError
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
