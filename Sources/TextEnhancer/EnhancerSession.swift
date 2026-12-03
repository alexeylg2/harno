import AppKit

/// Состояние одного окна обработки: исходный текст, результат и текущая генерация.
@MainActor
final class EnhancerSession: ObservableObject {
    @Published var source = ""
    @Published var result = ""
    @Published private(set) var isRunning = false
    @Published private(set) var isThinking = false
    @Published private(set) var activeStyleID: Style.ID?
    @Published private(set) var errorMessage: String?
    /// Предупреждение, которое не мешает работе: например, что выбранную модель заменили доступной.
    @Published private(set) var notice: String?
    /// Растёт при каждом показе окна: курсор ставится в поле исходного текста, даже если до закрытия он был в результате.
    @Published private(set) var sourceFocusRequest = 0
    /// Исходный текст изменился, а перевод справа ещё старый: вставлять его нельзя, он заменится первым же фрагментом нового.
    @Published private(set) var resultIsStale = false
    /// Нажали ⌘↩, пока перевод обновлялся: он вставится сам, как только будет готов.
    @Published private(set) var replaceWhenReady = false

    /// Приложение, из которого взят текст, — туда вставляем результат.
    var targetApp: NSRunningApplication?
    var onClose: (() -> Void)?

    private var task: Task<Void, Never>?
    /// Текущий запуск. У отменённого новым запуском или правкой он другой: такой запуск уже ничего не меняет в окне.
    private var currentRun: UUID?
    /// Пауза перед автопереводом: отменяется каждым новым нажатием клавиши.
    private var autoTask: Task<Void, Never>?
    private var isAutoRun = false
    /// Текст, для которого перевод готов или готовится.
    private var translatedText: String?
    /// Запись истории текущего набора: автоперевод обновляет её, а не добавляет новую на каждой паузе.
    private var autoHistoryID: HistoryItem.ID?
    /// Результат поправили вручную: автоперевод его не затирает, пока стиль не запустят снова.
    private var resultEditedByUser = false
    private let settings = SettingsStore.shared

    private static let autoDelay = Duration.seconds(1)
    /// На первых буквах язык определяется ненадёжно, и направление перевода могло бы переключиться.
    private static let autoMinLength = 3

    var canReplace: Bool { !isRunning && !result.isEmpty && !resultIsStale }
    var canCopy: Bool { !result.isEmpty && !resultIsStale }

    /// Выбран стиль-ответ: результат не заменяет выделенное сообщение клиента, а вставляется в поле ввода чата.
    var isReply: Bool { activeStyle?.isReply ?? false }

    var statusText: String {
        if let errorMessage { return errorMessage }
        if replaceWhenReady { return String(localized: "Вставим, как только перевод будет готов") }
        if isThinking && result.isEmpty { return String(localized: "Модель размышляет…") }
        if isRunning { return String(localized: "Генерация…") }
        if resultIsStale { return String(localized: "Текст изменился — перевод обновится") }
        if let notice { return notice }
        if canReplace {
            return isReply
                ? String(localized: "⌘↩ — вставить ответ в чат (он останется и в буфере) · Esc — закрыть")
                : String(localized: "⌘↩ — заменить · Esc — закрыть")
        }
        guard activeStyle != nil else { return String(localized: "У каждого стиля своя модель — она появится после выбора стиля") }
        if currentProvider == .chatGPT { return String(localized: "Используется план ChatGPT") }
        return currentProvider.isCloud ? String(localized: "Текст будет отправлен в облако") : String(localized: "Обработка на этом Mac")
    }

    /// Бесплатные запросы закончились, а стиль всё ещё на Harno — окно предлагает подключить свою модель.
    var trialExhausted: Bool { activeStyle != nil && currentProvider == .harno && settings.trialRemaining == 0 }

    /// Стиль, выбранный в окне последним.
    var activeStyle: Style? { settings.styles.first { $0.id == activeStyleID } }

