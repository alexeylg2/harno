import AppKit
import ApplicationServices
import Carbon.HIToolbox
import os

/// Захват выделенного текста из активного приложения и вставка результата обратно.
@MainActor
enum TextBridge {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// NSLog из приложения в строке меню в системный журнал не попадает; Logger попадает:
    /// `log show --predicate 'subsystem == "com.alexeylg.TextEnhancer"'`. Сам текст не пишем никогда.
    private static let log = Logger(subsystem: "com.alexeylg.TextEnhancer", category: "TextBridge")

    /// Поле, из которого взят текст, и выделение в нём на момент захвата. Пока открыто наше окно,
    /// приложение может потерять фокус поля или сбросить выделение (особенно частичное) —
    /// перед вставкой возвращаем и то и другое, иначе ⌘V уходит мимо.
    /// Только для полей ввода: браузер на Chromium (Comet, Chrome) иногда отдаёт вместо поля всю страницу,
    /// и фокус, возвращённый странице, уводил его из поля — ⌘V вставлял в никуда (OLX, 13.11.2026).
    private static var source: (element: AXUIElement, range: AXValue?)?

    static func requestAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    /// Сначала читает выделение напрямую через Accessibility API — это мгновенно и не трогает буфер обмена.
    /// Если приложение его не отдаёт (Chrome, Electron и т. п.) — копирует через ⌘C и восстанавливает буфер.
    static func captureSelection() async -> String {
        guard isTrusted else { return "" }
        let start = Date()
        var via = "ax"
        defer {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            log.notice("захват: \(via, privacy: .public) за \(ms) мс, поле ввода: \(source != nil), выделение: \(source?.range != nil)")
        }

        let element = focusedElement()
        source = element.flatMap { isTextInput($0) ? ($0, selectedRange(of: $0)) : nil }
        if element != nil, source == nil { log.notice("захват: в фокусе не поле ввода, а \(role(of: element!), privacy: .public)") }
        if let element, let selected = selectedText(of: element), !selected.isEmpty { return selected }
        via = "⌘C"

        let pasteboard = NSPasteboard.general
        let saved = PasteboardSnapshot(pasteboard)
        let initialCount = pasteboard.changeCount
        postKey(kVK_ANSI_C)

        for _ in 0..<30 { // до ~300 мс
            try? await Task.sleep(nanoseconds: 10_000_000)
            if pasteboard.changeCount != initialCount {
                let copied = pasteboard.string(forType: .string) ?? ""
                saved.restore(to: pasteboard)
                return copied
            }
        }
        return ""
    }

