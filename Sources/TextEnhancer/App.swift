import AppKit
import ServiceManagement
import SwiftUI

@main
@MainActor
enum Main {
    static func main() {
        AppLanguage.applyUkrainianDefault() // до первого обращения к переводам
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

/// Автор приложения: подпись и ссылка в окне «О программе» и в настройках. Метки UTM показывают в аналитике сайта,
/// сколько людей пришло из приложения и откуда именно.
enum Brand {
    static let credit = "Harno by TEHNOKRAT"
    static let site = "tehnokrat.ua"
    /// Открытый код (GPL-3.0): снимок выкладывает `scripts/publish-source.sh`.
    static let sourceURL = URL(string: "https://github.com/alexeylg2/harno")!

    static func siteURL(from place: String) -> URL {
        URL(string: "https://tehnokrat.ua/?utm_source=harno&utm_medium=app&utm_content=\(place)")!
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings = SettingsStore.shared
    private let panel = EnhancerPanelController()
    private var statusItem: NSStatusItem!
    private var hotKey: GlobalHotKey!
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var hotKeyRegistered = true

    func applicationDidFinishLaunching(_ notification: Notification) {
        if renameLegacyBundle() { return }
        if AppMover.offerIfNeeded() { return }
        if UserDefaults.standard.bool(forKey: Self.loginItemAfterRename) {
            UserDefaults.standard.removeObject(forKey: Self.loginItemAfterRename)
            settings.launchAtLogin = true
        }
        NSApp.mainMenu = makeMainMenu()
        _ = ChatGPTAccount.shared // вход ChatGPT продлевается в фоне с запуска, а не с первого запроса
        NSApp.appearance = settings.theme.appearance
        settings.onThemeChange = { [weak self] in
            guard let self else { return }
            NSApp.appearance = self.settings.theme.appearance
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = IconArt.menuBarImage()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        statusItem.isVisible = settings.showMenuBarIcon
        settings.onMenuBarIconChange = { [weak self] in
            guard let self else { return }
            self.statusItem.isVisible = self.settings.showMenuBarIcon
        }

        hotKey = GlobalHotKey { [weak self] in self?.hotKeyPressed() }
        hotKeyRegistered = hotKey.register(settings.hotKey)
        settings.onHotKeyChange = { [weak self] in
            guard let self else { return }
            self.hotKeyRegistered = self.hotKey.register(self.settings.hotKey)
        }

        panel.onOpenSettings = { [weak self] in self?.openSettings() }
        UpdateNotifier.shared.onOpenSettings = { [weak self] in
            self?.settings.settingsTarget = SettingsTarget(tab: "general")
            self?.openSettings()
        }
        UpdateNotifier.shared.start()
        Updater.shared.startAutomaticChecks()
        // Остаток бесплатных запросов — только тем, кто ими пользуется: остальные к посреднику не обращаются.
        if settings.activeProvider == .harno || settings.styles.contains(where: { $0.provider == .harno }) {
            Task { await settings.refreshTrial() }
        }

        // Отладка: `open -a "Harno" --args --open "текст" [--style N]` открывает окно с этим текстом
        // и сразу запускает стиль N (с единицы), а без --style — стиль по умолчанию, как горячая клавиша.
        // С `--result "текст"` модель не вызывается: в правом поле сразу этот текст (скриншоты для сайта).
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--settings") { openSettings() }
        if args.contains("--about") { showAbout() }
        // Отладка: `--update-feed <файл.json> --install-update` проверяет и сразу ставит обновление.
        if args.contains("--install-update") {
            Task {
                await Updater.shared.check()
                await Updater.shared.install()
            }
        }
        if let index = args.firstIndex(of: "--open") {
            let text = args.indices.contains(index + 1) ? args[index + 1] : ""
            // --target <bundle id> — куда вставлять результат: проверка возврата фокуса без захвата выделения.
            let target = args.firstIndex(of: "--target").flatMap { index in
                args.indices.contains(index + 1)
                    ? NSRunningApplication.runningApplications(withBundleIdentifier: args[index + 1]).first : nil
            }
            panel.show(source: text, targetApp: target)
            if let styleIndex = args.firstIndex(of: "--style"), args.indices.contains(styleIndex + 1),
               let number = Int(args[styleIndex + 1]), settings.enabledStyles.indices.contains(number - 1) {
                let style = settings.enabledStyles[number - 1]
                if let resultIndex = args.firstIndex(of: "--result"), args.indices.contains(resultIndex + 1) {
                    panel.session.showResult(args[resultIndex + 1], for: style)
                } else {
                    panel.session.run(style)
                }
            } else if !text.isEmpty, let style = settings.defaultStyle {
                panel.session.run(style)
            }
        } else if let index = args.firstIndex(of: "--onboarding") {
            // Отладка: `--onboarding [access|model|try]` — знакомство на нужном шаге.
            let step = args.indices.contains(index + 1) ? OnboardingModel.Step(argument: args[index + 1]) : nil
            showOnboarding(step: step ?? .access)
        } else if settings.isFirstLaunch {
            showOnboarding() // вместо системного запроса доступа: знакомство объясняет, зачем он нужен
        } else if !TextBridge.isTrusted {
            TextBridge.requestAccess()
        }
    }

    /// Знакомство: доступ, модель, проба. Повторный вызов переводит открытое окно на нужный шаг.
    private func showOnboarding(step: OnboardingModel.Step = .access) {
        if let window = onboardingWindow, let model = (window.contentView as? NSHostingView<OnboardingView>)?.rootView.model {
            model.step = step
        } else {
            let model = OnboardingModel(step: step)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 560),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = String(localized: "Добро пожаловать в Harno")
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: OnboardingView(model: model))
            window.center()
            model.onFinish = { [weak self] in
                self?.onboardingWindow?.close()
                self?.onboardingWindow = nil
            }
            model.onOpenSettings = { [weak self] tab in
                self?.settings.settingsTarget = SettingsTarget(tab: tab)
                self?.openSettings()
            }
            model.onTry = { [weak self] style, text in
                guard let self else { return }
                self.panel.show(source: text, targetApp: nil)
                self.panel.session.run(style)
            }
            onboardingWindow = window
        }
        panel.lowerLevel()
        NSApp.activate(ignoringOtherApps: true)
        onboardingWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func openOnboarding() { showOnboarding() }

    private static let loginItemAfterRename = "loginItemAfterRename"

    /// Приложение раньше называлось Text Enhancer. Встроенное обновление прежних версий ставит новую сборку
    /// на старое место, поэтому при первом запуске она переименовывает себя в Harno.app и перезапускается оттуда.
    /// Разрешения и ключи привязаны к идентификатору и подписи, а не к пути, и сохраняются.
    private func renameLegacyBundle() -> Bool {
        let current = Bundle.main.bundleURL
        let folder = current.deletingLastPathComponent()
        let target = folder.appendingPathComponent("Harno.app")
        let files = FileManager.default
        guard current.lastPathComponent == "Text Enhancer.app", !files.fileExists(atPath: target.path),
              files.isWritableFile(atPath: folder.path) else { return false }
        // Пункт входа в систему помнит путь к приложению: снимаем его и ставим заново уже из нового места.
        let wasLoginItem = SMAppService.mainApp.status == .enabled
        if wasLoginItem { try? SMAppService.mainApp.unregister() }
        guard (try? files.moveItem(at: current, to: target)) != nil else {
            if wasLoginItem { try? SMAppService.mainApp.register() }
            return false
        }
        if wasLoginItem { UserDefaults.standard.set(true, forKey: Self.loginItemAfterRename) }
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\"", "sh",
                              String(ProcessInfo.processInfo.processIdentifier), target.path]
        guard (try? relaunch.run()) != nil else { return false }
        NSApp.terminate(nil)
        return true
    }

    /// Повторный запуск уже работающего приложения (из «Программ», Spotlight или Launchpad) открывает настройки —
    /// без этого к ним не добраться, когда значок в строке меню скрыт.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    private func hotKeyPressed() {
        let frontmost = NSWorkspace.shared.frontmostApplication
        let target = frontmost?.bundleIdentifier == Bundle.main.bundleIdentifier ? panel.session.targetApp : frontmost
        Task {
            let fromOtherApp = frontmost?.bundleIdentifier != Bundle.main.bundleIdentifier
            let text = fromOtherApp ? await TextBridge.captureSelection() : ""
            // Без нового выделения окно возвращается в прежнем виде — с результатом и стилем.
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                panel.reopen(targetApp: target)
                return
            }
            panel.show(source: text, targetApp: target)
            if let style = settings.defaultStyle { panel.session.run(style) }
        }
    }

