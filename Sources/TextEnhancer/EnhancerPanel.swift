import AppKit
import SwiftUI

/// Плавающее окно, появляющееся по центру экрана по горячей клавише.
@MainActor
final class EnhancerPanelController {
    let session = EnhancerSession()
    var onOpenSettings: (() -> Void)?
    private var panel: KeyPanel?

    func show(source: String, result: String = "", targetApp: NSRunningApplication?) {
        session.reset(source: source, result: result, targetApp: targetApp)
        present()
    }

    /// Показывает окно таким, каким его закрыли: с текстом, результатом и выбранным стилем.
    func reopen(targetApp: NSRunningApplication?) {
        session.resume(targetApp: targetApp)
        present()
    }

    private func present() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if !panel.isVisible { position(panel) }
        panel.level = .floating // появляется поверх всего, в том числе приложения на весь экран
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        session.cancel()
        panel?.orderOut(nil)
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    /// Поле, в котором стоит курсор: туда меню вставляет новую строку.
    var focusedTextView: NSTextView? { isVisible ? panel?.firstResponder as? NSTextView : nil }

    /// Выводит открытое окно из-под чужих окон, не забирая фокус у приложения, в котором работает пользователь.
    func bringToFront() {
        if isVisible { panel?.orderFrontRegardless() }
    }

    /// Обычный уровень, чтобы другие окна приложения (настройки) могли встать поверх.
    func lowerLevel() {
        panel?.level = .normal
    }

    private func makePanel() -> KeyPanel {
        let panel = KeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 400),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        panel.title = "Harno" // не виден, но нужен VoiceOver и списку окон
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.animationBehavior = .utilityWindow
        panel.minSize = NSSize(width: 600, height: 300)
        panel.setFrameAutosaveName("EnhancerPanel")
        panel.onCancel = { [weak self] in self?.close() }
        panel.onReplace = { [weak self] in
            guard let session = self?.session else { return }
            if session.canReplace { session.replace() } else { session.replaceAfterTranslation() }
        }
        session.onClose = { [weak self] in self?.close() }
        // Щелчок в другом приложении опускает окно на обычный уровень: оно остаётся открытым, но уходит под чужие окна.
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                                               queue: .main) { [weak panel] _ in
            MainActor.assumeIsolated { panel?.level = .normal }
        }
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = NSHostingView(rootView: SettingsButton { [weak self] in self?.onOpenSettings?() })
        accessory.view.frame.size = accessory.view.fittingSize
        accessory.layoutAttribute = .trailing
        panel.addTitlebarAccessoryViewController(accessory)
        panel.contentView = NSHostingView(rootView: EnhancerView(
            session: session,
            settings: .shared,
            openSettings: { [weak self] in self?.onOpenSettings?() }
        ))
        return panel
    }

    /// Ставит окно по центру экрана — того, на котором сейчас курсор, если мониторов несколько.
    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        var frame = panel.frame
        frame.origin.x = visible.midX - frame.width / 2
        frame.origin.y = visible.midY - frame.height / 2
        panel.setFrame(frame, display: false)
    }
}

final class KeyPanel: NSPanel {
    var onCancel: (() -> Void)?
    /// Вызывается на ⌘↩.
    var onReplace: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    override func performClose(_ sender: Any?) { onCancel?() }

    /// ⌘↩ заменяет текст: перехватываем его здесь, потому что он работает и пока кнопка «Заменить» недоступна —
    /// перевод ещё обновляется. ↩ и ⇧↩ — перенос строки.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, [36, 76].contains(event.keyCode), // Return, Enter на цифровом блоке
           !((firstResponder as? NSTextView)?.hasMarkedText() ?? false) { // не мешаем вводу через IME
            let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
            if modifiers == .command {
                onReplace?()
                return
            }
            // Штатный ⇧↩ вставляет U+2028 — заменяем на обычный перевод строки.
            if modifiers == .shift, let textView = firstResponder as? NSTextView {
                textView.insertNewline(nil)
                return
            }
        }
        super.sendEvent(event)
    }
}
