import AppKit

/// Язык интерфейса: как в системе или выбранный вручную в настройках. Ручной выбор — это стандартный
/// для macOS ключ AppleLanguages в настройках приложения; он вступает в силу после перезапуска.
enum AppLanguage {
    static let supported: [(code: String, name: String)] = [
        ("ru", "Русский"), ("uk", "Українська"), ("en", "English"),
        ("de", "Deutsch"), ("fr", "Français"), ("es", "Español"),
    ]

    /// Выбранный вручную язык; пустая строка — как в системе.
    static var selected: String {
        get {
            let domain = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")
            let code = (domain?["AppleLanguages"] as? [String])?.first ?? ""
            return code.split(separator: "-").first.map(String.init) ?? ""
        }
        set {
            if newValue.isEmpty {
                UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            } else {
                UserDefaults.standard.set([newValue], forKey: "AppleLanguages")
            }
        }
    }

    /// Язык, на котором будет интерфейс при таком выборе: для «как в системе» — первый из языков системы,
    /// на который переведено приложение.
    static func resolved(_ code: String) -> String {
        guard code.isEmpty else { return code }
        let system = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String]
            ?? Locale.preferredLanguages
        let language = Bundle.preferredLocalizations(from: Bundle.main.localizations, forPreferences: system).first ?? "en"
        return language.split(separator: "-").first.map(String.init) ?? language
    }

    /// Выбор, с которым запущено приложение: если он изменился, нужен перезапуск.
    static let atLaunch = selected

    /// На русской системе интерфейс по умолчанию украинский: если язык не выбран вручную, при первом запуске
    /// этой версии выбирается «Українська». Один раз — дальше пользователь выбирает сам, в том числе русский
    /// или «как в системе». На украинской системе «как в системе» и так даёт украинский.
    /// Вызывается до загрузки интерфейса, чтобы язык применился сразу, без перезапуска.
    static func applyUkrainianDefault() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "ukrainianDefaultApplied") else { return }
        defaults.set(true, forKey: "ukrainianDefaultApplied")
        if selected.isEmpty, resolved("") == "ru" { selected = "uk" }
    }

    /// Запускает приложение заново через полсекунды после выхода.
    static func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.5; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }
}