    /// Активирует исходное приложение и вставляет текст через ⌘V (текст в нём всё ещё выделен).
    /// `keepInClipboard` — оставить текст в буфере: ответ клиенту можно вставить ещё раз,
    /// если фокус в чате оказался не в поле ввода.
    /// `restoreSelection` — вернуть фокус и выделение в поле, из которого взят текст (для замены).
    /// Ответ клиенту вставляется туда, где сейчас фокус: исходное сообщение в чате обычно не редактируется.
    static func paste(_ text: String, into app: NSRunningApplication?, keepInClipboard: Bool = false,
                      restoreSelection: Bool = true) async {
        let pasteboard = NSPasteboard.general
        let saved = PasteboardSnapshot(pasteboard)
        // Текст кладём в буфер за мгновение до ⌘V, а не заранее, и в каждой попытке — свежей записью со своим
        // «обещанием»: менеджер буфера (Clipboard History из Parallels Toolbox, Paste, Maccy…) читает все типы
        // новой записи через ~95 мс и иначе «подтверждал» вставку вместо страницы.
        // Временную запись помечаем по соглашению nspasteboard.org: такие менеджеры её не читают и не хранят.
        // Ответ клиенту остаётся в буфере для пользователя — его не помечаем.
        func write() -> PasteWatcher {
            let watcher = PasteWatcher()
            pasteboard.clearContents()
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            let marks = keepInClipboard ? [] : PasteWatcher.markers
            item.setDataProvider(watcher, forTypes: marks + [PasteWatcher.chromiumSourceURL])
            pasteboard.writeObjects([item])
            return watcher
        }

        if let app {
            activate(app) // повторно: замена из меню приходит без предварительной активации
            guard await waitUntilFrontmost(app) else {
                // ⌘V ушёл бы в чужое приложение. Текст оставляем в буфере — пользователь вставит его сам.
                _ = write()
                log.error("вставка отменена: \(app.localizedName ?? "?", privacy: .public) не стал активным")
                NSSound.beep()
                return
            }
        }
        try? await Task.sleep(nanoseconds: 200_000_000) // приложение успевает вернуть фокус в поле
        var restored = "нет"
        if restoreSelection, let source, let app,
           elementPID(source.element) == app.processIdentifier {
            // Поле уже в фокусе — не трогаем: повторная фокусировка в браузере может сбросить выделение.
            if !isFocused(source.element) {
                let result = AXUIElementSetAttributeValue(source.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                restored = "фокус \(result.rawValue)"
            } else {
                restored = "поле в фокусе"
            }
            if let range = source.range {
                let result = AXUIElementSetAttributeValue(source.element, kAXSelectedTextRangeAttribute as CFString, range)
                restored += ", выделение \(result.rawValue)"
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        // Браузер на Chromium (Comet, Chrome) и Electron иногда получает ⌘V, но страница его не выполняет:
        // срабатывает пункт меню «Вставить», а поле не вставляет (OLX, 13.11.2026: ~40% при 200 мс после
        // переключения, ~20% при 450 мс — страница не сразу готова). Настоящую вставку страница сопровождает
        // запросом org.chromium.source-url через 1–20 мс после ⌘V — его мы «обещаем» в буфере и видим.
        // Окно 80 мс: менеджер буфера читает не раньше ~95 мс. Нет запроса — новая попытка, всего до четырёх
        // (повтор через 150 мс страница выполняла всегда). Повторяем только там, где подтверждение уже приходило:
        // иначе в приложении, которое этот тип не читает, текст вставился бы несколько раз.
        let bundle = app?.bundleIdentifier ?? ""
        let canRetry = Self.confirmingApps.contains(bundle)
        // Если запрос перехватил менеджер буфера, вставила ли страница — неизвестно: не повторяем,
        // чтобы не вставить дважды.
        var attempts = 0
        var managerLate = 0
        var outcome = PasteWatcher.Outcome.none
        repeat {
            attempts += 1
            let watcher = write()
            postKey(kVK_ANSI_V)
            watcher.markPressed()
            outcome = await watcher.wait(milliseconds: 80)
            if watcher.managerCameLate { managerLate += 1 }
        } while outcome == .none && canRetry && attempts < 4
        let confirmed = outcome == .page
        if confirmed, !bundle.isEmpty, !Self.confirmingApps.contains(bundle) { Self.confirmingApps.insert(bundle) }
        log.notice("""
            вставка в \(app?.localizedName ?? "?", privacy: .public): восстановление — \(restored, privacy: .public), \
            итог: \(outcome == .page ? "вставлено" : outcome == .manager ? "неизвестно (менеджер буфера)" : "не подтверждено", privacy: .public), нажатий ⌘V: \(attempts), менеджер после промаха: \(managerLate)
            """)

        guard !keepInClipboard else { return }
        // Даём приложению прочитать буфер, потом возвращаем пользователю его содержимое.
        try? await Task.sleep(nanoseconds: 400_000_000)
        saved.restore(to: pasteboard)
    }

    /// Приложения, где страница подтверждает вставку запросом org.chromium.source-url (браузеры на Chromium, Electron).
    /// Хранится между запусками: повтор ⌘V работает и в первой вставке после перезапуска.
    private static var confirmingApps: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "pasteConfirmingApps") ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: "pasteConfirmingApps") }
    }

    /// Выводит вперёд приложение, из которого взят текст. С macOS 14 активация кооперативная: другое приложение
    /// выходит вперёд, только если активное явно уступает ему фокус. Простой `activate()` иногда отклонялся —
    /// например, после щелчка по «Заменить», — и macOS выводила вперёд следующее окно, а ⌘V уходил мимо.
    static func activate(_ app: NSRunningApplication) {
        guard !app.isActive else { return }
        NSApp.yieldActivation(to: app)
        app.activate(from: .current, options: [])
    }

    /// Ждёт, пока `app` станет активным (до ~2 с). Занятое приложение на Chromium (браузер, Claude, Slack)
    /// выходит вперёд не сразу: 13.11.2026 Claude стал активным через 1,1 с, а ⌘V, нажатый через 250 мс, пропал.
    private static func waitUntilFrontmost(_ app: NSRunningApplication) async -> Bool {
        for _ in 0..<100 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Флаги события задаются явно, поэтому зажатые ⌥/⇧ от горячей клавиши не превращают ⌘C в ⌥⌘C.
    private static func postKey(_ keyCode: Int) {
        let source = CGEventSource(stateID: .privateState)
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: keyDown)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
    }

    private static func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.2) // зависшее приложение не должно тормозить окно
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.2)
        return element
    }

    private static func role(of element: AXUIElement) -> String {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value)
        return value as? String ?? "?"
    }

    /// Поле ввода текста: у него можно задать выделение. Страница, окно или группа таким не считаются.
    private static func isTextInput(_ element: AXUIElement) -> Bool {
        let roles: Set<String> = [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole, "AXSearchField"]
        if roles.contains(role(of: element)) { return true }
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, kAXSelectedTextRangeAttribute as CFString, &settable) == .success
            && settable.boolValue && role(of: element) != "AXWebArea"
    }

    private static func isFocused(_ element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXFocusedAttribute as CFString, &value)
        return (value as? Bool) ?? false
    }

    private static func selectedText(of element: AXUIElement) -> String? {
        var selected: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selected) == .success
        else { return nil }
        return selected as? String
    }

    /// Выделение как CFRange; у веб-полей его может не быть — тогда возвращаем только фокус.
    private static func selectedRange(of element: AXUIElement) -> AXValue? {
        var range: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range) == .success,
              let range, CFGetTypeID(range) == AXValueGetTypeID() else { return nil }
        return (range as! AXValue)
    }

    private static func elementPID(_ element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }
}

