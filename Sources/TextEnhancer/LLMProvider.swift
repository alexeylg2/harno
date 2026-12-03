import Foundation

enum LLMEvent {
    case thinking
    case text(String)
}

struct LLMRequest {
    var system: String
    var user: String
    var temperature: Double
    var model: String
    /// Просить модель не тратить время на «размышления»: каждый провайдер выражает это по-своему.
    var disableReasoning = true
    /// Для стилей-переводов: целевой язык («ru», «en»…). Нужен DeepL, у которого нет промпта.
    var translationTarget: String?
    /// Системный промпт большой и одинаковый от запроса к запросу (база знаний) — просить провайдера его кешировать.
    /// OpenAI и DeepSeek кешируют одинаковое начало запроса сами, Claude — по явной метке.
    var cacheSystem = false
    /// Творческий стиль («Колорит»). В пробном периоде посредник отвечает на него моделью посильнее (Sonnet).
    var creative = false
}

/// Общий интерфейс для локальных и облачных провайдеров.
protocol LLMProvider {
    func listModels() async throws -> [String]
    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMEvent, Error>
}

enum LLMError: LocalizedError {
    case badURL
    case http(Int, String)
    case noModel(String)
    case noKey(String)
    case refusal

    var errorDescription: String? {
        switch self {
        case .badURL: return String(localized: "Некорректный адрес сервера")
        case .http(let code, let body): return Self.describeHTTP(code, body)
        case .noModel(let provider): return String(localized: "В \(provider) нет ни одной модели. Скачайте модель или выберите её в настройках.")
        case .noKey(let provider): return String(localized: "Не задан API-ключ \(provider). Добавьте его в настройках → «Модели».")
        case .refusal: return String(localized: "Модель отказалась обрабатывать этот текст.")
        }
    }

    /// Провайдер не знает такой модели: её отключили или удалили. Claude, OpenAI и Gemini отвечают 404,
    /// DeepSeek — 400 со списком поддерживаемых моделей («…, but you passed X»).
    var isModelNotFound: Bool {
        guard case .http(let code, let body) = self else { return false }
        let text = body.lowercased()
        switch code {
        case 404: return text.contains("model")
        case 400: return ["but you passed", "model_not_found", "model not exist"].contains { text.contains($0) }
        default: return false
        }
    }

    private static func describeHTTP(_ code: Int, _ body: String) -> String {
        switch code {
        case 401, 403: return String(localized: "Неверный API-ключ или нет доступа (\(code)).")
        case 429: return String(localized: "Превышен лимит запросов или закончился баланс (429).")
        case 503: return String(localized: "Модель перегружена (503). Повторите позже или выберите другую модель.")
        case 456: return String(localized: "Исчерпан лимит символов DeepL на этот месяц (456).")
        default: break
        }
        // OpenAI, DeepSeek и Anthropic отдают ошибку как {"error": {"message": "…"}}, DeepL — как {"message": "…"},
        // Gemini — бывает и массивом [{"error": …}] (неверный ключ у него — 400, а не 401).
        struct Envelope: Decodable { struct Detail: Decodable { let message: String? }; let error: Detail?; let message: String? }
        let data = Data(body.utf8)
        let envelope = (try? JSONDecoder().decode(Envelope.self, from: data))
            ?? (try? JSONDecoder().decode([Envelope].self, from: data))?.first
        // Ollama — строкой: {"error": "model … not found"}.
        struct Plain: Decodable { let error: String }
        if let message = envelope?.error?.message ?? envelope?.message ?? (try? JSONDecoder().decode(Plain.self, from: data))?.error {
            return String(localized: "Ошибка \(code): \(String(message.prefix(300)))")
        }
        return String(localized: "Сервер ответил \(code): \(String(body.prefix(300)))")
    }
}

