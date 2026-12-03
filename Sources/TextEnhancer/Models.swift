import Foundation

struct Style: Codable, Identifiable, Equatable, Hashable {
    var id = UUID()
    var name: String
    var prompt: String
    /// Не используется: температура задаётся типом стиля (`autoTemperature`). Поле осталось, чтобы старые версии
    /// приложения читали сохранённые и экспортированные стили.
    var temperature: Double = 0.4
    /// Для стилей-переводов: пара языков. Направление выбирается по языку исходника,
    /// а в промпт вместо {язык} подставляется целевой язык.
    var translation: TranslationPair?
    /// Последний провайдер, которым запускали стиль; nil — провайдер по умолчанию.
    var provider: ProviderID?
    /// Для стилей-ответов: документы, по которым модель отвечает клиенту.
    var knowledge: KnowledgeBase?
    /// Выключенный стиль не показывается в окне и не занимает ⌘1–9. nil — включён: так читаются старые настройки.
    var disabled: Bool?
    /// Творческий стиль («Колорит»): температура выше, чтобы ответы были живее и разнообразнее.
    var creative: Bool?

    var isReply: Bool { knowledge != nil }
    var isEnabled: Bool { disabled != true }

    /// Температура по типу стиля: переводу важна точность, ответу — факты, переписыванию — живая формулировка.
    /// Её принимают только LM Studio и DeepSeek; Claude, OpenAI и DeepL работают без неё.
    var autoTemperature: Double { translation != nil ? 0.2 : isReply ? 0.3 : creative == true ? 0.9 : 0.4 }
}

/// База знаний стиля-ответа. Файлы не копируются: их текст перечитывается при каждом запуске,
/// поэтому правки в документах сразу попадают в ответы.
struct KnowledgeBase: Codable, Equatable, Hashable {
    /// Полные пути к файлам и папкам. Из папки берутся все документы, включая вложенные папки.
    var files: [String] = []
    /// Как пользователь подписан в чатах, через запятую, — чтобы отличать его реплики от реплик клиента.
    var myNames = ""
    /// Язык ответа: код из `replyLanguages` («uk», «en», …) или nil — на языке сообщения клиента.
    var replyLanguage: String?

    /// Те же языки, что у переводов: клиенты пишут на разных языках, а отвечать нужно на одном.
    static let replyLanguages = Language.codes
}

struct TranslationPair: Codable, Equatable, Hashable {
    /// Если исходник на этом языке — переводим на `second`, иначе — на него.
    /// `Language.auto` — односторонний перевод: текст на любом языке переводится на `second`.
    var first: String
    var second: String

    var isOneWay: Bool { first == Language.auto || first == second }
}

enum Language {
    /// Вместо языка 1: язык исходника не важен, модель (или DeepL) определит его сама.
    static let auto = "auto"

    /// Языки перевода.
    static let codes = ["ru", "uk", "en", "de", "fr", "es", "it", "pl"]

    /// «Домашний» язык для перевода с английского: язык интерфейса, а для русского и английского — украинский.
    static var home: String {
        let interface = Bundle.main.preferredLocalizations.first ?? "en"
        return ["de", "fr", "es"].contains(interface) ? interface : "uk"
    }

    /// Название для интерфейса — на языке интерфейса и с заглавной буквы: «Английский», «English».
    static func displayName(_ code: String) -> String {
        if code == auto { return String(localized: "Автоопределение") }
        let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        let name = locale.localizedString(forLanguageCode: code) ?? code
        return name.prefix(1).uppercased(with: locale) + name.dropFirst()
    }

    /// Название для промпта на языке `promptLanguage`: «английский» (ru), «англійська» (uk), «English» (en).
    static func name(_ code: String, in promptLanguage: String = "ru") -> String {
        Locale(identifier: promptLanguage).localizedString(forLanguageCode: code) ?? code
    }
}

struct HotKeyCombo: Codable, Equatable {
    var keyCode: UInt32
    /// Carbon-модификаторы (cmdKey, optionKey, controlKey, shiftKey).
    var modifiers: UInt32
    var display: String

    /// ⌘T — нажимается левой рукой сразу после ⌘A. Перехватывает ⌘T («новая вкладка») во всех приложениях.
    static let `default` = HotKeyCombo(keyCode: 17, modifiers: 256, display: "⌘T") // kVK_ANSI_T, cmdKey
}

struct HistoryItem: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var styleName: String
    /// Провайдер и модель, например «Claude · claude-opus-5-5» (нет у записей до версии 0.3).
    var model: String?
    var source: String
    var result: String
}

extension Style {
    /// Общая инструкция, которая добавляется к промпту каждого стиля.
    static let outputRule = """
    Верни ТОЛЬКО итоговый текст — без пояснений, комментариев, вступлений, кавычек и markdown-разметки, если её не было в исходнике.
    """

    /// Заготовка промпта для нового стиля.
    static var newStylePrompt: String { String(localized: "Опишите, что нужно сделать с текстом пользователя.") }

    /// Стили версий до 0.3 — нужны только для миграции старых настроек.
    static let translateRuEn = Style(
        name: "Перевод RU↔EN", prompt: DefaultPrompts.translation["ru"]!,
        translation: TranslationPair(first: "ru", second: "en")
    )

    static let translateRuUa = Style(
        name: "Перевод RU↔UA", prompt: DefaultPrompts.translation["ru"]!,
        translation: TranslationPair(first: "ru", second: "uk")
    )

