import Foundation

/// Пробный период: первые `limit` запросов новой установки идут к Claude через посредник Harno (`worker/src/trial.js`),
/// без своего ключа — чтобы попробовать Harno до настройки модели. Посредник знает только случайный номер установки
/// и сколько запросов по нему сделано; тексты он передаёт Claude и не сохраняет.
enum Trial {
    static let limit = 100
    /// Модель пробного периода на самом деле выбирает посредник (`TRIAL_MODEL` в `worker/wrangler.toml`); здесь — для подписи.
    static let model = "claude-sonnet-5-5"

    /// Отладка: `--trial-url http://localhost:8787/trial` — посредник, запущенный через `wrangler dev`.
    static let base: URL = {
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "--trial-url"), args.indices.contains(index + 1),
           let url = URL(string: args[index + 1]) {
            return url
        }
        return URL(string: "https://harno-updates.alexeylg.workers.dev/trial")!
    }()

    /// Случайный номер установки. Лежит в Связке ключей, поэтому переустановка приложения не обнуляет пробный период.
    @MainActor static let installID: String = {
        if let saved = Keychain.get(account), !saved.isEmpty { return saved }
        let id = UUID().uuidString.lowercased()
        Keychain.set(id, for: account)
        return id
    }()

    private static let account = "harno-install"

    /// Сколько бесплатных запросов осталось — по данным посредника.
    @MainActor static func fetchRemaining() async throws -> Int {
        var request = URLRequest(url: base.appendingPathComponent("status"), timeoutInterval: 15)
        request.setValue(installID, forHTTPHeaderField: "x-harno-install")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw LLMError.http(http.statusCode, String(decoding: data, as: UTF8.self))
        }
        struct Status: Decodable { let remaining: Int }
        return try JSONDecoder().decode(Status.self, from: data).remaining
    }
}