/// Узнаёт, что приложение действительно вставило текст: Chromium при вставке в страницу запрашивает
/// org.chromium.source-url. Тип «обещан» в буфере, данных не отдаём — страница вставляет обычный текст.
/// macOS спрашивает обещанный тип один раз на всех, и менеджер буфера, читающий всё подряд (Clipboard History
/// из Parallels Toolbox), может забрать его первым. Такой менеджер читает типы по порядку, поэтому перед
/// source-url стоят метки — тоже «обещанные»: на каждой менеджер задерживается на 20 мс, и страница, которой
/// нужно 2–20 мс, успевает раньше. source-url после всех меток — запрос менеджера; раньше — страницы.
/// Если менеджер добрался до source-url позже 50 мс после ⌘V, а страница так и не спросила, она не вставила.
/// Chromium метки не читает, а менеджеры, которые соблюдают соглашение nspasteboard.org (Maccy, Paste…),
/// смотрят только список типов, не данные.
private final class PasteWatcher: NSObject, NSPasteboardItemDataProvider {
    enum Outcome { case none, page, manager }

    static let chromiumSourceURL = NSPasteboard.PasteboardType("org.chromium.source-url")
    static let markers: [NSPasteboard.PasteboardType] = [
        .init("org.nspasteboard.TransientType"), .init("org.nspasteboard.AutoGeneratedType"),
        .init("com.alexeylg.harno.paste-marker"),
    ]

    private struct State { var markersRead = 0; var pressed: Date?; var outcome = Outcome.none; var managerLate = false }
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Момент ⌘V. Страница запрашивает source-url через 2–20 мс после него; менеджер из-за меток — не раньше 60 мс.
    func markPressed() { state.withLock { $0.pressed = Date() } }

    /// Менеджер забрал тип позже 50 мс после ⌘V, а страница до него не спрашивала — значит, она не вставила.
    var managerCameLate: Bool { state.withLock { $0.managerLate } }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        if type == Self.chromiumSourceURL {
            state.withLock { s in
                guard s.outcome == .none, !s.managerLate else { return }
                if s.markersRead < Self.markers.count {
                    s.outcome = .page
                } else if let pressed = s.pressed, Date().timeIntervalSince(pressed) >= 0.05 {
                    s.managerLate = true // исход остаётся .none: попытка не удалась, можно повторить
                } else {
                    s.outcome = .manager
                }
            }
        } else {
            state.withLock { $0.markersRead += 1 }
            usleep(20_000) // придерживаем менеджера; запрос страницы обработается следующим
            item.setData(Data(), forType: type)
        }
    }

    /// Ждёт, пока станет ясно, кто запросил тип, — до `milliseconds`.
    @MainActor
    func wait(milliseconds: Int) async -> Outcome {
        for _ in 0..<(milliseconds / 10) {
            let outcome = state.withLock { $0.outcome }
            if outcome != .none { return outcome }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return state.withLock { $0.outcome }
    }
}

/// Полная копия буфера обмена (все типы всех элементов), чтобы не терять картинки, файлы и т. п.
private struct PasteboardSnapshot {
    let items: [[NSPasteboard.PasteboardType: Data]]

    init(_ pasteboard: NSPasteboard) {
        items = (pasteboard.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type, $0) } })
        }
    }

    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let restored = items.map { entries in
            let item = NSPasteboardItem()
            for (type, data) in entries { item.setData(data, forType: type) }
            return item
        }
        pasteboard.writeObjects(restored)
    }
}