enum HTTPStream {
    static func open(_ request: URLRequest) async throws -> URLSession.AsyncBytes {
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            var text = ""
            for try await line in bytes.lines { text += line }
            throw LLMError.http(http.statusCode, text)
        }
        return bytes
    }

    /// Модели по-разному поддерживают необязательные параметры (temperature, reasoning_effort, effort…).
    /// Если сервер отверг запрос с ними (400), повторяем один раз без них.
    static func open(_ full: URLRequest, fallback minimal: URLRequest) async throws -> URLSession.AsyncBytes {
        do {
            return try await open(full)
        } catch LLMError.http(400, let body) {
            NSLog("Harno: 400 с необязательными параметрами, повторяем без них: %@", String(body.prefix(300)))
            return try await open(minimal)
        }
    }

    static func jsonRequest(_ url: URL, headers: [String: String], body: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
}

/// OpenAI-совместимый Chat Completions API: LM Studio, OpenAI, Gemini, DeepSeek.
struct OpenAICompatibleProvider: LLMProvider {
    enum Flavor {
        case lmStudio, openAI, gemini, deepSeek

        var title: String {
            switch self {
            case .lmStudio: return "LM Studio"
            case .openAI: return "OpenAI"
            case .gemini: return "Gemini"
            case .deepSeek: return "DeepSeek"
            }
        }
    }

    var flavor: Flavor
    var baseURL: String
    var apiKey: String?

    /// У DeepSeek и Gemini версия API уже входит в базовый адрес.
    private var pathPrefix: String { flavor == .lmStudio || flavor == .openAI ? "/v1" : "" }