    // MARK: - Меню в строке меню

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if let release = Updater.shared.availableRelease {
            menu.addItem(NSMenuItem(title: String(localized: "Обновить до \(release.title)…"),
                                    action: #selector(installUpdate), keyEquivalent: ""))
            menu.addItem(.separator())
        }

        let open = NSMenuItem(title: String(localized: "Открыть окно (\(settings.hotKey.display))"), action: #selector(openEmptyPanel), keyEquivalent: "")
        menu.addItem(open)

        let historyItem = NSMenuItem(title: String(localized: "История"), action: nil, keyEquivalent: "")
        let historyMenu = NSMenu()
        let items = HistoryStore.shared.items.prefix(10)
        if items.isEmpty {
            historyMenu.addItem(NSMenuItem(title: String(localized: "Пусто"), action: nil, keyEquivalent: ""))
        }
        for item in items {
            let title = item.result.replacingOccurrences(of: "\n", with: " ")
            let entry = NSMenuItem(title: String(title.prefix(60)) + (title.count > 60 ? "…" : ""),
                                   action: #selector(openHistoryItem(_:)), keyEquivalent: "")
            entry.toolTip = [item.styleName, item.model, item.date.formatted(date: .abbreviated, time: .shortened)]
                .compactMap { $0 }.joined(separator: " · ")
            entry.representedObject = item.id
            historyMenu.addItem(entry)
        }
        historyItem.submenu = historyMenu
        menu.addItem(historyItem)

        let shortcutsItem = NSMenuItem(title: String(localized: "Горячие клавиши"), action: nil, keyEquivalent: "")
        shortcutsItem.submenu = makeShortcutsMenu()
        menu.addItem(shortcutsItem)

        menu.addItem(.separator())
        if !hotKeyRegistered {
            menu.addItem(NSMenuItem(title: String(localized: "⚠︎ \(settings.hotKey.display) занято другим приложением — выберите другое…"),
                                    action: #selector(openSettings), keyEquivalent: ""))
        }
        if !TextBridge.isTrusted {
            menu.addItem(NSMenuItem(title: String(localized: "⚠︎ Выдать доступ Accessibility…"), action: #selector(grantAccess), keyEquivalent: ""))
        }
        menu.addItem(NSMenuItem(title: String(localized: "Настройки…"), action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: String(localized: "Как начать…"), action: #selector(openOnboarding), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: String(localized: "О Harno"), action: #selector(showAbout), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: String(localized: "Выйти из Harno"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        for item in historyMenu.items { item.target = self }
    }

    /// Пока меню открыто, окно обработки видно: по нему понятно, какие команды сейчас доступны.
    func menuWillOpen(_ menu: NSMenu) {
        if menu === statusItem.menu { panel.bringToFront() }
    }

    private struct Shortcut {
        var title: String
        var keys: String
        var action: Selector?
        var enabled = true
        var submenu: NSMenu?
    }

    /// Справочник клавиш: пункт можно выбрать, когда команда доступна прямо сейчас; клавиши выровнены по правому краю.
    private func makeShortcutsMenu() -> NSMenu {
        let session = panel.session
        let open = panel.isVisible
        let hasSource = !session.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let styles = settings.enabledStyles.enumerated().map { index, style in
            Shortcut(title: style.name, keys: "⌘\(index + 1)", action: #selector(runStyle(_:)), enabled: open && hasSource)
        }
        let stylesMenu = makeShortcutRows(menu: NSMenu(), sections: [(nil, styles)])
        for (index, item) in stylesMenu.items.enumerated() { item.tag = index }

        return makeShortcutRows(menu: NSMenu(), sections: [
            (nil, [Shortcut(title: String(localized: "Открыть окно с выделенным текстом"), keys: settings.hotKey.display,
                            action: #selector(openWithSelection))]),
            (String(localized: "В окне"), [
                Shortcut(title: String(localized: "Обработать стилем"), keys: "⌘1…⌘\(max(styles.count, 1))",
                         enabled: open && !styles.isEmpty, submenu: stylesMenu),
                Shortcut(title: String(localized: "Заменить текст или вставить ответ"), keys: "⌘↩",
                         action: #selector(replaceText), enabled: open && session.canReplace),
                Shortcut(title: String(localized: "Новая строка"), keys: "↩",
                         action: #selector(insertNewline), enabled: panel.focusedTextView != nil),
                Shortcut(title: String(localized: "Скопировать результат и закрыть"), keys: "⇧⌘C",
                         action: #selector(copyResult), enabled: open && session.canCopy),
                Shortcut(title: String(localized: "Перенести результат в исходный текст"), keys: "⌘E",
                         action: #selector(useResultAsSource), enabled: open && session.canUseResultAsSource),
                Shortcut(title: String(localized: "Очистить исходный текст"), keys: "⌘K",
                         action: #selector(clearSource), enabled: open && !session.source.isEmpty),
                Shortcut(title: String(localized: "Остановить генерацию"), keys: "⌘.",
                         action: #selector(stopGenerating), enabled: open && session.isRunning),
                Shortcut(title: String(localized: "Закрыть окно"), keys: "Esc", action: #selector(closePanel), enabled: open),
                Shortcut(title: String(localized: "Настройки"), keys: "⌘,", action: #selector(openSettings)),
            ]),
        ])
    }

    private func makeShortcutRows(menu: NSMenu, sections: [(String?, [Shortcut])]) -> NSMenu {
        let font = NSFont.menuFont(ofSize: 0)
        let rows = sections.flatMap(\.1)
        let width = { (text: String) in (text as NSString).size(withAttributes: [.font: font]).width }
        let tabStop = (rows.map { width($0.title) }.max() ?? 0) + 32 + (rows.map { width($0.keys) }.max() ?? 0)
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: tabStop)]

        menu.autoenablesItems = false
        for (header, rows) in sections {
            if let header {
                menu.addItem(.separator())
                menu.addItem(.sectionHeader(title: header))
            }
            for row in rows {
                let title = NSMutableAttributedString(string: row.title + "\t",
                                                      attributes: [.font: font, .paragraphStyle: paragraph])
                title.append(NSAttributedString(string: row.keys, attributes: [
                    .font: font, .paragraphStyle: paragraph, .foregroundColor: NSColor.secondaryLabelColor,
                ]))
                let item = NSMenuItem(title: "\(row.title) \(row.keys)", action: row.action, keyEquivalent: "")
                item.attributedTitle = title
                item.target = self
                item.isEnabled = row.enabled
                item.submenu = row.submenu
                menu.addItem(item)
            }
        }
        return menu
    }

    @objc private func openWithSelection() { hotKeyPressed() }

    @objc private func runStyle(_ sender: NSMenuItem) {
        guard settings.enabledStyles.indices.contains(sender.tag) else { return }
        panel.session.run(settings.enabledStyles[sender.tag])
    }

    @objc private func replaceText() { panel.session.replace() }
    @objc private func insertNewline() { panel.focusedTextView?.insertNewline(nil) }
    @objc private func copyResult() { panel.session.copyResult() }
    @objc private func useResultAsSource() { panel.session.useResultAsSource() }
    @objc private func clearSource() { panel.session.clearSource() }
    @objc private func stopGenerating() { panel.session.cancel() }
    @objc private func closePanel() { panel.close() }

    @objc private func installUpdate() {
        Task { await Updater.shared.install() }
        openSettings() // там видно ход установки и ошибку, если она случится
    }

    @objc private func openEmptyPanel() {
        panel.show(source: "", targetApp: nil)
    }

    @objc private func openHistoryItem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let item = HistoryStore.shared.items.first(where: { $0.id == id }) else { return }
        panel.show(source: item.source, result: item.result, targetApp: nil)
    }

    /// Знакомство на шаге доступа — с подсказкой, что делать, если Harno в списке включён, а доступа нет.
    @objc private func grantAccess() {
        showOnboarding(step: .access)
        TextBridge.requestAccess()
        TextBridge.openAccessibilitySettings()
    }

    @objc func showAbout() {
        let credits = NSMutableAttributedString(string: Brand.credit + "\n", attributes: [.font: NSFont.systemFont(ofSize: 11)])
        credits.append(NSAttributedString(string: Brand.site, attributes: [
            .font: NSFont.systemFont(ofSize: 11), .link: Brand.siteURL(from: "about"),
        ]))
        credits.append(NSAttributedString(string: "\n" + String(localized: "Открытый код (GPL-3.0)"), attributes: [
            .font: NSFont.systemFont(ofSize: 11), .link: Brand.sourceURL,
        ]))
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        credits.addAttribute(.paragraphStyle, value: centered, range: NSRange(location: 0, length: credits.length))

        panel.lowerLevel() // окно обработки плавает над остальными — иначе окно «О программе» откроется под ним
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    @objc func openSettings() {
        if settingsWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 720, height: 500),
                styleMask: [.titled, .closable], backing: .buffered, defer: false
            )
            window.title = String(localized: "Harno — настройки")
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView(settings: settings) { [weak self] recording in
                guard let self else { return }
                if recording {
                    self.hotKey.unregister()
                } else {
                    self.hotKeyRegistered = self.hotKey.register(self.settings.hotKey)
                }
            })
            window.center()
            settingsWindow = window
        }
        panel.lowerLevel() // окно обработки плавает над остальными — иначе настройки откроются под ним
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Без главного меню в приложении-агенте не работают ⌘C/⌘V/⌘A/⌘Z в текстовых полях.
    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: String(localized: "О Harno"), action: #selector(showAbout), keyEquivalent: ""))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: String(localized: "Настройки…"), action: #selector(openSettings), keyEquivalent: ","))
        appMenu.addItem(NSMenuItem(title: String(localized: "Закрыть окно"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        appMenu.addItem(NSMenuItem(title: String(localized: "Выйти"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: String(localized: "Правка"))
        edit.addItem(NSMenuItem(title: String(localized: "Отменить"), action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: String(localized: "Повторить"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: String(localized: "Вырезать"), action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: String(localized: "Копировать"), action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: String(localized: "Вставить"), action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: String(localized: "Выделить всё"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = edit
        main.addItem(editItem)
        return main
    }
}
