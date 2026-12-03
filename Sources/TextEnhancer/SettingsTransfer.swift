import Foundation

/// Файл экспорта: настройки приложения и стили. API-ключи (они в Связке ключей), история и «Запуск при входе»
/// в него не попадают — ключи секретны, а остальное относится к конкретному Mac.
struct SettingsExport: Codable {
    static let currentFormat = 1

    /// Метка формата, а не название: осталась от прежнего имени приложения, чтобы файлы читались любыми версиями.
    var app = "Text Enhancer"
    var format = currentFormat
    var appVersion: String?
    var exportedAt: Date?
    var settings: Values
    var styles: [Style]

    /// Все поля необязательные: при импорте меняется только то, что есть в файле.
    struct Values: Codable {
        var language: String?
        var hotKey: HotKeyCombo?
        var defaultStyleID: Style.ID?
        /// Строкой, а не AppTheme: файл с темой из новой версии всё равно импортируется.
        var theme: String?
        var showMenuBarIcon: Bool?
        var historyEnabled: Bool?
        var autoTranslate: Bool?
        var updateNotifications: Bool?
        var activeProvider: ProviderID?
        var serverURL: String?
        var ollamaURL: String?
        var model: String?
        var cloudModels: [String: String]?
    }
}

enum SettingsTransferError: LocalizedError {
    case notSettingsFile
    case newerFormat

    var errorDescription: String? {
        switch self {
        case .notSettingsFile: return String(localized: "Это не файл настроек Harno.")
        case .newerFormat: return String(localized: "Файл сохранён более новой версией Harno. Обновите приложение и повторите импорт.")
        }
    }
}

extension SettingsStore {
    enum ImportMode {
        /// Настройки и список стилей — как в файле.
        case replace
        /// Настройки не меняются; стили из файла добавляются, а стили с тем же id обновляются.
        case addStyles
    }

    /// Пути базы знаний пишутся от домашней папки («~/Library/Mobile Documents/…»), чтобы общая папка
    /// iCloud или Synology Drive нашлась и у коллеги с другим именем пользователя.
    func exportData() throws -> Data {
        let info = Bundle.main.infoDictionary ?? [:]
        let export = SettingsExport(
            appVersion: "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))",
            exportedAt: Date(),
            settings: .init(
                language: AppLanguage.selected.isEmpty ? nil : AppLanguage.selected,
                hotKey: hotKey, defaultStyleID: defaultStyle?.id, theme: theme.rawValue,
                showMenuBarIcon: showMenuBarIcon, historyEnabled: historyEnabled,
                autoTranslate: autoTranslate,
                updateNotifications: updateNotifications, activeProvider: activeProvider,
                serverURL: serverURL, ollamaURL: ollamaURL, model: model, cloudModels: cloudModels
            ),
            styles: styles.map { Self.mapKnowledgePaths($0) { path in
                let home = NSHomeDirectory()
                return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
            } }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(export)
    }

    static func decodeExport(_ data: Data) throws -> SettingsExport {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // Сначала только формат: файл из новой версии может не разобраться целиком.
        struct Header: Decodable { var app: String?; var format: Int? }
        guard let header = try? decoder.decode(Header.self, from: data), header.app == "Text Enhancer",
              let format = header.format
        else { throw SettingsTransferError.notSettingsFile }
        guard format <= SettingsExport.currentFormat else { throw SettingsTransferError.newerFormat }
        guard let export = try? decoder.decode(SettingsExport.self, from: data) else { throw SettingsTransferError.notSettingsFile }
        return export
    }

    func importSettings(_ export: SettingsExport, mode: ImportMode) {
        let imported = export.styles.map { Self.mapKnowledgePaths($0) { ($0 as NSString).expandingTildeInPath } }
        switch mode {
        case .replace:
            let values = export.settings
            if let language = values.language { AppLanguage.selected = language }
            if let value = values.hotKey { hotKey = value }
            if let value = values.theme.flatMap(AppTheme.init(rawValue:)) { theme = value }
            if let value = values.showMenuBarIcon { showMenuBarIcon = value }
            if let value = values.historyEnabled { historyEnabled = value }
            if let value = values.autoTranslate { autoTranslate = value }
            if let value = values.updateNotifications { updateNotifications = value }
            if let value = values.activeProvider, !value.translationOnly, value.isSupported { activeProvider = value }
            if let value = values.serverURL { serverURL = value }
            if let value = values.ollamaURL { ollamaURL = value }
            if let value = values.model { model = value }
            if let value = values.cloudModels { cloudModels = value }
            if !imported.isEmpty { styles = imported }
            // Стиль по умолчанию — из файла; в старых файлах его нет, и прежний выбор сохраняется, только если стиль остался.
            defaultStyleID = values.defaultStyleID ?? defaultStyle?.id
        case .addStyles:
            var result = styles
            for style in imported {
                if let index = result.firstIndex(where: { $0.id == style.id }) {
                    result[index] = style
                } else {
                    var style = style
                    // Свободных ⌘1…⌘9 нет — стиль добавляется выключенным, его можно включить вместо другого.
                    if style.isEnabled, result.filter(\.isEnabled).count >= Self.maxEnabledStyles { style.disabled = true }
                    result.append(style)
                }
            }
            styles = result
        }
    }

    private static func mapKnowledgePaths(_ style: Style, _ transform: (String) -> String) -> Style {
        var style = style
        if let files = style.knowledge?.files { style.knowledge?.files = files.map(transform) }
        return style
    }
}