    private func url(_ path: String) throws -> URL {
        let base = baseURL.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + pathPrefix + path) else { throw LLMError.badURL }
        return url
    }

    private func headers() throws -> [String: String] {
        guard flavor != .lmStudio else { return [:] }
        guard let apiKey, !apiKey.isEmpty else { throw LLMError.noKey(flavor.title) }
        return ["Authorization": "Bearer \(apiKey)"]
    }

    func listModels() async throws -> [String] {
        var request = URLRequest(url: try url("/models"))
        for (name, value) in try headers() { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw LLMError.http(http.statusCode, String(decoding: data, as: UTF8.self))
        }
        struct List: Decodable { struct Model: Decodable { let id: String }; let data: [Model] }
        let ids = try JSONDecoder().decode(List.self, from: data).data.map(\.id)
        switch flavor {
        case .lmStudio:
            return ids.filter { !$0.localizedCaseInsensitiveContains("embed") }
        case .openAI:
            // В списке OpenAI много моделей не для текста: картинки, речь, эмбеддинги.
            let excluded = ["audio", "realtime", "tts", "transcribe", "image", "embedding", "search", "moderation", "dall-e", "whisper"]
            return ids.filter { id in
                (id.hasPrefix("gpt-") || id.hasPrefix("chat-") || id.range(of: #"^o\d"#, options: .regularExpression) != nil)
                    && !excluded.contains { id.contains($0) }
            }.sorted()
        case .gemini:
            // Gemini отдаёт идентификаторы как models/gemini-…; картинки, речь, видео и эмбеддинги не нужны.
            let excluded = ["image", "embedding", "tts", "audio", "live", "omni", "robotics", "computer-use", "customtools"]
            return ids.map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }
                .filter { id in id.hasPrefix("gemini-") && !excluded.contains { id.contains($0) } }
                .sorted()
        case .deepSeek:
            return ids.sorted()
        }
    }

    /// LM Studio: модель, уже загруженная в память (REST API v0), иначе первая из списка.
    func resolveDefaultModel() async throws -> String {
        struct List: Decodable { struct Model: Decodable { let id: String; let type: String?; let state: String? }; let data: [Model] }
        let base = baseURL.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let v0 = URL(string: base + "/api/v0/models"),
           let (data, _) = try? await URLSession.shared.data(from: v0),
           let list = try? JSONDecoder().decode(List.self, from: data) {
            let llms = list.data.filter { $0.type == nil || $0.type == "llm" || $0.type == "vlm" }
            if let loaded = llms.first(where: { $0.state == "loaded" }) ?? llms.first { return loaded.id }
        }
        guard let first = try await listModels().first else { throw LLMError.noModel("LM Studio") }
        return first
    }

    /// Необязательные параметры для конкретного провайдера.
    private func optionalParameters(_ request: LLMRequest) -> [String: Any] {
        switch flavor {
        case .lmStudio:
            // Qwen3.6 игнорирует /no_think, но понимает reasoning_effort = none.
            var params: [String: Any] = ["temperature": request.temperature]
            if request.disableReasoning { params["reasoning_effort"] = "none" }
            return params
        case .openAI:
            // Модели GPT-6 — reasoning-модели: свою temperature не принимают, а «none» есть не у всех.
            return request.disableReasoning ? ["reasoning_effort": "low"] : [:]
        case .gemini:
            // Gemini 3 рассчитаны на temperature 1.0 (ниже — риск зацикливания), а размышления у них не отключаются
            // полностью. minimal принимают не все (gemini-3.8-flash отвечает 400), low — все.
            return request.disableReasoning ? ["reasoning_effort": "low"] : [:]
        case .deepSeek:
            var params: [String: Any] = ["temperature": request.temperature]
            if request.disableReasoning { params["thinking"] = ["type": "disabled"] }
            return params
        }
    }

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var model = request.model
                    if model.isEmpty, flavor == .lmStudio { model = try await resolveDefaultModel() }
                    let minimal: [String: Any] = [
                        "model": model,
                        "stream": true,
                        "messages": [
                            ["role": "system", "content": request.system],
                            ["role": "user", "content": request.user],
                        ],
                    ]
                    let full = minimal.merging(optionalParameters(request)) { current, _ in current }
                    let endpoint = try url("/chat/completions")
                    let headers = try headers()
                    let bytes = try await HTTPStream.open(
                        try HTTPStream.jsonRequest(endpoint, headers: headers, body: full),
                        fallback: try HTTPStream.jsonRequest(endpoint, headers: headers, body: minimal)
                    )

                    var filter = ThinkTagFilter()
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let data = payload.data(using: .utf8),
                              let chunk = try? JSONDecoder().decode(StreamChunk.self, from: data),
                              let delta = chunk.choices.first?.delta else { continue }
                        if let reasoning = delta.reasoning_content ?? delta.reasoning, !reasoning.isEmpty {
                            continuation.yield(.thinking)
                        }
                        if let content = delta.content, !content.isEmpty {
                            let visible = filter.consume(content)
                            if filter.inThink { continuation.yield(.thinking) }
                            if !visible.isEmpty { continuation.yield(.text(visible)) }
                        }
                    }
                    let rest = filter.flush()
                    if !rest.isEmpty { continuation.yield(.text(rest)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct StreamChunk: Decodable {
        struct Choice: Decodable { let delta: Delta? }
        struct Delta: Decodable { let content: String?; let reasoning_content: String?; let reasoning: String? }
        let choices: [Choice]
    }
}

/// Вырезает блоки <think>…</think> из потока, даже если теги разорваны между чанками.
struct ThinkTagFilter {
    private(set) var inThink = false
    private var buffer = ""
    private static let open = "<think>", close = "</think>"

    mutating func consume(_ chunk: String) -> String {
        buffer += chunk
        var output = ""
        while true {
            if inThink {
                if let range = buffer.range(of: Self.close) {
                    buffer = String(buffer[range.upperBound...])
                    inThink = false
                } else {
                    buffer = String(buffer.suffix(Self.close.count - 1))
                    return output
                }
            } else {
                if let range = buffer.range(of: Self.open) {
                    output += buffer[..<range.lowerBound]
                    buffer = String(buffer[range.upperBound...])
                    inThink = true
                } else {
                    let keep = Self.partialTagSuffixLength(buffer)
                    output += buffer.dropLast(keep)
                    buffer = String(buffer.suffix(keep))
                    return output
                }
            }
        }
    }

    mutating func flush() -> String {
        defer { buffer = "" }
        return inThink ? "" : buffer
    }

    private static func partialTagSuffixLength(_ text: String) -> Int {
        for length in stride(from: min(open.count - 1, text.count), through: 1, by: -1)
        where open.hasPrefix(text.suffix(length)) {
            return length
        }
        return 0
    }
}
