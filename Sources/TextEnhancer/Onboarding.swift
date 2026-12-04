import AppKit
import SwiftUI

/// Знакомство при первом запуске: доступ, модель, проба, стиль по умолчанию. Показывается один раз на новой установке
/// (пункт меню «Как начать…» открывает его снова); у обновившихся пользователей всё уже настроено.
@MainActor
final class OnboardingModel: ObservableObject {
    enum Step: Int, CaseIterable {
        case access, model, tryIt, style

        /// Отладка: `--onboarding model` открывает сразу второй шаг.
        init?(argument: String) {
            switch argument {
            case "access": self = .access
            case "model": self = .model
            case "try": self = .tryIt
            case "style": self = .style
            default: return nil
            }
        }
    }

    /// Локальный сервер: LM Studio или Ollama.
    enum Local: Equatable {
        case checking, notRunning, noModels
        case found(String)

        var isReady: Bool { if case .found = self { return true } else { return false } }
    }

    @Published var step: Step
    @Published private(set) var trusted = TextBridge.isTrusted
    @Published private(set) var lmStudio = Local.checking
    @Published private(set) var ollama = Local.checking
    @Published var sample = String(localized: "привет, сегодна не успею на встречу патамушто машина сламалась. давай перенесём на завтра на 10 утра? презентацию скину вечером в pdf")

    let settings = SettingsStore.shared
    var onOpenSettings: (String) -> Void = { _ in }
    var onTry: (Style, String) -> Void = { _, _ in }
    var onFinish: () -> Void = {}

    static let cloudProviders: [ProviderID] = [.anthropic, .openAI, .gemini, .deepSeek]

    init(step: Step = .access) { self.step = step }

    var cloudReady: [ProviderID] { Self.cloudProviders.filter(settings.isConfigured) }

    func isReady(_ provider: ProviderID) -> Bool {
        switch provider {
        case .lmStudio: return lmStudio.isReady
        case .ollama: return ollama.isReady
        default: return settings.isConfigured(provider)
        }
    }

    /// Есть чем обработать хотя бы перевод.
    var hasModel: Bool { ProviderID.allCases.contains(where: isReady) }

    /// Стили для пробы и для выбора по умолчанию: стилю-ответу нужна база знаний, без неё он только попросит
    /// добавить документы.
    var tryStyles: [Style] { settings.enabledStyles.filter { !$0.isReply } }

    /// Разрешение проверяем всегда, серверы — только когда о них спрашиваем: не стучимся в чужие порты зря.
    func refresh() async {
        trusted = TextBridge.isTrusted
        guard step != .access else { return }
        if ProviderID.lmStudio.isSupported { lmStudio = await Self.probe(settings.makeProvider(.lmStudio)) }
        ollama = await Self.probe(settings.makeProvider(.ollama))
    }

    private static func probe(_ provider: LLMProvider) async -> Local {
        do {
            let models = try await provider.listModels()
            guard let first = models.first else { return .noModels }
            if let lmStudio = provider as? OpenAICompatibleProvider, let loaded = try? await lmStudio.resolveDefaultModel() {
                return .found(loaded)
            }
            if let ollama = provider as? OllamaProvider, let loaded = try? await ollama.resolveDefaultModel() {
                return .found(loaded)
            }
            return .found(first)
        } catch {
            return .notRunning
        }
    }

    /// Новая установка начинает с пробного периода Harno. Если есть своя модель — ключ облачной, запущенная LM Studio
    /// или Ollama, — стили, которые ещё не запускали, пойдут в неё: свою модель настраивают, чтобы ею пользоваться.
    /// Выбранный провайдер не готов (сервер не запущен, бесплатные запросы закончились) — первый готовый.
    func pickDefaultProvider() {
        let own = ([.chatGPT] + Self.cloudProviders + [.lmStudio, .ollama]).first(where: isReady)
        if settings.activeProvider == .harno, let own {
            settings.activeProvider = own
            return
        }
        guard !isReady(settings.activeProvider) else { return }
        if let ready = own ?? (isReady(.harno) ? .harno : nil) { settings.activeProvider = ready }
    }