    /// Промпт перевода RU↔EN из версии 0.1 — модель с ним не переводила английский на русский.
    static let legacyRuEnPromptPrefix = "Ты — профессиональный переводчик. Если текст пользователя написан на русском — переведи его на английский."

    /// Правила стиля-ответа, которые пользователь не должен случайно стереть из промпта.
    static func replyRules(myNames: String, language: String?) -> String {
        let names = myNames.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let speakers = names.isEmpty
            ? "Если в переписке видны реплики нашей стороны (менеджера), учитывай их как контекст."
            : "Реплики, подписанные именами \(names.map { "«\($0)»" }.joined(separator: ", ")), — наши (менеджера), остальные — клиента."
        // Название языка — в именительном падеже, чтобы фраза подходила для любого языка без склонений.
        let languageRule = language.map { "Язык ответа — \(Language.name($0)): отвечай на нём, на каком бы языке ни написал клиент." }
            ?? "Отвечай на языке последнего сообщения клиента, даже если база знаний написана на другом языке."
        return """
        Текст пользователя — это сообщение клиента или фрагмент переписки с ним, скопированный из чата. \
        Напиши ответ на последнее сообщение клиента, а предыдущие реплики используй как контекст. \(speakers)
        Строки, начинающиеся с «//», — указания тебе от менеджера, а не слова клиента: выполни их, но не цитируй.
        \(languageRule) Не пиши, на каком языке отвечаешь и почему, — сразу отвечай клиенту.
        Факты — цены, сроки, условия, телефоны, адреса, ссылки, названия способов оплаты — бери только из базы знаний \
        и передавай точно. Ничего не выдумывай и не обещай того, чего в базе нет.
        Если ответа в базе нет или он зависит от индивидуальных условий — честно напиши, что уточнишь и вернёшься с ответом.
        Верни ТОЛЬКО текст ответа клиенту — без пояснений, вариантов, кавычек, markdown-разметки и упоминаний базы знаний.
        """
    }

    /// Итоговый системный промпт для конкретного текста. Стилю-ответу добавляет документы базы знаний —
    /// в конец системного промпта, чтобы он не менялся от запроса к запросу и кешировался провайдерами.
    func systemPrompt(for text: String) throws -> String {
        if let knowledge {
            guard !knowledge.files.isEmpty else { throw KnowledgeError.noFiles }
            let documents = try KnowledgeLoader.documents(knowledge.files).map { document in
                "<документ название=\"\(document.title)\">\n\(try KnowledgeLoader.text(document.path))\n</документ>"
            }
            return prompt + "\n\n" + Style.replyRules(myNames: knowledge.myNames, language: knowledge.replyLanguage)
                + "\n\n<база_знаний>\n" + documents.joined(separator: "\n") + "\n</база_знаний>"
        }
        var prompt = self.prompt
        if let translation {
            let target = LanguageDetector.target(for: text, pair: translation)
            // Метка в промпте заменяется названием языка на языке самого промпта.
            let placeholders = ["{язык}": "ru", "{мова}": "uk", "{language}": "en"].filter { prompt.contains($0.key) }
            for (placeholder, language) in placeholders {
                prompt = prompt.replacingOccurrences(of: placeholder, with: Language.name(target, in: language))
            }
            // Без метки модель не узнает, на какой язык переводить, — добавляем указание сами.
            if placeholders.isEmpty { prompt += "\nПереведи текст пользователя на \(Language.name(target)) язык." }
        }
        return prompt + "\n\n" + Style.outputRule
    }

    /// Стили для первого запуска — на языке интерфейса: исправление ошибок, деловой стиль и перевод на английский.
    /// Стандартный набор: при первом запуске и по «Сбросить»; недостающие можно добавить кнопкой в «Стилях».
    static var defaults: [Style] {
        [
            Style(name: String(localized: "Грамматика"), prompt: DefaultPrompts.localized(DefaultPrompts.proofread)),
            Style(name: String(localized: "Деловой стиль"), prompt: DefaultPrompts.localized(DefaultPrompts.business)),
            // Английский переводится на «домашний» язык, всё остальное — на английский.
            Style(name: String(localized: "Перевод EN"), prompt: translationPrompt,
                  translation: TranslationPair(first: "en", second: Language.home)),
            Style(name: String(localized: "Перевод UA"), prompt: translationPrompt,
                  translation: TranslationPair(first: Language.auto, second: "uk")),
            // База знаний пустая: при запуске стиль подскажет добавить документы.
            Style(name: String(localized: "Ответ клиенту"), prompt: replyPrompt, knowledge: KnowledgeBase()),
            Style(name: String(localized: "Колорит"), prompt: DefaultPrompts.localized(DefaultPrompts.kolorit), creative: true),
        ]
    }

    static var translationPrompt: String { DefaultPrompts.localized(DefaultPrompts.translation) }
    static var replyPrompt: String { DefaultPrompts.localized(DefaultPrompts.reply) }

    /// Промпт — одна из заготовок, а не текст пользователя: его можно заменить заготовкой другого типа.
    static func isStockPrompt(_ prompt: String) -> Bool {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return prompt.isEmpty || prompt == newStylePrompt
            || DefaultPrompts.translation.values.contains(prompt) || DefaultPrompts.reply.values.contains(prompt)
    }
}
