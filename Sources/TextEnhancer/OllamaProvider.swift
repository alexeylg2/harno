import Foundation

/// Ollama через её собственный API (/api/chat), а не OpenAI-совместимый: только в нём можно задать размер
/// контекста (num_ctx). На движке llama.cpp (модели GGUF, Mac на Intel) контекст по умолчанию небольшой,
/// и длинный текст или база знаний молча обрезаются с начала — модель отвечает по куску, и этого никто не замечает.
/// Движок MLX на Apple Silicon (Ollama 0.40) длинный текст не обрезает и num_ctx просто игнорирует.
struct OllamaProvider: LLMProvider {
    var baseURL: String

    private func url(_ path: String) throws -> URL {
        let base = baseURL.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + path) else { throw LLMError.badURL }
        return url
    }

    private struct ModelList: Decodable {
        struct Model: Decodable { let name: String }
        let models: [Model]
    }

    /// Скачанные модели, кроме моделей для эмбеддингов: текст они не пишут.
    func listModels() async throws -> [String] {
        let (data, response) = try await URLSession.shared.data(from: try url("/api/tags"))
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw LLMError.http(http.statusCode, String(decoding: data, as: UTF8.self))
        }
        return try JSONDecoder().decode(ModelList.self, from: data).models.map(\.name)
            .filter { !$0.localizedCaseInsensitiveContains("embed") }
    }

    /// Модель «по умолчанию»: уже загруженная в память (не придётся ждать загрузки), иначе первая из скачанных.
    func resolveDefaultModel() async throws -> String {
        if let response = try? await URLSession.shared.data(from: url("/api/ps")),
           let loaded = try? JSONDecoder().decode(ModelList.self, from: response.0).models
               .first(where: { !$0.name.localizedCaseInsensitiveContains("embed") }) {
            return loaded.name
        }
        guard let first = try await listModels().first else { throw LLMError.noModel("Ollama") }
        return first
    }

    /// Контекст с запасом под ответ. Размеры ступенчатые: при каждой смене num_ctx Ollama перезагружает модель,
    /// поэтому обычные тексты всегда идут с одним и тем же размером. Кириллица — около 2,5 символа на токен.
    static func contextSize(system: String, user: String) -> Int {
        let prompt = Double(system.count + user.count) / 2.5
        let answer = Double(user.count) / 2.5 + 1024
        let needed = Int(prompt + answer)
        return needed <= 8192 ? 8192 : needed <= 32768 ? 32768 : 131_072
    }

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let model = request.model.isEmpty ? try await resolveDefaultModel() : request.model
                    let messages = [["role": "system", "content": request.system], ["role": "user", "content": request.user]]
                    let context = Self.contextSize(system: request.system, user: request.user)
                    // Размер контекста обязателен в обоих вариантах; think и temperature — необязательные:
                    // модель без «размышлений» на think может ответить 400, тогда повторяем без них.
                    let minimal: [String: Any] = ["model": model, "messages": messages, "stream": true,
                                                  "options": ["num_ctx": context]]
                    var full = minimal
                    full["options"] = ["num_ctx": context, "temperature": request.temperature]
                    if request.disableReasoning { full["think"] = false }

                    let endpoint = try url("/api/chat")
                    let bytes = try await HTTPStream.open(
                        try HTTPStream.jsonRequest(endpoint, headers: [:], body: full),
                        fallback: try HTTPStream.jsonRequest(endpoint, headers: [:], body: minimal)
                    )

                    var filter = ThinkTagFilter()
                    for try await line in bytes.lines {
                        guard let data = line.data(using: .utf8),
                              let chunk = try? JSONDecoder().decode(Chunk.self, from: data) else { continue }
                        if let error = chunk.error { throw LLMError.http(500, error) }
                        if let thinking = chunk.message?.thinking, !thinking.isEmpty { continuation.yield(.thinking) }
                        if let content = chunk.message?.content, !content.isEmpty {
                            let visible = filter.consume(content)
                            if filter.inThink { continuation.yield(.thinking) }
                            if !visible.isEmpty { continuation.yield(.text(visible)) }
                        }
                        if chunk.done == true { break }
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

    /// Строка потока: кусок ответа, признак конца или ошибка.
    private struct Chunk: Decodable {
        struct Message: Decodable { let content: String?; let thinking: String? }
        let message: Message?
        let done: Bool?
        let error: String?
    }
}