    func next() {
        if step == .model { pickDefaultProvider() }
        if let next = Step(rawValue: step.rawValue + 1) { step = next } else { onFinish() }
    }

    func back() {
        if let previous = Step(rawValue: step.rawValue - 1) { step = previous }
    }

    func tryStyle(_ style: Style) {
        pickDefaultProvider()
        onTry(style, sample)
    }
}

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var chatGPT = ChatGPTAccount.shared

    var body: some View {
        VStack(spacing: 0) {
            StepIndicator(current: model.step) { step in
                switch step {
                case .access: return model.trusted
                case .model: return model.hasModel
                case .tryIt: return false
                case .style: return settings.defaultStyle != nil
                }
            }
                .padding(.top, 8)
                .padding(.bottom, 20)
            Group {
                switch model.step {
                case .access: accessStep
                case .model: modelStep
                case .tryIt: tryStep
                case .style: styleStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 28)
            Divider()
            HStack {
                if model.step != .style {
                    Button("Пропустить знакомство") { model.onFinish() }
                        .buttonStyle(.link)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.step != .access { Button("Назад") { model.back() } }
                Button { model.next() } label: { model.step == .style ? Text("Начать работу") : Text("Далее") }
                    .buttonStyle(BrandProminentButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 14)
        }
        .frame(width: 620, height: 600)
        .tint(.brandSlate)
        .focusEffectDisabled()
        .task { await settings.refreshTrial() }
        // Пока окно открыто, следим за разрешением и серверами: включили доступ или запустили LM Studio — галочка.
        .task(id: model.step) {
            while !Task.isCancelled {
                await model.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    // MARK: - Шаг 1

    private var accessStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(icon: "accessibility",
                       title: "Разрешите Harno работать с выделенным текстом",
                       text: "Без «Универсального доступа» Harno не прочитает выделенный текст и не вставит результат. Текст уходит только в выбранную вами модель.")
            StatusCard(ok: model.trusted,
                       title: model.trusted ? Text("Доступ выдан") : Text("Ждём разрешения"),
                       detail: model.trusted ? nil : Text("Включите Harno в списке «Универсальный доступ».")) {
                if !model.trusted {
                    Button("Открыть настройки") {
                        TextBridge.requestAccess()
                        TextBridge.openAccessibilitySettings()
                    }
                    .buttonStyle(BrandProminentButtonStyle())
                }
            }
            if !model.trusted {
                Text("Harno уже включён в списке, но доступа нет? Удалите его кнопкой «−» и добавьте снова — так бывает после обновления, подписанного новым сертификатом.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Шаг 2

    private var modelStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(icon: "cpu", title: "Подключите модель",
                       text: "Можно начать сразу, без настройки. Свою модель подключите сейчас или позже в «Настройки → Модели».")
            VStack(spacing: 8) {
                StatusCard(ok: settings.trialRemaining > 0, icon: "gift", title: Text("Быстрый старт"),
                           badge: String(localized: "без настройки"),
                           detail: settings.trialRemaining > 0
                               ? Text("Осталось \(settings.trialRemaining) из \(Trial.limit) запросов без настройки.")
                               : Text("Запросы быстрого старта закончились — подключите модель ниже.")) {
                    EmptyView()
                }
                StatusCard(ok: settings.isConfigured(.chatGPT), icon: "bubble.left.and.bubble.right", title: Text("Подписка ChatGPT"),
                           badge: String(localized: "без API"),
                           detail: settings.isConfigured(.chatGPT)
                               ? Text("Вход выполнен: \(chatGPT.session?.email ?? "ChatGPT")")
                               : Text("Plus, Pro, Go или Business — запросы идут из вашего плана, без API-ключа.")) {
                    if chatGPT.signingIn {
                        Button("Отмена") { chatGPT.cancelSignIn() }
                    } else {
                        Button("Продолжить с ChatGPT") { signInChatGPT() }
                    }
                }
                StatusCard(ok: settings.isConfigured(.deepL), icon: "character.bubble", title: Text(verbatim: "DeepL"),
                           badge: String(localized: "лучше для перевода"),
                           detail: settings.isConfigured(.deepL)
                               ? Text("Ключ добавлен — переводы готовы.")
                               : Text("Только переводы. Первый миллион символов — бесплатно.")) {
                    if !settings.isConfigured(.deepL) { Button("Добавить ключ") { model.onOpenSettings("models") } }
                }
                let cloud = model.cloudReady
                StatusCard(ok: !cloud.isEmpty, icon: "cloud", title: Text("Облачные модели"),
                           badge: String(localized: "работают быстрее"),
                           detail: cloud.isEmpty
                               ? Text("Claude, OpenAI, Gemini, DeepSeek — платите только за API по своему ключу.")
                               : Text("Ключ добавлен: \(cloud.map(\.title).joined(separator: ", "))")) {
                    if cloud.isEmpty { Button("Добавить ключ") { model.onOpenSettings("models") } }
                }
                if ProviderID.lmStudio.isSupported {
                    localCard(.lmStudio, state: model.lmStudio,
                              hint: "Скачайте LM Studio (не Bionic — в нём нет сервера) и модель, например Qwen3.5 9B. Затем включите сервер: Developer → Start server.")
                }
                localCard(.ollama, state: model.ollama,
                          hint: "Скачайте Ollama и модель: ollama pull qwen3.5:9b")
            }
            .id(settings.keysRevision)
        }
    }

    private func signInChatGPT() {
        Task {
            do {
                try await chatGPT.signIn()
            } catch ChatGPTError.cancelled {
            } catch {
                let alert = NSAlert()
                alert.messageText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    private func localCard(_ provider: ProviderID, state: OnboardingModel.Local,
                           hint: LocalizedStringKey) -> some View {
        let detail: Text
        switch state {
        case .checking: detail = Text("Проверяем…")
        case .notRunning: detail = Text("Бесплатно, текст не покидает ваш Mac. ") + Text(hint)
        case .noModels: detail = Text("Запущена, но моделей нет — скачайте модель.")
        case .found(let name): detail = Text("Готово: \(name)")
        }
        return StatusCard(ok: state.isReady, icon: "desktopcomputer", title: Text(verbatim: provider.title),
                          badge: String(localized: "локально и приватно"), detail: detail) {
            if state == .notRunning {
                VStack(alignment: .trailing, spacing: 4) {
                    if let url = provider.downloadURL { Link("Скачать", destination: url) }
                    Button("Инструкция") { model.onOpenSettings("models") }
                        .buttonStyle(.link)
                }
            }
        }
    }

    // MARK: - Шаг 3

    private var tryStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            StepHeader(icon: "wand.and.stars", title: "Попробуйте",
                       text: "Нажмите стиль — откроется окно Harno с этим текстом, как после \(settings.hotKey.display) в любой программе.")
            TextEditor(text: $model.sample)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 76)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            if model.hasModel {
                FlowLayout(spacing: 8) {
                    ForEach(model.tryStyles) { style in
                        Button { model.tryStyle(style) } label: {
                            HStack(spacing: 4) {
                                Text(style.name).lineLimit(1)
                                if let number = settings.shortcutNumber(for: style) {
                                    Text(verbatim: "⌘\(number)").foregroundStyle(.secondary).font(.caption)
                                }
                            }
                        }
                        .controlSize(.large)
                    }
                }
            } else {
                StatusCard(ok: false, icon: "exclamationmark.triangle", title: Text("Сначала подключите модель"),
                           detail: Text("Без модели стилям нечем обработать текст.")) {
                    Button("К моделям") { model.back() }
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "keyboard").foregroundStyle(.secondary)
                Text("В любой программе: выделите текст и нажмите \(settings.hotKey.display). В браузерах ⌘T открывает новую вкладку — если мешает, выберите другое сочетание.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Изменить") { model.onOpenSettings("general") }
                    .buttonStyle(.link)
                    .font(.callout)
            }
        }
    }
}

// MARK: - Шаг 4

extension OnboardingView {
    /// Стиль по умолчанию — тот же, что «Настройки → Основные → Стиль по умолчанию».
    fileprivate var styleStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepHeader(icon: "star", title: "Стиль по умолчанию",
                       text: "\(settings.hotKey.display) сразу применит выбранный стиль к выделенному тексту — без лишнего клика. Другой стиль можно выбрать в окне, как обычно. Изменить — в «Настройки → Основные».")
            ScrollView {
                Picker(selection: Binding(
                    get: { settings.defaultStyle?.id },
                    set: { settings.defaultStyleID = $0 }
                )) {
                    Text("Не выбирать — окно откроется со списком стилей").tag(Style.ID?.none)
                    ForEach(model.tryStyles) { style in
                        Text(verbatim: style.name).tag(Style.ID?.some(style.id))
                    }
                } label: {
                    EmptyView()
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 44)
            }
        }
    }
}

// MARK: - Части

private struct StepIndicator: View {
    let current: OnboardingModel.Step
    /// Галочка — только у пройденного шага, который действительно выполнен; пропущенный остаётся с номером.
    let isDone: (OnboardingModel.Step) -> Bool

    var body: some View {
        HStack(spacing: 24) {
            ForEach(OnboardingModel.Step.allCases, id: \.self) { step in
                let isCurrent = step == current
                let done = !isCurrent && isDone(step)
                HStack(spacing: 6) {
                    ZStack {
                        Circle().fill(isCurrent ? Color.brandSlate : done ? Color.green.opacity(0.2) : Color.clear)
                        Circle().strokeBorder(isCurrent ? Color.brandSlate : Color.secondary.opacity(0.4))
                        if done {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.green)
                        } else {
                            Text(verbatim: "\(step.rawValue + 1)").font(.system(size: 11, weight: .medium))
                                .foregroundStyle(isCurrent ? .white : .secondary)
                        }
                    }
                    .frame(width: 20, height: 20)
                    Text(title(step)).foregroundStyle(isCurrent ? .primary : .secondary)
                }
            }
        }
    }

    private func title(_ step: OnboardingModel.Step) -> LocalizedStringKey {
        switch step {
        case .access: return "Доступ"
        case .model: return "Модель"
        case .tryIt: return "Попробуйте"
        case .style: return "Стиль"
        }
    }
}

private struct StepHeader: View {
    let icon: String
    let title: LocalizedStringKey
    let text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 24))
                .foregroundStyle(Color.brandSlate)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title3.weight(.semibold))
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Строка с состоянием: зелёная галочка, когда всё готово, иначе значок и кнопка действия.
private struct StatusCard<Action: View>: View {
    let ok: Bool
    let icon: String
    let title: Text
    var badge: String?
    let detail: Text?
    let action: Action

    init(ok: Bool, icon: String = "clock", title: Text, badge: String? = nil, detail: Text?,
         @ViewBuilder action: () -> Action) {
        self.ok = ok
        self.icon = icon
        self.title = title
        self.badge = badge
        self.detail = detail
        self.action = action()
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundStyle(Color.brandSlate)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    title.fontWeight(.medium)
                    // Плашка — преимущество варианта: оранжевая, пока он не подключён, зелёная — когда уже доступно.
                    if let badge {
                        let tint: Color = ok ? .green : .orange
                        Text(badge)
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                            .foregroundStyle(tint)
                    }
                }
                if let detail {
                    detail.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if ok {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(.green)
            } else {
                action
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator.opacity(0.6)))
    }
}

