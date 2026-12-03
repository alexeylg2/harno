import SwiftUI

struct EnhancerView: View {
    @ObservedObject var session: EnhancerSession
    @ObservedObject var settings: SettingsStore
    var openSettings: () -> Void

    private enum Field { case source }
    @FocusState private var focused: Field?

    var body: some View {
        VStack(spacing: 10) {
            styleBar
            HStack(spacing: 10) {
                pane(title: "Исходный текст", text: Binding(get: { session.source }, set: { session.sourceEdited($0) }), field: .source,
                     placeholder: TextBridge.isTrusted
                        ? String(localized: "Выделите текст в любом приложении и нажмите \(settings.hotKey.display) — или впишите его сюда.")
                        : String(localized: "Нет доступа Accessibility: текст не копируется автоматически. Выдайте доступ в настройках или вставьте текст сюда.")) {
                    Button { session.clearSource() } label: {
                        Label("Очистить", systemImage: "xmark")
                    }
                    .buttonStyle(PaneActionButtonStyle())
                    .keyboardShortcut("k", modifiers: .command)
                    .disabled(session.source.isEmpty)
                    .help("⌘K — очистить исходный текст")
                }
                pane(title: "Результат", text: Binding(get: { session.result }, set: { session.resultEdited($0) }),
                     placeholder: resultPlaceholder, busy: session.isRunning && session.result.isEmpty,
                     dimmed: session.resultIsStale) {
                    Button { session.useResultAsSource() } label: {
                        Label("В исходный текст", systemImage: "arrow.left")
                    }
                    .buttonStyle(PaneActionButtonStyle())
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(!session.canUseResultAsSource)
                    .help("⌘E — перенести результат в исходный текст, чтобы обработать его другим стилем")
                }
            }
            footer
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
        .padding(.top, 2)
        .frame(minWidth: 600, minHeight: 300)
        // Срабатывает и при первом показе окна: тогда запрос уже сделан, а представление только создаётся.
        .task(id: session.sourceFocusRequest) { focused = .source }
    }

    private var resultPlaceholder: String {
        let count = settings.enabledStyles.count
        return count == 0
            ? String(localized: "Включите стили в настройках")
            : String(localized: "Выберите стиль — ⌘1…⌘\(count)")
    }

    /// Включённые стили; не поместившиеся в ряд переносятся на следующий — их не больше девяти.
    private var styleBar: some View {
        FlowLayout(spacing: 6) {
            ForEach(Array(settings.enabledStyles.enumerated()), id: \.element.id) { index, style in
                styleButton(style, number: index + 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func styleButton(_ style: Style, number: Int) -> some View {
        let isActive = session.activeStyleID == style.id
        let button = Button { session.run(style) } label: {
            HStack(spacing: 4) {
                Text(verbatim: style.name)
                Text(verbatim: "⌘\(number)").foregroundStyle(.secondary).font(.caption)
            }
        }
        .help(Text(verbatim: settings.label(for: settings.provider(for: style))))
        .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)

        if isActive {
            button.buttonStyle(BrandProminentButtonStyle(large: true))
        } else {
            button.controlSize(.large).buttonStyle(.bordered)
        }
    }

    private func pane<Accessory: View>(title: LocalizedStringKey, text: Binding<String>, field: Field? = nil,
                                       placeholder: String, busy: Bool = false, dimmed: Bool = false,
                                       @ViewBuilder accessory: () -> Accessory = { EmptyView() }) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                accessory()
            }
            .frame(height: 16)
            ZStack(alignment: .topLeading) {
                let editor = TextEditor(text: text)
                    .font(.system(size: 14))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .opacity(dimmed ? 0.45 : 1)
                if let field { editor.focused($focused, equals: field) } else { editor }
                if text.wrappedValue.isEmpty {
                    Text(verbatim: placeholder)
                        .font(.system(size: 14))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
                if busy {
                    ProgressView().controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
        }
    }

    /// Переключатель провайдера выбранного стиля; облачные без ключа показаны, но ведут в настройки.
    private func providerMenu(for style: Style) -> some View {
        let current = session.currentProvider
        return Menu {
            // Пункты-переключатели: галочка у текущего провайдера, срабатывают только по щелчку.
            ForEach(session.availableProviders) { provider in
                // Локальные модели — в конце, за чертой.
                if provider == session.availableProviders.first(where: { !$0.isCloud }) { Divider() }
                Toggle(isOn: Binding(
                    get: { provider == current },
                    set: { _ in
                        if settings.isConfigured(provider) { session.switchProvider(to: provider) } else { openSettings() }
                    }
                )) {
                    Text(verbatim: settings.isConfigured(provider) || provider == .harno
                         ? settings.label(for: provider)
                         : provider == .chatGPT ? String(localized: "ChatGPT — войти…")
                         : String(localized: "\(provider.title) — добавить ключ…"))
                }
            }
            Divider()
            Button("Настроить модели…", action: openSettings)
        } label: {
            Label {
                Text(verbatim: settings.label(for: current))
            } icon: {
                Image(systemName: current.isCloud ? "cloud" : "desktopcomputer")
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(Text("Модель для «\(style.name)» — запоминается у стиля"))
        .id(settings.keysRevision)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            // У каждого стиля своя модель, поэтому до выбора стиля переключатель не показываем.
            if let style = session.activeStyle {
                providerMenu(for: style)
                Divider().frame(height: 14)
            }
            if session.isRunning { ProgressView().controlSize(.small) }
            // Стиль-ответ без документов: короткое сообщение и кнопка, которая ведёт туда, где их добавляют.
            let missingDocuments = session.errorMessage != nil && session.activeStyle?.knowledge?.files.isEmpty == true
            Text(verbatim: missingDocuments ? String(localized: "Нет документов базы знаний.") : session.statusText)
                .font(.caption)
                .foregroundStyle(session.errorMessage != nil ? Color.red
                                 : session.notice != nil && !session.isRunning ? Color.orange : Color.secondary)
                .lineLimit(2)
            if missingDocuments, let style = session.activeStyle {
                Button("Добавить документы…") {
                    settings.settingsTarget = SettingsTarget(tab: "styles", styleID: style.id)
                    openSettings()
                }
                .fixedSize()
            }
            // Пробный период закончился: туда, где подключают свою модель.
            if session.trialExhausted && !missingDocuments {
                Button("Подключить модель…") {
                    settings.settingsTarget = SettingsTarget(tab: "models")
                    openSettings()
                }
                .fixedSize()
            }
            // План ChatGPT: рядом с подписью «Используется план ChatGPT» — ссылка на его лимиты.
            if session.activeStyle != nil && session.currentProvider == .chatGPT && !missingDocuments {
                Link("Управлять лимитами", destination: ChatGPTAccount.manageUsageURL)
                    .font(.caption)
                    .fixedSize()
            }
            Spacer()
            if session.isRunning {
                Button("Стоп") { session.cancel() }
                    .keyboardShortcut(".", modifiers: .command)
            }
            // Без документов копировать нечего, а место в подвале нужно кнопке «Добавить документы…».
            if !missingDocuments {
                Button("Копировать") { session.copyResult() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(!session.canCopy)
                    .help("⇧⌘C — скопировать результат и закрыть")
            }
            Button { session.replace() } label: {
                session.isReply ? Text("Вставить ответ") : Text("Заменить")
            }
            .buttonStyle(BrandProminentButtonStyle())
            .disabled(!session.canReplace)
            .help(session.isReply
                  ? Text("⌘↩ — вставить ответ в поле ввода чата; он останется в буфере обмена")
                  : Text("⌘↩ — вставить результат вместо выделенного текста"))
        }
    }
}

/// Кнопка настроек в строке заголовка окна, справа: так ряд стилей целиком отдан кнопкам стилей.
struct SettingsButton: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "gearshape")
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .keyboardShortcut(",", modifiers: .command)
        .help("Настройки (⌘,)")
        .accessibilityLabel(Text("Настройки"))
        .padding(.trailing, 6)
    }
}

/// Раскладывает кнопки слева направо и переносит на новую строку то, что не помещается.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let positions = arrange(width: bounds.width, subviews: subviews).positions
        for (subview, position) in zip(subviews, positions) {
            subview.place(at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (positions: [CGPoint], size: CGSize) {
        var positions: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            positions.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxX = max(maxX, x - spacing)
        }
        return (positions, CGSize(width: maxX, height: y + rowHeight))
    }
}
