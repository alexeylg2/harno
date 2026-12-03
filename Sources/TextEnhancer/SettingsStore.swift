import Foundation
import ServiceManagement

@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    private let defaults = UserDefaults.standard

    @Published var styles: [Style] { didSet { save(styles, "styles") } }
    @Published var serverURL: String { didSet { defaults.set(serverURL, forKey: "serverURL") } }
    /// Адрес сервера Ollama.
    @Published var ollamaURL: String { didSet { defaults.set(ollamaURL, forKey: "ollamaURL") } }
    /// Пустая строка — использовать модель, загруженную в LM Studio.
    @Published var model: String { didSet { defaults.set(model, forKey: "model") } }
    /// Провайдер для стилей, которые ещё не запускали (потом каждый стиль помнит свой).
    @Published var activeProvider: ProviderID { didSet { defaults.set(activeProvider.rawValue, forKey: "activeProvider") } }
    /// Выбранные модели облачных провайдеров и Ollama (ключ — ProviderID.rawValue); у LM Studio — своё поле `model`.
    @Published var cloudModels: [String: String] { didSet { save(cloudModels, "cloudModels") } }
    /// Меняется при сохранении API-ключа, чтобы интерфейс перечитал Связку ключей.
    @Published private(set) var keysRevision = 0
    /// Куда открыть настройки: вкладка и, для «Стилей», выбранный стиль. Не сохраняется.
    @Published var settingsTarget: SettingsTarget?
    @Published var hotKey: HotKeyCombo { didSet { save(hotKey, "hotKey"); onHotKeyChange?() } }
    /// Стиль, который горячая клавиша сразу применяет к выделенному тексту; nil — окно ждёт выбора стиля.
    @Published var defaultStyleID: Style.ID? {
        didSet { defaults.set(defaultStyleID?.uuidString, forKey: "defaultStyleID") }
    }
    @Published var theme: AppTheme { didSet { defaults.set(theme.rawValue, forKey: "theme"); onThemeChange?() } }
    /// Стиль-перевод обновляет результат сам, когда исходный текст правят в окне.
    @Published var autoTranslate: Bool { didSet { defaults.set(autoTranslate, forKey: "autoTranslate") } }
    @Published var updateNotifications: Bool { didSet { defaults.set(updateNotifications, forKey: "updateNotifications") } }
    @Published var historyEnabled: Bool { didSet { defaults.set(historyEnabled, forKey: "historyEnabled") } }
    @Published var showMenuBarIcon: Bool {
        didSet { defaults.set(showMenuBarIcon, forKey: "showMenuBarIcon"); onMenuBarIconChange?() }
    }
    @Published var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("Launch at login: \(error)")
            }
        }
    }

    /// Настроек ещё не было — новая установка: при запуске покажем знакомство.
    let isFirstLaunch: Bool

    var onHotKeyChange: (() -> Void)?
    var onMenuBarIconChange: (() -> Void)?
    var onThemeChange: (() -> Void)?

    private init() {
        let saved = Self.load([Style].self, "styles")
        isFirstLaunch = saved == nil
        // При первом запуске — стандартные стили на языке интерфейса; миграции нужны только старым настройкам.
        var styles = saved ?? Style.defaults
        // Добавляем стили, появившиеся в новых версиях, к уже сохранённому списку — один раз.
        let migrateStyles = saved != nil && defaults.integer(forKey: "stylesVersion") < 2
        if migrateStyles {
            // Старый промпт RU↔EN заменяем, только если пользователь его не редактировал.
            for index in styles.indices
            where styles[index].translation == nil && styles[index].prompt.hasPrefix(Style.legacyRuEnPromptPrefix) {
                styles[index].prompt = Style.translateRuEn.prompt
                styles[index].translation = Style.translateRuEn.translation
            }
            if !styles.contains(where: { $0.name == Style.translateRuUa.name }) {
                styles.append(Style.translateRuUa)
            }
        }
        self.styles = styles
        serverURL = defaults.string(forKey: "serverURL") ?? "http://localhost:1234"
        ollamaURL = defaults.string(forKey: "ollamaURL") ?? "http://localhost:11434"
        model = defaults.string(forKey: "model") ?? ""
        // Новая установка работает «из коробки» — через пробный период Harno. У прежних установок без явного выбора
        // остаётся LM Studio, как было: их тексты не уйдут в облако без спроса. На Mac с Intel LM Studio не работает —
        // там вместо него Harno: бесплатные запросы или, если они закончились, предложение подключить свою модель.
        let storedProvider = defaults.string(forKey: "activeProvider")
        activeProvider = storedProvider.flatMap(ProviderID.init(rawValue:))
            .flatMap { $0.translationOnly || !$0.isSupported ? nil : $0 }
            ?? (saved == nil || !ProviderID.lmStudio.isSupported ? .harno : .lmStudio)
        cloudModels = Self.load([String: String].self, "cloudModels") ?? [:]
        hotKey = Self.load(HotKeyCombo.self, "hotKey") ?? .default
        defaultStyleID = defaults.string(forKey: "defaultStyleID").flatMap(UUID.init(uuidString:))
        theme = defaults.string(forKey: "theme").flatMap(AppTheme.init(rawValue:)) ?? .system
        autoTranslate = defaults.object(forKey: "autoTranslate") as? Bool ?? true
        updateNotifications = defaults.object(forKey: "updateNotifications") as? Bool ?? true
        historyEnabled = defaults.object(forKey: "historyEnabled") as? Bool ?? true
        showMenuBarIcon = defaults.object(forKey: "showMenuBarIcon") as? Bool ?? true
        launchAtLogin = SMAppService.mainApp.status == .enabled

        // v3: пара из одинаковых языков бессмысленна — это односторонний перевод с автоопределением;
        // стилю-переводу с пустой заготовкой вместо промпта подставляем промпт-переводчик.
        let migrateV3 = saved != nil && defaults.integer(forKey: "stylesVersion") < 3
        if migrateV3 {
            for index in styles.indices {
                guard let pair = styles[index].translation else { continue }
                if pair.first == pair.second { styles[index].translation?.first = Language.auto }
                if styles[index].prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                    == "Опишите, что нужно сделать с текстом пользователя." {
                    styles[index].prompt = DefaultPrompts.translation["ru"]!
                }
            }
            self.styles = styles
        }

        if saved == nil || migrateStyles || migrateV3 { // didSet в init не срабатывает — сохраняем явно
            save(self.styles, "styles")
            defaults.set(3, forKey: "stylesVersion")
        }
        if saved == nil || (storedProvider != nil && storedProvider != activeProvider.rawValue) {
            defaults.set(activeProvider.rawValue, forKey: "activeProvider")
        }
        // Стили, которые на Mac с Intel запомнили LM Studio, возвращаем к модели по умолчанию.
        if !ProviderID.lmStudio.isSupported, self.styles.contains(where: { $0.provider == .lmStudio }) {
            for index in self.styles.indices where self.styles[index].provider == .lmStudio {
                self.styles[index].provider = nil
            }
            save(self.styles, "styles")
        }
    }

    func resetStyles() { styles = Style.defaults }

    /// Добавляет стандартные стили, которых нет в списке (по названию), выключенными — чтобы не занять чужие ⌘1–9.
    /// Возвращает, сколько добавлено.
    func addMissingDefaultStyles() -> Int {
        let missing = Style.defaults.filter { style in !styles.contains { $0.name == style.name } }
        styles += missing.map { var style = $0; style.disabled = true; return style }
        return missing.count
    }

    // MARK: - Включённые стили

    /// Столько стилей помещается на ⌘1…⌘9.
    static let maxEnabledStyles = 9

    /// Стили в окне — включённые, не больше девяти: у каждого своё сочетание ⌘1…⌘9.
    var enabledStyles: [Style] { Array(styles.filter(\.isEnabled).prefix(Self.maxEnabledStyles)) }

    /// Номер стиля в сочетании ⌘N; nil — стиль выключен.
    func shortcutNumber(for style: Style) -> Int? {
        enabledStyles.firstIndex { $0.id == style.id }.map { $0 + 1 }
    }

    var canEnableMoreStyles: Bool { styles.filter(\.isEnabled).count < Self.maxEnabledStyles }

    /// Стиль по умолчанию, если он ещё есть и включён: удалённый или выключенный стиль не срабатывает.
    var defaultStyle: Style? { enabledStyles.first { $0.id == defaultStyleID } }

    /// Включает стиль, если ещё есть свободное сочетание; false — все девять заняты.
    @discardableResult
    func setEnabled(_ enabled: Bool, forStyle id: Style.ID) -> Bool {
        guard let index = styles.firstIndex(where: { $0.id == id }) else { return false }
        if enabled, !styles[index].isEnabled, !canEnableMoreStyles { return false }
        styles[index].disabled = enabled ? nil : true
        return true
    }

    // MARK: - Провайдеры

    func model(for provider: ProviderID) -> String {
        if provider == .harno { return Trial.model }
        return provider == .lmStudio ? model : (cloudModels[provider.rawValue] ?? provider.defaultModel)
    }

    func setModel(_ value: String, for provider: ProviderID) {
        if provider == .lmStudio { model = value } else { cloudModels[provider.rawValue] = value }
    }

    /// Ключи, уже прочитанные из Связки ключей: окно спрашивает о них при каждой перерисовке,
    /// а каждое обращение к Связке ключей — лишняя работа (и запрос пароля у сборки с другой подписью).
    private var cachedKeys: [ProviderID: String] = [:]

    func apiKey(for provider: ProviderID) -> String {
        if let key = cachedKeys[provider] { return key }
        let key = Keychain.get(provider.rawValue) ?? ""
        cachedKeys[provider] = key
        return key
    }

    func setAPIKey(_ value: String, for provider: ProviderID) {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        Keychain.set(key, for: provider.rawValue)
        cachedKeys[provider] = key
        keysRevision += 1
    }

    /// Вход в ChatGPT выполнен или завершён: окна и настройки перерисовываются, как после смены ключа.
    func credentialsChanged() { keysRevision += 1 }

    /// Провайдер готов к работе: LM Studio — всегда, облачный — когда задан ключ, Harno — пока остались бесплатные запросы,
    /// ChatGPT — когда выполнен вход с разрешением расходовать план.
    func isConfigured(_ provider: ProviderID) -> Bool {
        if provider == .harno { return trialRemaining > 0 }
        if provider == .chatGPT { return ChatGPTAccount.shared.session?.hasPlanUsage == true }
        return !provider.isCloud || !apiKey(for: provider).isEmpty
    }

    /// Бесплатные запросы пробного периода. Точное число знает посредник; здесь — последнее, что он сообщил.
    @Published var trialRemaining: Int = UserDefaults.standard.object(forKey: "trialRemaining") as? Int ?? Trial.limit {
        didSet { defaults.set(trialRemaining, forKey: "trialRemaining") }
    }

    func refreshTrial() async {
        if let remaining = try? await Trial.fetchRemaining() { trialRemaining = remaining }
    }

    /// Провайдер стиля: последний, которым его запускали, иначе провайдер по умолчанию.
    /// Переводы, которые ещё не запускали, идут через DeepL, если у него есть ключ: он точнее и дешевле.
    /// DeepL у стиля без перевода не используется.
    func provider(for style: Style) -> ProviderID {
        guard let saved = style.provider, saved.isSupported, !saved.translationOnly || style.translation != nil else {
            return style.translation != nil && isConfigured(.deepL) ? .deepL : activeProvider
        }
        return saved
    }

    func setProvider(_ provider: ProviderID, forStyle id: Style.ID) {
        guard let index = styles.firstIndex(where: { $0.id == id }) else { return }
        styles[index].provider = provider
    }

    func makeProvider(_ id: ProviderID) -> LLMProvider {
        switch id {
        case .lmStudio: return OpenAICompatibleProvider(flavor: .lmStudio, baseURL: serverURL)
        case .ollama: return OllamaProvider(baseURL: ollamaURL)
        case .openAI: return OpenAICompatibleProvider(flavor: .openAI, baseURL: "https://api.openai.com", apiKey: apiKey(for: id))
        case .gemini: return OpenAICompatibleProvider(flavor: .gemini, baseURL: "https://generativelanguage.googleapis.com/v1beta/openai", apiKey: apiKey(for: id))
        case .deepSeek: return OpenAICompatibleProvider(flavor: .deepSeek, baseURL: "https://api.deepseek.com", apiKey: apiKey(for: id))
        case .anthropic: return AnthropicProvider(apiKey: apiKey(for: id))
        case .deepL: return DeepLProvider(apiKey: apiKey(for: id))
        case .chatGPT: return ChatGPTProvider()
        case .harno: return AnthropicProvider(base: Trial.base.appendingPathComponent("v1").absoluteString,
                                              trialInstall: Trial.installID)
        }
    }

    /// Подпись для окна: «Claude · claude-opus-5-5».
    func label(for provider: ProviderID) -> String {
        guard !provider.translationOnly else { return provider.title }
        if provider == .harno {
            return trialRemaining > 0
                ? String(localized: "Harno · быстрый старт, осталось \(trialRemaining)")
                : String(localized: "Harno · быстрый старт закончился")
        }
        let model = model(for: provider)
        if provider == .chatGPT, model.isEmpty { return String(localized: "ChatGPT · ваш план") }
        return provider.title + " · " + (model.isEmpty ? String(localized: "загруженная модель") : model)
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    private static func load<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

@MainActor
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()
    static let limit = 50

    @Published private(set) var items: [HistoryItem] = []

    /// У Harno папка прежняя, TextEnhancer; у тестовой копии (другой идентификатор) — своя, чтобы проверки
    /// не попадали в историю рабочего приложения.
    private let fileURL: URL = {
        let id = Bundle.main.bundleIdentifier ?? "com.alexeylg.TextEnhancer"
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(id == "com.alexeylg.TextEnhancer" ? "TextEnhancer" : id, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }()

    private init() {
        if let data = try? Data(contentsOf: fileURL),
           let items = try? JSONDecoder().decode([HistoryItem].self, from: data) {
            self.items = items
        }
    }

    /// `replacing` — запись, которую новая заменяет: автоперевод хранит только итог набора, а не каждую паузу.
    func add(_ item: HistoryItem, replacing old: HistoryItem.ID? = nil) {
        guard SettingsStore.shared.historyEnabled else { return }
        items.removeAll { $0.id == old }
        items.insert(item, at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
        persist()
    }

    func clear() {
        items.removeAll()
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: fileURL, options: .atomic) }
    }
}

/// Запрос открыть настройки на нужном месте — например, стиль-ответ, которому не хватает документов.
struct SettingsTarget: Equatable {
    var tab: String
    var styleID: Style.ID?
    /// Повторный запрос того же места тоже должен сработать.
    var id = UUID()
}