    /// Провайдер в переключателе: у выбранного стиля — его собственный, иначе провайдер по умолчанию.
    var currentProvider: ProviderID { activeStyle.map(settings.provider(for:)) ?? settings.activeProvider }

    /// Провайдеры в переключателе: DeepL — только когда выбран стиль-перевод.
    var availableProviders: [ProviderID] { ProviderID.available(forTranslation: activeStyle?.translation != nil) }

    /// Выбор в переключателе запоминается у текущего стиля и сразу перезапускает его новой моделью.
    func switchProvider(to provider: ProviderID) {
        guard let style = activeStyle else {
            settings.activeProvider = provider
            return
        }
        settings.setProvider(provider, forStyle: style.id)
        if let updated = activeStyle, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { run(updated) }
    }

    func reset(source: String, result: String = "", targetApp: NSRunningApplication?) {
        cancel()
        self.source = source
        self.result = result
        self.targetApp = targetApp
        activeStyleID = nil
        errorMessage = nil
        notice = nil
        resultIsStale = false
        resultEditedByUser = false
        autoHistoryID = nil
        sourceFocusRequest += 1
    }

    /// Возврат к окну без нового выделения: всё остаётся как было, меняется только приложение для вставки.
    func resume(targetApp: NSRunningApplication?) {
        self.targetApp = targetApp
        sourceFocusRequest += 1
        if resultIsStale { translateAfterPause() } // окно закрыли, не дождавшись перевода
    }

    /// Правка в поле исходного текста. Захваченный текст сюда не попадает: он задаётся через `reset`.
    func sourceEdited(_ text: String) {
        guard text != source else { return }
        source = text
        translateAfterPause()
    }

    /// Кнопка «Очистить»: как если бы текст стёрли вручную, только курсор возвращается в поле ввода.
    func clearSource() {
        sourceEdited("")
        // Начинают заново: следующий текст снова переводится сам, даже если прошлый результат правили вручную.
        resultEditedByUser = false
        sourceFocusRequest += 1
    }

    func resultEdited(_ text: String) {
        guard text != result else { return }
        result = text
        resultEditedByUser = true
    }

    /// Выбран стиль-перевод (или перевод — стиль по умолчанию): переводим через секунду после последнего нажатия.
    private func translateAfterPause() {
        guard settings.autoTranslate, !resultEditedByUser,
              let style = activeStyle ?? settings.defaultStyle, style.translation != nil else { return }
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        autoTask?.cancel()
        autoTask = nil
        replaceWhenReady = false
        if text == translatedText {
            // Добавился только пробел или перенос: перевод остаётся верным, новый запрос не нужен.
            if !isRunning { resultIsStale = false }
            return
        }
        currentRun = nil
        cancel()
        errorMessage = nil
        resultIsStale = !result.isEmpty
        if text.isEmpty {
            result = ""
            resultIsStale = false
            autoHistoryID = nil
            return
        }
        guard text.count >= Self.autoMinLength else { return }
        autoTask = Task { [weak self] in
            try? await Task.sleep(for: Self.autoDelay)
            guard !Task.isCancelled, let self else { return }
            self.autoTask = nil
            self.run(style, auto: true)
        }
    }

    /// ⌘↩, пока перевод обновляется: запускаем его без паузы и вставляем, как только он будет готов.
    func replaceAfterTranslation() {
        guard autoTask != nil || (isRunning && isAutoRun) else { return }
        if autoTask != nil, let style = activeStyle ?? settings.defaultStyle {
            autoTask?.cancel()
            autoTask = nil
            run(style, auto: true)
        }
        replaceWhenReady = isRunning
    }

