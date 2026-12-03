import Foundation

/// Провайдеры, между которыми переключается окно. LM Studio и Ollama — локальные, остальные — облачные.
/// Harno — пробный период: Claude через посредник Harno, без своего ключа (`Trial`).
/// Порядок случаев — порядок в списках: облачные первыми (ими пользуется большинство), локальные в конце.
enum ProviderID: String, Codable, CaseIterable, Identifiable {
    case chatGPT, anthropic, openAI, gemini, deepSeek, deepL, harno, lmStudio, ollama

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chatGPT: return "ChatGPT"
        case .lmStudio: return "LM Studio"
        case .ollama: return "Ollama"
        case .anthropic: return "Claude"
        case .openAI: return "OpenAI"
        case .gemini: return "Gemini"
        case .deepSeek: return "DeepSeek"
        case .deepL: return "DeepL"
        case .harno: return "Harno"
        }
    }

    var isCloud: Bool { self != .lmStudio && self != .ollama }

    /// DeepL умеет только переводить — он доступен лишь стилям-переводам.
    var translationOnly: Bool { self == .deepL }

    /// Mac с процессором Apple. Проверяем при запуске, а не при сборке: под Rosetta приложение работает как x86_64,
    /// но LM Studio на таком Mac запустится. На Intel ключа `hw.optional.arm64` нет.
    static let appleSilicon: Bool = {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
    }()

    /// LM Studio не работает на Mac с Intel — там его не показываем, вместо него Ollama.
    var isSupported: Bool { self != .lmStudio || Self.appleSilicon }

    /// Провайдеры, которые работают на этом Mac.
    static var supported: [ProviderID] { allCases.filter(\.isSupported) }

    /// Провайдеры, доступные стилю.
    static func available(forTranslation isTranslation: Bool) -> [ProviderID] {
        supported.filter { isTranslation || !$0.translationOnly }
    }

    /// Модель, если пользователь не выбрал другую. Для LM Studio — загруженная в память, для Ollama — загруженная
    /// или первая из скачанных.
    var defaultModel: String {
        switch self {
        case .lmStudio, .ollama: return ""
        case .chatGPT: return "" // первая из моделей, доступных аккаунту
        case .anthropic: return "claude-sonnet-5-5"
        case .openAI: return "gpt-6.1-sol"
        case .gemini: return "gemini-3.6-flash"
        case .deepSeek: return "deepseek-flash"
        case .deepL: return ""
        case .harno: return Trial.model
        }
    }

    /// Где получить API-ключ.
    var keyPage: URL? {
        switch self {
        case .lmStudio, .ollama, .harno, .chatGPT: return nil
        case .anthropic: return URL(string: "https://platform.claude.com/settings/keys")
        case .openAI: return URL(string: "https://platform.openai.com/api-keys")
        case .gemini: return URL(string: "https://aistudio.google.com/apikey")
        case .deepSeek: return URL(string: "https://platform.deepseek.com/api_keys")
        case .deepL: return URL(string: "https://www.deepl.com/your-account/keys")
        }
    }

    /// Откуда скачать локальный сервер — сразу файл .dmg. Для LM Studio это важно: на lmstudio.ai/download первой
    /// стоит кнопка LM Studio Bionic, а у этого агента нет сервера, к которому подключается Harno.
    var downloadURL: URL? {
        switch self {
        case .lmStudio: return URL(string: "https://lmstudio.ai/download/latest/darwin/arm64")
        case .ollama: return URL(string: "https://ollama.com/download/Ollama.dmg")
        default: return nil
        }
    }
}
