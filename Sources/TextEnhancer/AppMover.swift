import AppKit

/// Предлагает перенести Harno в «Программы», если он открыт из другого места — чаще всего прямо из «Загрузок»
/// после распаковки ZIP или из смонтированного DMG. Такую копию macOS запускает из временной папки только для чтения:
/// обновление не может её заменить, а «Универсальный доступ» достаётся копии, которую потом удалят.
@MainActor
enum AppMover {
    private static let suppressedKey = "moveToApplicationsSuppressed"

    /// true — копия уже в «Программах», приложение перезапускается оттуда.
    /// Отладка: `--move-to <папка>` переносит в эту папку (так проверяется тестовая копия), `--move-now` — без вопроса.
    static func offerIfNeeded() -> Bool {
        let args = ProcessInfo.processInfo.arguments
        let override = args.firstIndex(of: "--move-to").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        let current = Bundle.main.bundleURL
        guard current.pathExtension == "app" else { return false }
        if override == nil {
            // Тестовая копия живёт в черновиках и переносить её не нужно.
            if Bundle.main.bundleIdentifier?.hasSuffix(".test") == true { return false }
            if UserDefaults.standard.bool(forKey: suppressedKey) { return false }
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            if current.path.hasPrefix("/Applications/") || current.path.hasPrefix(home + "/Applications/") { return false }
        }
        let folder = URL(fileURLWithPath: override ?? "/Applications", isDirectory: true)

        if !args.contains("--move-now") {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = String(localized: "Перенести Harno в «Программы»?")
            alert.informativeText = String(localized: "Harno открыт не из папки «Программы» — например, прямо из «Загрузок». В «Программах» он сможет сам обновляться, а «Универсальный доступ» не придётся выдавать заново.")
            alert.addButton(withTitle: String(localized: "Перенести"))
            alert.addButton(withTitle: String(localized: "Не сейчас"))
            alert.showsSuppressionButton = true
            let answer = alert.runModal()
            if alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: suppressedKey) }
            guard answer == .alertFirstButtonReturn else { return false }
        }

        let target = folder.appendingPathComponent(current.lastPathComponent)
        guard target.standardizedFileURL != current.standardizedFileURL else { return false }
        do {
            try move(current, to: target)
        } catch {
            let alert = NSAlert()
            alert.messageText = String(localized: "Не удалось перенести Harno")
            alert.informativeText = String(localized: "Перетащите Harno в папку «Программы» вручную и откройте его оттуда.") + "\n\n" + error.localizedDescription
            alert.runModal()
            return false
        }
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\"", "sh",
                              String(ProcessInfo.processInfo.processIdentifier), target.path]
        guard (try? relaunch.run()) != nil else { return false }
        NSApp.terminate(nil)
        return true
    }

    private static func move(_ current: URL, to target: URL) throws {
        let files = FileManager.default
        if files.fileExists(atPath: target.path) {
            // Старая копия в «Программах»: закрываем, если запущена, и отправляем в Корзину.
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            where app.bundleURL?.standardizedFileURL == target.standardizedFileURL {
                app.terminate()
            }
            try files.trashItem(at: target, resultingItemURL: nil)
        }
        try files.copyItem(at: current, to: target)
        // Пользователь уже открыл эту копию, повторное предупреждение «загружено из интернета» не нужно.
        let xattr = Process()
        xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        xattr.arguments = ["-dr", "com.apple.quarantine", target.path]
        try? xattr.run()
        xattr.waitUntilExit()
        // Оригинал — в Корзину; из DMG (только чтение) он просто останется на месте.
        try? files.trashItem(at: originalURL(of: current), resultingItemURL: nil)
    }

    /// Где приложение лежит на самом деле: при запуске из «Загрузок» macOS подставляет временную копию (App Translocation).
    private static func originalURL(of url: URL) -> URL {
        typealias IsTranslocated = @convention(c) (CFURL, UnsafeMutablePointer<Bool>, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Bool
        typealias OriginalPath = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
        guard let security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY),
              let isSymbol = dlsym(security, "SecTranslocateIsTranslocatedURL"),
              let originalSymbol = dlsym(security, "SecTranslocateCreateOriginalPathForURL") else { return url }
        var translocated = false
        guard unsafeBitCast(isSymbol, to: IsTranslocated.self)(url as CFURL, &translocated, nil), translocated,
              let original = unsafeBitCast(originalSymbol, to: OriginalPath.self)(url as CFURL, nil) else { return url }
        return original.takeRetainedValue() as URL
    }
}