    func run(_ requested: Style, auto: Bool = false) {
        // Сочетание ⌘1–⌘9 у кнопки SwiftUI вызывает действие со старой копией стиля — той, что была при первой
        // отрисовке окна (например, ещё без документов базы знаний). Поэтому берём стиль из настроек по id.
        let style = settings.styles.first { $0.id == requested.id } ?? requested
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            errorMessage = String(localized: "Нет исходного текста")
            return
        }
        cancel()
        // Автоперевод оставляет прежний текст до первого фрагмента нового, иначе правое поле мигало бы на каждой паузе.
        if !auto {
            result = ""
            resultIsStale = false
            autoHistoryID = nil
        }
        resultEditedByUser = false
        errorMessage = nil
        activeStyleID = style.id

        let providerID = settings.provider(for: style)
        if style.provider != providerID { settings.setProvider(providerID, forStyle: style.id) }
        let system: String
        do {
            system = try style.systemPrompt(for: text) // у стиля-ответа читает документы базы знаний
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        isRunning = true
        isThinking = false
        isAutoRun = auto
        translatedText = text
        notice = nil
        let runID = UUID()
        currentRun = runID
        let request = LLMRequest(system: system, user: text,
                                 temperature: style.autoTemperature, model: settings.model(for: providerID),
                                 translationTarget: style.translation.map { LanguageDetector.target(for: text, pair: $0) },
                                 cacheSystem: style.isReply, creative: style.creative == true)
        let provider = settings.makeProvider(providerID)

        task = Task { [weak self] in
            do {
                do {
                    try await self?.consume(provider, request)
                } catch let error as LLMError where error.isModelNotFound && providerID.isCloud && providerID != .harno {
                    // Модель отключили или удалили: переходим на доступную и повторяем запрос один раз.
                    guard let self, let replacement = await Self.replacementModel(for: request.model, provider: provider,
                                                                                    default: providerID.defaultModel)
                    else { throw error }
                    self.settings.setModel(replacement, for: providerID)
                    self.notice = String(localized: "Модель \(request.model) больше недоступна — выбрана \(replacement)")
                    var retry = request
                    retry.model = replacement
                    try await self.consume(provider, retry)
                }
                guard let self, self.currentRun == runID else { return }
                if providerID == .harno { Task { await self.settings.refreshTrial() } }
                self.result = self.result.trimmingCharacters(in: .whitespacesAndNewlines)
                if !self.result.isEmpty, !self.resultIsStale {
                    let item = HistoryItem(styleName: style.name, model: self.settings.label(for: providerID),
                                           source: text, result: self.result)
                    HistoryStore.shared.add(item, replacing: auto ? self.autoHistoryID : nil)
                    if auto { self.autoHistoryID = item.id }
                }
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                if providerID == .harno, case LLMError.http(402, _) = error { self?.settings.trialRemaining = 0 }
                if self?.currentRun == runID {
                    self?.errorMessage = Self.describe(error, provider: providerID)
                    self?.translatedText = nil
                }
            }
            guard let self, self.currentRun == runID else { return }
            self.isRunning = false
            self.isThinking = false
            if self.replaceWhenReady {
                self.replaceWhenReady = false
                if self.errorMessage == nil { self.replace() }
            }
        }
    }

    /// Готовый результат без обращения к модели — для скриншотов сайта (флаг запуска `--result`).
    func showResult(_ text: String, for style: Style) {
        cancel()
        result = text
        resultIsStale = false
        errorMessage = nil
        notice = nil
        activeStyleID = style.id
    }

    /// Перевод идёт по участкам с одним языком, цель у всех общая. Остальные стили получают текст целиком.
    private func consume(_ provider: LLMProvider, _ request: LLMRequest) async throws {
        guard request.translationTarget != nil else { return try await consume(provider.stream(request)) }
        for segment in LanguageDetector.segments(of: request.user) {
            var part = request
            part.user = segment.text
            try await consume(provider.stream(part))
            try Task.checkCancellation() // при отмене поток просто заканчивается
            guard !segment.separator.isEmpty, !resultIsStale else { continue }
            while result.last?.isWhitespace == true { result.removeLast() }
            result += segment.separator
        }
    }

