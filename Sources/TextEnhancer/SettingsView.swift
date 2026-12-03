import Combine
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var settings: SettingsStore
    var onRecordingChange: (Bool) -> Void
    /// Отладка: `--settings models` открывает сразу нужную вкладку.
    @State private var tab = ProcessInfo.processInfo.arguments.drop { $0 != "--settings" }.dropFirst().first ?? "general"

    var body: some View {
        TabView(selection: $tab) {
            GeneralTab(settings: settings, onRecordingChange: onRecordingChange)
                .tabItem { Label("Основные", systemImage: "gearshape") }.tag("general")
            ModelTab(settings: settings)
                .tabItem { Label("Модели", systemImage: "cpu") }.tag("models")
            StylesTab(settings: settings)
                .tabItem { Label("Стили", systemImage: "text.badge.star") }.tag("styles")
            HistoryTab(history: .shared, settings: settings)
                .tabItem { Label("История", systemImage: "clock") }.tag("history")
        }
        .padding(16)
        .frame(width: 720, height: 560)
        .tint(.brandSlate) // включённые переключатели — фирменным серо-синим
        // Окно открыли «на нужном месте» (например, из окна обработки) — переключаем вкладку; стиль выберет StylesTab.
        .onAppear { if let target = settings.settingsTarget { tab = target.tab } }
        .onChange(of: settings.settingsTarget) { _, target in if let target { tab = target.tab } }
    }
}

// MARK: - Основные