    private func consume(_ stream: AsyncThrowingStream<LLMEvent, Error>) async throws {
        var started = false
        for try await event in stream {
            switch event {
            case .thinking:
                isThinking = true
            case .text(let chunk):
                // Модели часто начинают ответ с переносов строк — отбрасываем их.
                let piece = started ? chunk : String(chunk.drop(while: \.isNewline))
                if !piece.isEmpty {
                    if resultIsStale {
                        result = ""
                        resultIsStale = false
                    }
                    started = true
                    result += piece
                }
            }
        }
    }

    /// Замена исчезнувшей модели: модель по умолчанию, если провайдер её отдаёт, иначе модель из того же семейства —
    /// с самым длинным общим началом названия (claude-sonnet-5-5 → claude-sonnet-6). При равенстве — более новая.
    private static func replacementModel(for missing: String, provider: LLMProvider, default preferred: String) async -> String? {
        guard let models = try? await provider.listModels().filter({ $0 != missing }), !models.isEmpty else { return nil }
        if models.contains(preferred) { return preferred }
        let common = { (model: String) in zip(model, missing).prefix { $0 == $1 }.count }
        return models.max { a, b in
            common(a) != common(b) ? common(a) < common(b) : a.localizedStandardCompare(b) == .orderedAscending
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        isRunning = false
        isThinking = false
        autoTask?.cancel()
        autoTask = nil
        isAutoRun = false
        replaceWhenReady = false
        translatedText = nil
    }

    func replace() {
        let text = result
        guard canReplace else { return }
        let app = targetApp
        let keep = isReply
        onClose?()
        Task { await TextBridge.paste(text, into: app, keepInClipboard: keep, restoreSelection: !keep) }
    }

    var canUseResultAsSource: Bool { !isRunning && !result.isEmpty && !resultIsStale }

    /// Результат становится исходным текстом, чтобы обработать его другим стилем — например, перевести.
    /// Окно по-прежнему вставляет итог на место исходного выделения.
    func useResultAsSource() {
        guard canUseResultAsSource else { return }
        source = result
        result = ""
        activeStyleID = nil
        errorMessage = nil
        translatedText = nil
        autoHistoryID = nil
        resultEditedByUser = false
    }

    func copyResult() {
        guard canCopy else { return }
        TextBridge.copy(result)
        onClose?()
    }

    private static func describe(_ error: Error, provider: ProviderID) -> String {
        if let urlError = error as? URLError,
           [.cannotConnectToHost, .networkConnectionLost, .cannotFindHost, .timedOut, .notConnectedToInternet].contains(urlError.code) {
            switch provider {
            case .lmStudio: return String(localized: "Нет связи с LM Studio. Запустите сервер или выберите облачную модель внизу окна.")
            case .ollama: return String(localized: "Нет связи с Ollama. Откройте приложение Ollama или выберите другую модель внизу окна.")
            default: return String(localized: "Нет связи с \(provider.title). Проверьте интернет.")
            }
        }
        // Ответы посредника пробного периода — своими словами, без кодов.
        if provider == .harno, case LLMError.http(let code, _) = error {
            switch code {
            case 402: return String(localized: "Запросы быстрого старта закончились. Harno остаётся бесплатным — подключите свою модель: локальную бесплатно или облачную по своему ключу.")
            case 413: return String(localized: "Текст слишком длинный для быстрого старта. Подключите свою модель.")
            case 429: return String(localized: "Слишком много запросов подряд. Подождите минуту.")
            case 503: return String(localized: "Быстрый старт сегодня перегружен. Попробуйте завтра или подключите свою модель.")
            default: break
            }
        }
        let message = error.localizedDescription
        // База знаний не влезла в контекст: в LM Studio он задаётся при загрузке модели и по умолчанию невелик.
        if provider == .lmStudio, message.localizedCaseInsensitiveContains("context") {
            return String(localized: "LM Studio: текст не помещается в контекст модели. Увеличьте Context Length при загрузке модели.")
        }
        return "\(provider.title): \(message)"
    }
}