private struct GeneralTab: View {
    /// «0.5.0 (14)»: версия из Info.plist и номер сборки — число коммитов на момент сборки.
    static let version: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }()

    @ObservedObject var settings: SettingsStore
    var onRecordingChange: (Bool) -> Void
    @ObservedObject private var updater = Updater.shared
    @State private var trusted = TextBridge.isTrusted
    @State private var language = AppLanguage.selected
    @State private var transferStatus: (text: String, failed: Bool)?
    /// Выбор языка, который ждёт ответа на вопрос о Крыме: русский или «как в системе» при русской системе.
    @State private var pendingLanguage: String?
    @State private var wrongCrimeaAnswer = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section {
                LabeledContent("Версия") {
                    HStack(spacing: 10) {
                        Text(verbatim: Self.version).textSelection(.enabled)
                        updateControl
                    }
                }
                updateStatus
                Toggle("Сообщать об обновлениях", isOn: $settings.updateNotifications)
                LabeledContent {
                    Link(Brand.site, destination: Brand.siteURL(from: "settings"))
                } label: {
                    Text(verbatim: Brand.credit)
                }
            }
            Section("Горячая клавиша") {
                LabeledContent("Открыть окно") {
                    HotKeyRecorder(combo: $settings.hotKey, onRecordingChange: onRecordingChange)
                }
                Text("Выделите текст (например, ⌘A) в любом приложении и нажмите сочетание.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Стиль по умолчанию", selection: Binding(
                    get: { settings.defaultStyle?.id },
                    set: { settings.defaultStyleID = $0 }
                )) {
                    Text("Не выбран").tag(Style.ID?.none)
                    Divider()
                    ForEach(settings.enabledStyles) { Text(verbatim: $0.name).tag(Style.ID?.some($0.id)) }
                }
                Text(settings.defaultStyle == nil
                     ? "Если выбрать стиль, \(settings.hotKey.display) сразу применит его к выделенному тексту."
                     : "\(settings.hotKey.display) сразу применяет этот стиль к выделенному тексту. Другой стиль можно выбрать в окне, как обычно.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Доступ") {
                LabeledContent("Accessibility") {
                    if trusted {
                        Label("Выдан", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Выдать доступ…") {
                            TextBridge.requestAccess()
                            TextBridge.openAccessibilitySettings()
                        }
                    }
                }
                Text("Нужен, чтобы копировать выделенный текст и вставлять результат в другие приложения.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Система") {
                Toggle("Показывать значок в строке меню", isOn: $settings.showMenuBarIcon)
                if !settings.showMenuBarIcon {
                    Text("Настройки откроются, если снова запустить Harno из «Программ» или Spotlight, а также кнопкой ⚙ в окне приложения (\(settings.hotKey.display)).")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Запускать при входе в систему", isOn: $settings.launchAtLogin)
                Toggle("Сохранять историю (последние \(HistoryStore.limit))", isOn: $settings.historyEnabled)
            }
            Section("Оформление") {
                Picker("Тема", selection: $settings.theme) {
                    ForEach(AppTheme.allCases) { Text(verbatim: $0.title).tag($0) }
                }
                Group {
                    if settings.theme == .system {
                        Text("Светлая или тёмная — как в настройках macOS.")
                    } else {
                        Text("Не зависит от настроек macOS.")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Section("Язык") {
                Picker("Язык интерфейса", selection: Binding(get: { language }, set: chooseLanguage)) {
                    Text("Как в системе").tag("")
                    Divider()
                    ForEach(AppLanguage.supported, id: \.code) { Text(verbatim: $0.name).tag($0.code) }
                }
                // Вопрос задаётся тому, кто выбирает русский, поэтому он по-русски при любом языке интерфейса.
                .alert(Text(verbatim: "Чей Крым?"), isPresented: Binding(
                    get: { pendingLanguage != nil },
                    set: { if !$0 { pendingLanguage = nil } }
                ), presenting: pendingLanguage) { code in
                    Button(String("Украинский")) { setLanguage(code) }
                    Button(String("Не украинский")) { wrongCrimeaAnswer = true }
                    Button(String("Отмена"), role: .cancel) {}
                } message: { _ in
                    Text(verbatim: "Ответьте на вопрос, чтобы включить русский язык интерфейса.")
                }
                .alert(Text(verbatim: "Ответ неверный"), isPresented: $wrongCrimeaAnswer) {
                    Button(String("Понятно"), role: .cancel) {}
                } message: {
                    Text(verbatim: "Крым — это Украина. Россия оккупировала полуостров в 2014 году; аннексию не признают ни Украина, ни ООН (резолюция Генеральной Ассамблеи 68/262), ни большинство стран мира. Язык интерфейса не изменён.")
                }
                if language != AppLanguage.atLaunch {
                    HStack {
                        Text("Язык сменится после перезапуска приложения.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Перезапустить") { AppLanguage.relaunch() }
                    }
                }
            }
            Section("Перенос настроек") {
                SettingsTransferButtons(settings: settings, status: $transferStatus) { language = AppLanguage.selected }
                Text("Стили, модели, адрес LM Studio, горячая клавиша и язык сохраняются в файл .json — чтобы перенести их на другой Mac или поделиться стилями с коллегами. API-ключи и история в файл не попадают.")
                    .font(.caption).foregroundStyle(.secondary)
                if let status = transferStatus {
                    Text(verbatim: status.text).font(.caption).foregroundStyle(status.failed ? Color.red : Color.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onReceive(timer) { _ in trusted = TextBridge.isTrusted }
    }
}

extension GeneralTab {
    /// Русский интерфейс включается только после ответа на вопрос о Крыме — в том числе «как в системе»,
    /// когда система на русском.
    func chooseLanguage(_ code: String) {
        if AppLanguage.resolved(code) == "ru" && AppLanguage.resolved(language) != "ru" {
            pendingLanguage = code
        } else {
            setLanguage(code)
        }
    }

    func setLanguage(_ code: String) {
        language = code
        AppLanguage.selected = code
    }

    @ViewBuilder
    var updateControl: some View {
        switch updater.state {
        case .checking:
            ProgressView().controlSize(.small)
        case .installing:
            ProgressView().controlSize(.small)
            Text("Установка обновления…").foregroundStyle(.secondary)
        case .available(let release):
            Link("Что нового", destination: release.page)
            Button("Обновить до \(release.title)") { Task { await updater.install() } }
                .buttonStyle(BrandProminentButtonStyle())
        default:
            Button("Проверить обновления") { Task { await updater.check() } }
        }
    }

    @ViewBuilder
    var updateStatus: some View {
        switch updater.state {
        case .upToDate:
            Text("Установлена последняя версия").font(.caption).foregroundStyle(.secondary)
        case .failed(let message):
            Text(verbatim: message).font(.caption).foregroundStyle(.red)
        case .available:
            Text("Настройки, API-ключи и разрешения сохраняются при обновлении.").font(.caption).foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }
}

/// Экспорт и импорт настроек со стилями: кнопками в «Основных» и значками под списком стилей.
private struct SettingsTransferButtons: View {
    @ObservedObject var settings: SettingsStore
    @Binding var status: (text: String, failed: Bool)?
    /// Только значки — для панели под списком стилей.
    var iconsOnly = false
    var onImport: () -> Void = {}
    /// Прочитанный файл настроек, импорт которого ждёт подтверждения.
    @State private var pendingImport: SettingsExport?

    var body: some View {
        HStack(spacing: iconsOnly ? 0 : 8) {
            button("Экспортировать…", symbol: "square.and.arrow.up", help: "Сохранить стили и настройки в файл", action: export)
            button("Импортировать…", symbol: "square.and.arrow.down", help: "Загрузить стили и настройки из файла", action: chooseImport)
        }
        .alert("Импортировать настройки?", isPresented: Binding(
            get: { pendingImport != nil },
            set: { if !$0 { pendingImport = nil } }
        ), presenting: pendingImport) { export in
            Button("Заменить всё", role: .destructive) { apply(export, mode: .replace) }
            Button("Добавить стили") { apply(export, mode: .addStyles) }
            Button("Отмена", role: .cancel) {}
        } message: { export in
            Text("Стилей в файле: \(export.styles.count). «Заменить всё» заменит ваши стили и настройки теми, что в файле. «Добавить стили» оставит ваши стили и настройки и добавит стили из файла. API-ключи не меняются.")
        }
    }

    @ViewBuilder
    private func button(_ title: LocalizedStringKey, symbol: String, help: LocalizedStringKey,
                        action: @escaping () -> Void) -> some View {
        if iconsOnly {
            Button(action: action) {
                Image(systemName: symbol).frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .help(help)
            .accessibilityLabel(Text(title))
        } else {
            Button(title, action: action)
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = String(localized: "Настройки Harno") + ".json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try settings.exportData().write(to: url, options: .atomic)
            status = (String(localized: "Сохранено: \(url.lastPathComponent)"), false)
        } catch {
            status = (error.localizedDescription, true)
        }
    }

    private func chooseImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            pendingImport = try SettingsStore.decodeExport(Data(contentsOf: url))
            status = nil
        } catch {
            status = (error.localizedDescription, true)
        }
    }

    private func apply(_ export: SettingsExport, mode: SettingsStore.ImportMode) {
        settings.importSettings(export, mode: mode)
        onImport()
        status = (mode == .replace
            ? String(localized: "Настройки и стили импортированы.")
            : String(localized: "Стили добавлены: \(export.styles.count)."), false)
    }
}

private struct HotKeyRecorder: View {
    @Binding var combo: HotKeyCombo
    var onRecordingChange: (Bool) -> Void
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        // Text в каждой ветке: тернарник «литерал : String» даёт String, и подпись не переводится.
        Button {
            recording ? stop() : start()
        } label: {
            recording ? Text("Нажмите сочетание…") : Text(verbatim: combo.display)
        }
        .frame(minWidth: 140)
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        onRecordingChange(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil } // Esc — отмена
            if let newCombo = HotKeyCombo(event: event) {
                combo = newCombo
                stop()
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { onRecordingChange(false) }
        recording = false
    }
}

// MARK: - Модели

/// Подключённые модели — развёрнутыми разделами, остальные — свёрнутыми строками в «Подключить ещё»:
/// большинству нужна одна-две модели, и длинный список пустых полей для ключей только мешает.
private struct ModelTab: View {
    @ObservedObject var settings: SettingsStore
    /// Локальные серверы, которые ответили при открытии вкладки или после «Обновить».
    @State private var reachable: Set<ProviderID> = []

    private var providers: [ProviderID] { ProviderID.supported.filter { $0 != .harno } }

    /// Облачная — есть ключ. Локальная — сервер отвечает или ею уже пользуются (по умолчанию или у стиля).
    private func isConnected(_ provider: ProviderID) -> Bool {
        if provider.isCloud { return settings.isConfigured(provider) }
        return reachable.contains(provider) || settings.activeProvider == provider
            || settings.styles.contains { $0.provider == provider }
    }

    private func setReachable(_ provider: ProviderID, _ value: Bool) {
        if value { reachable.insert(provider) } else { reachable.remove(provider) }
    }

    var body: some View {
        let connected = providers.filter(isConnected)
        let others = providers.filter { !isConnected($0) }
        Form {
            Section {
                Picker("По умолчанию", selection: $settings.activeProvider) {
                    ForEach(ProviderID.available(forTranslation: false)) { provider in
                        Text(verbatim: provider == .harno ? settings.label(for: provider)
                             : settings.isConfigured(provider)
                             ? provider.title : provider == .chatGPT ? String(localized: "ChatGPT (нет входа)")
                             : String(localized: "\(provider.title) (нет ключа)")).tag(provider)
                    }
                }
                .id(settings.keysRevision)
                Text("Для стилей, которые ещё не запускали: каждый стиль запоминает модель, выбранную внизу окна. Облачные модели получают текст через интернет.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            // Бесплатные запросы закончились, а своя модель есть — раздел пробного периода больше не нужен.
            if settings.trialRemaining > 0 || connected.isEmpty {
                TrialSection(settings: settings)
            }
            ForEach(connected) { provider in
                ProviderSection(provider: provider, settings: settings, collapsed: false,
                                onReachable: { setReachable(provider, $0) })
            }
            if !others.isEmpty {
                Section("Подключить ещё") {
                    ForEach(others) { provider in
                        ProviderSection(provider: provider, settings: settings, collapsed: true,
                                        onReachable: { setReachable(provider, $0) })
                    }
                }
            }
            Section("Перевод") {
                Toggle("Переводить автоматически при вводе", isOn: $settings.autoTranslate)
                Text("Когда выбран стиль-перевод, правка исходного текста запускает перевод через секунду после последнего нажатия клавиши. Каждая пауза отправляет весь текст заново, поэтому платные запросы и бесплатный лимит DeepL расходуются быстрее.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task {
            for provider in providers where !provider.isCloud {
                let ok = (try? await settings.makeProvider(provider).listModels()) != nil
                setReachable(provider, ok)
            }
        }
    }
}

/// Пробный период: сколько бесплатных запросов осталось и что отправляется.
private struct TrialSection: View {
    @ObservedObject var settings: SettingsStore

    var body: some View {
        Section("Быстрый старт") {
            LabeledContent("Запросов без настройки") {
                Text(verbatim: "\(settings.trialRemaining) / \(Trial.limit)")
                    .monospacedDigit()
                    .foregroundStyle(settings.trialRemaining > 0 ? Color.primary : Color.orange)
            }
            Text(settings.trialRemaining > 0
                 ? "Первые \(Trial.limit) запросов работают без настройки — через Harno. Если Harno вам понравится, подключите свои AI-сервисы ниже: текст будет идти напрямую в ваши модели. Или используйте локальную модель — тогда текст не покинет даже ваш Mac. Приятной работы!"
                 : "Запросы быстрого старта закончились. Harno остаётся бесплатным — подключите свою модель ниже: локальную бесплатно или облачную по своему ключу — и выберите её в меню модели внизу окна Harno.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task { await settings.refreshTrial() }
    }
}

/// Настройки одной модели: развёрнутым разделом (подключена) или свёрнутой строкой (ещё нет).
private struct ProviderSection: View {
    let provider: ProviderID
    @ObservedObject var settings: SettingsStore
    var collapsed = false
    /// Локальный сервер ответил или перестал отвечать — вкладка переносит его между разделами.
    var onReachable: (Bool) -> Void = { _ in }
    @State private var expanded = false
    @State private var keyDraft = ""
    @State private var models: [String] = []
    @State private var status: String?
    @State private var ok = false
    /// Инструкция по установке локального сервера; раскрывается сама, если сервер не отвечает.
    @State private var showGuide = false

    private var modelBinding: Binding<String> {
        Binding(get: { settings.model(for: provider) }, set: { settings.setModel($0, for: provider) })
    }

    /// Подсказка в свёрнутой строке.
    private var hint: LocalizedStringKey {
        switch provider {
        case .lmStudio, .ollama: return "Бесплатно, работает на этом Mac"
        case .deepL: return "Только переводы, нужен API-ключ"
        case .chatGPT: return "Подписка ChatGPT, без ключа"
        default: return "Нужен API-ключ"
        }
    }

    var body: some View {
        Group {
            if collapsed {
                DisclosureGroup(isExpanded: $expanded) {
                    fields
                } label: {
                    HStack {
                        Text(verbatim: provider.title)
                        Spacer()
                        Text(hint).font(.callout).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation { expanded.toggle() } }
                }
            } else {
                Section(provider.title) { fields }
            }
        }
        .task {
            keyDraft = settings.apiKey(for: provider)
            if settings.isConfigured(provider) { await refresh() }
        }
    }

    /// Облачной модели без ключа список моделей не нужен — только поле для ключа.
    private var needsKey: Bool { provider.isCloud && !settings.isConfigured(provider) }

    @ViewBuilder private var fields: some View {
        if provider == .lmStudio {
            TextField("Адрес сервера", text: $settings.serverURL)
        } else if provider == .ollama {
            TextField("Адрес сервера", text: $settings.ollamaURL)
        } else if provider == .chatGPT {
            ChatGPTAccountRows()
        } else {
            LabeledContent("API-ключ") {
                HStack {
                    SecureField("", text: $keyDraft, prompt: Text("Вставьте ключ"))
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 240)
                        .onSubmit(saveKey)
                    Button("Сохранить", action: saveKey)
                        .disabled(keyDraft == settings.apiKey(for: provider))
                    if let page = provider.keyPage { Link("Получить ключ", destination: page) }
                }
            }
        }
        if needsKey {
            EmptyView()
        } else if provider == .deepL {
            HStack {
                Text("Используется стилями-переводами, если выбрать DeepL в окне.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Проверить") { Task { await refresh() } }
                    .disabled(!settings.isConfigured(provider))
            }
        } else {
            HStack {
                Picker("Модель", selection: modelBinding) {
                    if provider == .lmStudio { Text("Загруженная в LM Studio").tag("") }
                    if provider == .chatGPT { Text("Первая из доступных").tag("") }
                    if provider == .ollama { Text("Загруженная в Ollama или первая из скачанных").tag("") }
                    ForEach(models, id: \.self) { Text($0).tag($0) }
                    let current = settings.model(for: provider)
                    if !current.isEmpty && !models.contains(current) { Text(current).tag(current) }
                }
                Button("Обновить") { Task { await refresh() } }
                    .disabled(!settings.isConfigured(provider))
            }
        }
        if let status {
            Label(status, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? .green : .orange)
                .font(.caption)
        }
        // Инструкция нужна, пока сервер не отвечает; у работающего она только занимает место.
        if !provider.isCloud && !ok {
            DisclosureGroup("Как установить \(provider.title)", isExpanded: $showGuide) {
                LocalSetupGuide(provider: provider)
            }
        }
    }

    private func saveKey() {
        settings.setAPIKey(keyDraft, for: provider)
        keyDraft = settings.apiKey(for: provider)
        models = []
        status = nil
        if settings.isConfigured(provider) { Task { await refresh() } }
    }

    /// Загрузка списка моделей заодно проверяет адрес сервера и ключ.
    private func refresh() async {
        do {
            if provider == .deepL, let deepL = settings.makeProvider(provider) as? DeepLProvider {
                status = try await deepL.usage()
                ok = true
                return
            }
            models = try await settings.makeProvider(provider).listModels()
            ok = true
            if !provider.isCloud { onReachable(true) }
            if provider == .ollama, models.isEmpty {
                ok = false
                showGuide = true
                status = String(localized: "Ollama запущена, но моделей нет. Скачайте модель в приложении Ollama или командой ollama pull qwen3.5:9b.")
            } else {
                status = provider == .chatGPT
                    ? String(localized: "Вход выполнен, моделей: \(models.count)")
                    : provider.isCloud
                    ? String(localized: "Ключ работает, моделей: \(models.count)")
                    : String(localized: "Сервер доступен, моделей: \(models.count)")
            }
        } catch {
            ok = false
            if !provider.isCloud { showGuide = true; onReachable(false) }
            switch provider {
            case .lmStudio: status = String(localized: "Сервер недоступен: запустите его в LM Studio (Developer → Start Server)")
            case .ollama: status = String(localized: "Ollama не отвечает: откройте приложение Ollama или скачайте его на ollama.com")
            default: status = error.localizedDescription
            }
        }
    }
}

/// Вход через ChatGPT вместо поля для ключа: аккаунт, «Используется план ChatGPT» и ссылка на лимиты.
private struct ChatGPTAccountRows: View {
    @ObservedObject private var account = ChatGPTAccount.shared
    @State private var error: String?

    var body: some View {
        if let session = account.session {
            LabeledContent("Аккаунт") {
                HStack {
                    Text(verbatim: session.email ?? session.subject).textSelection(.enabled)
                    Button("Выйти") { Task { await account.signOut() } }
                }
            }
            if session.hasPlanUsage {
                HStack {
                    Label("Используется план ChatGPT", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Spacer()
                    Link("Управлять лимитами", destination: ChatGPTAccount.manageUsageURL)
                }
                .font(.caption)
            } else {
                HStack {
                    Text("При входе не разрешено расходовать план ChatGPT — без этого запросы не пойдут.")
                        .font(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button("Войти снова", action: signIn)
                }
            }
        } else {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Используйте свой план ChatGPT")
                    Text("Запросы Harno расходуют лимиты вашей подписки ChatGPT (Plus, Pro, Go или Business) — без API-ключа.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if account.signingIn {
                    Text("Ждём вход в браузере…").font(.caption).foregroundStyle(.secondary)
                    Button("Отмена") { account.cancelSignIn() }
                } else {
                    Button("Продолжить с ChatGPT", action: signIn)
                }
            }
        }
        if let error {
            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
        }
    }

    private func signIn() {
        error = nil
        Task {
            do { try await account.signIn() } catch ChatGPTError.cancelled {} catch { self.error = error.localizedDescription }
        }
    }
}

/// Пошаговая установка LM Studio или Ollama. На lmstudio.ai первой предлагают LM Studio Bionic — агента без сервера,
/// поэтому ссылка ведёт сразу на файл LM Studio, а шаги называют, что включить.
struct LocalSetupGuide: View {
    let provider: ProviderID

    private var steps: [LocalizedStringKey] {
        switch provider {
        case .lmStudio: return [
            "Скачайте LM Studio кнопкой ниже. Не путайте с LM Studio Bionic — это отдельный ИИ-агент, к нему Harno не подключится.",
            "Откройте скачанный файл .dmg, перетащите LM Studio в «Программы» и запустите.",
            "Скачайте модель в поиске моделей (значок лупы слева), например Qwen3.5 9B.",
            "Включите сервер: вкладка Developer → переключатель Start server.",
            "Вернитесь сюда и нажмите «Обновить» — появится «Сервер доступен».",
        ]
        case .ollama: return [
            "Скачайте Ollama кнопкой ниже.",
            "Откройте Ollama.dmg, перетащите Ollama в «Программы» и запустите — в строке меню появится значок ламы. Сервер работает, пока Ollama запущена.",
            "Скачайте модель: в окне Ollama выберите её в списке и отправьте любое сообщение. Или в Терминале: `ollama pull qwen3.5:9b`",
            "Вернитесь сюда и нажмите «Обновить» — появится «Сервер доступен».",
        ]
        default: return []
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: "\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                    Text(step).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let url = provider.downloadURL {
                Link(destination: url) {
                    Label("Скачать \(provider.title)", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.bordered)
                .padding(.top, 2)
            }
        }
        .font(.callout)
        .textSelection(.enabled)
        .padding(.vertical, 4)
    }
}

// MARK: - Стили

private struct StylesTab: View {
    @ObservedObject var settings: SettingsStore
    @State private var selection: Style.ID?
    /// Стиль, удаление которого ждёт подтверждения.
    @State private var pendingRemoval: Style?
    @State private var confirmingReset = false
    @State private var showingLimit = false
    @State private var transferStatus: (text: String, failed: Bool)?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 6) {
                List(selection: $selection) {
                    ForEach(settings.styles) { style in
                        HStack(spacing: 6) {
                            Toggle(isOn: Binding(
                                get: { style.isEnabled },
                                set: { if !settings.setEnabled($0, forStyle: style.id) { showingLimit = true } }
                            )) { EmptyView() }
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                            .help("Показывать стиль в окне")
                            Text(verbatim: style.name)
                                .foregroundStyle(style.isEnabled ? .primary : .secondary)
                            Spacer()
                            if let number = settings.shortcutNumber(for: style) {
                                Text(verbatim: "⌘\(number)").foregroundStyle(.secondary)
                            }
                        }
                        .tag(style.id)
                    }
                    .onMove { settings.styles.move(fromOffsets: $0, toOffset: $1) }
                }
                .onDeleteCommand { askToRemove() }
                HStack(spacing: 0) {
                    iconButton("plus", help: "Добавить стиль") { add() }
                    iconButton("minus", help: "Удалить стиль") { askToRemove() }.disabled(selection == nil)
                    iconButton("arrow.up", help: "Переместить выше") { move(-1) }.disabled(selection == nil)
                    iconButton("arrow.down", help: "Переместить ниже") { move(1) }.disabled(selection == nil)
                    iconButton("text.badge.plus", help: "Добавить недостающие стандартные стили") { addMissingDefaults() }
                    SettingsTransferButtons(settings: settings, status: $transferStatus, iconsOnly: true) {
                        selection = settings.styles.first?.id
                    }
                    Spacer()
                    Button("Сбросить") { confirmingReset = true }
                        .help("Вернуть стили по умолчанию")
                }
                .buttonStyle(.borderless)
                if let status = transferStatus {
                    Text(verbatim: status.text)
                        .font(.caption).foregroundStyle(status.failed ? Color.red : Color.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(width: 240)
            .onAppear(perform: applyTarget)
            .onChange(of: settings.settingsTarget) { applyTarget() }
            .alert("Удалить стиль «\(pendingRemoval?.name ?? "")»?", isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ), presenting: pendingRemoval) { style in
                Button("Удалить", role: .destructive) { remove(style) }
                Button("Отмена", role: .cancel) {}
            } message: { style in
                style.isReply
                    ? Text("Промпт и настройки стиля будут потеряны. Документы базы знаний останутся на диске.")
                    : Text("Промпт и настройки стиля будут потеряны.")
            }
            .alert("Включено \(SettingsStore.maxEnabledStyles) стилей", isPresented: $showingLimit) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("В окне помещается девять стилей — по числу сочетаний ⌘1…⌘9. Выключите другой стиль, чтобы включить этот.")
            }
            .alert("Вернуть стили по умолчанию?", isPresented: $confirmingReset) {
                Button("Сбросить", role: .destructive) {
                    settings.resetStyles()
                    selection = settings.styles.first?.id
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Все ваши стили, включая изменённые промпты и стили-ответы, будут заменены стандартными.")
            }

            if let selected = settings.styles.first(where: { $0.id == selection }) {
                let style = binding(for: selected)
                Form {
                    TextField("Название", text: style.name)
                    Toggle("Перевод между языками", isOn: Binding(
                        get: { style.wrappedValue.translation != nil },
                        set: { enableTranslation($0, for: style) }
                    ))
                    if let pair = style.wrappedValue.translation {
                        HStack {
                            languagePicker("Язык 1", code: pair.first, includeAuto: true) {
                                style.wrappedValue.translation?.first = $0
                            }
                            Text(pair.isOneWay ? "→" : "↔")
                            languagePicker("Язык 2", code: pair.second, includeAuto: false) {
                                style.wrappedValue.translation?.second = $0
                            }
                        }
                        Group {
                            if pair.isOneWay {
                                Text("Текст на любом языке переводится на язык «\(Language.displayName(pair.second))».")
                            } else {
                                Text("Текст на языке 1 переводится на язык 2, любой другой — на язык 1.")
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        Text("В промпте {language}, {язык} или {мова} заменяется названием целевого языка — по-английски, по-русски или по-украински.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("Ответ по базе знаний", isOn: Binding(
                        get: { style.wrappedValue.knowledge != nil },
                        set: { enableKnowledge($0, for: style) }
                    ))
                    if style.wrappedValue.knowledge != nil {
                        KnowledgeSection(knowledge: Binding(
                            get: { style.wrappedValue.knowledge ?? KnowledgeBase() },
                            set: { style.wrappedValue.knowledge = $0 }
                        ), provider: settings.provider(for: selected))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Системный промпт")
                        TextEditor(text: style.prompt)
                            .font(.system(size: 13))
                            .frame(minHeight: 260)
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
                        Group {
                            if style.wrappedValue.knowledge != nil {
                                Text("К промпту автоматически добавляются правила ответа (только факты из базы, язык клиента, указания после «//») и текст документов.")
                            } else {
                                Text("К промпту автоматически добавляется требование вернуть только итоговый текст.")
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .formStyle(.grouped)
            } else {
                Group {
                    if settings.styles.isEmpty {
                        Text("Стилей нет. Добавьте стиль кнопкой «+», загрузите стили из файла или верните стандартные кнопкой «Сбросить».")
                    } else {
                        Text("Выберите стиль слева")
                    }
                }
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 24)
            }
        }
        .onAppear { selection = selection ?? settings.styles.first?.id }
    }

    private func languagePicker(_ title: LocalizedStringKey, code: String, includeAuto: Bool,
                                set: @escaping (String) -> Void) -> some View {
        Picker(title, selection: Binding(get: { code }, set: set)) {
            if includeAuto {
                Text("Автоопределение").tag(Language.auto)
                Divider()
            }
            ForEach(Language.codes, id: \.self) { Text(verbatim: Language.displayName($0)).tag($0) }
        }
        .labelsHidden()
    }

    /// Привязка к стилю по id, а не по индексу: после удаления стиля SwiftUI ещё раз читает привязки
    /// старого редактора, и индекс к этому моменту уже указывает за край массива.
    private func binding(for style: Style) -> Binding<Style> {
        Binding(
            get: { settings.styles.first { $0.id == style.id } ?? style },
            set: { newValue in
                guard let index = settings.styles.firstIndex(where: { $0.id == style.id }) else { return }
                settings.styles[index] = newValue
            }
        )
    }

    /// Включая перевод, подставляем промпт-переводчик вместо пустой заготовки.
    private func enableTranslation(_ enabled: Bool, for style: Binding<Style>) {
        var updated = style.wrappedValue
        if enabled {
            updated.translation = TranslationPair(first: Language.auto, second: "ru")
            updated.knowledge = nil
            if Style.isStockPrompt(updated.prompt) { updated.prompt = Style.translationPrompt }
        } else {
            updated.translation = nil
        }
        style.wrappedValue = updated
    }

    /// Стиль-ответ не переводит; пустую заготовку и промпт-переводчик заменяем промптом ответа.
    private func enableKnowledge(_ enabled: Bool, for style: Binding<Style>) {
        var updated = style.wrappedValue
        if enabled {
            updated.knowledge = KnowledgeBase()
            updated.translation = nil
            if Style.isStockPrompt(updated.prompt) { updated.prompt = Style.replyPrompt }
        } else {
            updated.knowledge = nil
        }
        style.wrappedValue = updated
    }

    private func add() {
        // Когда все девять сочетаний заняты, новый стиль создаётся выключенным.
        let style = Style(name: String(localized: "Новый стиль"), prompt: Style.newStylePrompt,
                          disabled: settings.canEnableMoreStyles ? nil : true)
        settings.styles.append(style)
        selection = style.id
    }

    /// Кнопка панели под списком. У символа «minus» высота всего 4 pt, поэтому зона нажатия задаётся рамкой,
    /// а не размером значка, — иначе клик чуть выше или ниже полоски проходит мимо.
    private func iconButton(_ symbol: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .help(help)
    }

    private func askToRemove() {
        pendingRemoval = settings.styles.first { $0.id == selection }
    }

    private func addMissingDefaults() {
        let added = settings.addMissingDefaultStyles()
        transferStatus = added == 0
            ? (String(localized: "Все стандартные стили уже есть."), false)
            : (String(localized: "Добавлено стилей: \(added). Они выключены — включите нужные галочкой."), false)
        if added > 0 { selection = settings.styles.last?.id }
    }

    /// Настройки открыли для конкретного стиля — выбираем его и снимаем запрос.
    private func applyTarget() {
        guard let target = settings.settingsTarget, target.tab == "styles" else { return }
        if let id = target.styleID, settings.styles.contains(where: { $0.id == id }) { selection = id }
        settings.settingsTarget = nil
    }

    private func remove(_ style: Style) {
        guard let index = settings.styles.firstIndex(where: { $0.id == style.id }) else { return }
        settings.styles.remove(at: index)
        selection = settings.styles.indices.contains(index) ? settings.styles[index].id : settings.styles.last?.id
    }

    private func move(_ offset: Int) {
        guard let index = settings.styles.firstIndex(where: { $0.id == selection }) else { return }
        let target = index + offset
        guard settings.styles.indices.contains(target) else { return }
        settings.styles.swapAt(index, target)
    }
}

/// Документы и папки базы знаний стиля-ответа и имена пользователя в чатах.
private struct KnowledgeSection: View {
    @Binding var knowledge: KnowledgeBase
    var provider: ProviderID
    @State private var size: (documents: Int, characters: Int, tokens: Int, failed: [String], skipped: [String], error: String?)
        = (0, 0, 0, [], [], nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Документы")
            if knowledge.files.isEmpty {
                Text("Добавьте документы (.md, .txt, .docx, .rtf, .pdf) или папку с ними, по которым модель будет отвечать. Папка в Synology Drive, Google Drive, iCloud или Dropbox превращается в общую базу: новые файлы коллег подхватываются сами.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(knowledge.files, id: \.self) { path in
                let exists = KnowledgeLoader.exists(path)
                let isFolder = KnowledgeLoader.isFolder(path)
                HStack(spacing: 6) {
                    Image(systemName: !exists ? "exclamationmark.triangle" : isFolder ? "folder" : "doc.text")
                        .foregroundStyle(exists ? Color.secondary : Color.red)
                    Text(KnowledgeLoader.title(path)).help(path)
                    if !exists {
                        Text("не найден").font(.caption).foregroundStyle(.red)
                    } else if isFolder {
                        Text(verbatim: folderDescription(path)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        let url = URL(fileURLWithPath: path)
                        if isFolder { NSWorkspace.shared.open(url) } else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .help(isFolder ? Text("Открыть в Finder") : Text("Показать в Finder"))
                    .disabled(!exists)
                    Button { knowledge.files.removeAll { $0 == path } } label: { Image(systemName: "minus.circle") }
                        .help(isFolder ? Text("Убрать из базы (папка не удаляется)") : Text("Убрать из базы (файл не удаляется)"))
                }
                .buttonStyle(.borderless)
            }
            Button("Добавить документы или папку…", action: add)
            if !knowledge.files.isEmpty {
                Text(verbatim: sizeDescription).font(.caption)
                    .foregroundStyle(size.error == nil ? Color.secondary : Color.red)
                if !size.skipped.isEmpty {
                    Text("Пропущены, формат не читается: \(size.skipped.joined(separator: ", ")). Google Документы и файлы Pages сохраните как .docx.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .task(id: knowledge.files) { size = KnowledgeLoader.size(of: knowledge.files) }

        Picker("Язык ответа", selection: $knowledge.replyLanguage) {
            Text("Как в сообщении клиента").tag(String?.none)
            Divider()
            ForEach(KnowledgeBase.replyLanguages, id: \.self) { Text(verbatim: Language.displayName($0)).tag(String?.some($0)) }
        }

        TextField("Мои имена в чатах", text: $knowledge.myNames, prompt: Text("Например: Алексей, Технократ"))
        Text("Через запятую — так модель отличит ваши реплики от реплик клиента, если выделен фрагмент переписки.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private var sizeDescription: String {
        if let error = size.error {
            let hint = String(localized: "Если macOS спрашивала доступ к файлам или iCloud Drive и он не выдан, разрешите его в «Системных настройках» → «Конфиденциальность и безопасность» → «Файлы и папки» и перезапустите приложение.")
            return size.failed.count > 1
                ? String(localized: "Не удалось прочитать: \(size.failed.joined(separator: ", "))") + "\n" + error + "\n" + hint
                : error + "\n" + hint
        }
        if size.documents == 0 { return String(localized: "В папках нет документов поддерживаемых форматов.") }
        var text = String(localized: "Документов: \(size.documents), символов: \(size.characters.formatted()), токенов: около \(size.tokens.formatted()).")
            + " " + String(localized: "Файлы и папки перечитываются при каждом ответе — правки подхватываются сразу.")
        if provider == .lmStudio, size.tokens > 3000 {
            text += " " + String(localized: "Для LM Studio загрузите модель с Context Length не меньше \(((size.tokens + 4000) / 1000 * 1000).formatted()).")
        }
        return text
    }

    private func folderDescription(_ path: String) -> String {
        let scan = KnowledgeLoader.scan(path)
        if scan.error != nil { return String(localized: "нет доступа") }
        return scan.documents.isEmpty ? String(localized: "нет документов") : String(localized: "документов: \(scan.documents.count)")
    }

    /// Одно окно и для документов, и для папок: так файлы в нём не выглядят недоступными.
    /// Подходящие файлы определяются по расширению, а не по типу файла: тип .md на разных Mac бывает разным.
    private func add() {
        let panel = NSOpenPanel()
        let filter = KnowledgePanelFilter()
        panel.delegate = filter
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.prompt = String(localized: "Добавить")
        panel.message = String(localized: "Документы или папки базы знаний — приложение будет читать их при каждом ответе")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !knowledge.files.contains(url.path) { knowledge.files.append(url.path) }
    }
}

/// Делает доступными в окне выбора папки и документы поддерживаемых форматов.
private final class KnowledgePanelFilter: NSObject, NSOpenSavePanelDelegate {
    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        KnowledgeLoader.isFolder(url.path) || KnowledgeLoader.extensions.contains(url.pathExtension.lowercased())
    }
}

// MARK: - История

private struct HistoryTab: View {
    @ObservedObject var history: HistoryStore
    @ObservedObject var settings: SettingsStore
    @State private var selection: HistoryItem.ID?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 6) {
                List(history.items, selection: $selection) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.result).lineLimit(1)
                        Text(verbatim: "\(item.styleName) · \(item.date.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(item.id)
                }
                HStack {
                    Spacer()
                    Button("Очистить историю", role: .destructive) { history.clear() }
                        .disabled(history.items.isEmpty)
                }
            }
            .frame(width: 260)

            if let item = history.items.first(where: { $0.id == selection }) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Исходный текст").font(.caption).foregroundStyle(.secondary)
                    ScrollView { Text(verbatim: item.source).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    Text(verbatim: String(localized: "Результат") + " · \(item.styleName)" + (item.model.map { " · \($0)" } ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                    ScrollView { Text(verbatim: item.result).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    HStack {
                        Spacer()
                        Button("Скопировать результат") { TextBridge.copy(item.result) }
                    }
                }
            } else {
                Group {
                    if !history.items.isEmpty {
                        Text("Выберите запись слева")
                    } else if settings.historyEnabled {
                        Text("История пуста")
                    } else {
                        Text("История отключена")
                    }
                }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
