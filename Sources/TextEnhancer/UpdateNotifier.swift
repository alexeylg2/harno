import UserNotifications

/// Уведомление macOS о новой версии после фоновой проверки. Только локальное: сервер и идентификаторы устройств не нужны.
/// Релизы выходят часто, поэтому не чаще раза в неделю; если за неделю вышло несколько, сообщаем о последнем.
@MainActor
final class UpdateNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = UpdateNotifier()

    /// Показать настройки с кнопкой обновления.
    var onOpenSettings: (() -> Void)?

    private static let lastBuildKey = "lastNotifiedUpdateBuild"
    private static let lastDateKey = "lastUpdateNotificationDate"
    private static let category = "update"
    private static let installAction = "install"
    static let minimumInterval: TimeInterval = 7 * 24 * 60 * 60

    static func isDue(build: Int, lastBuild: Int, lastDate: Date?, now: Date = .now) -> Bool {
        guard build > lastBuild else { return false }
        guard let lastDate else { return true }
        return now.timeIntervalSince(lastDate) >= minimumInterval
    }

    /// Вызывается при запуске: нажатие на уведомление может запустить приложение, и получатель уже должен быть назначен.
    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let install = UNNotificationAction(identifier: Self.installAction, title: String(localized: "Обновить"))
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.category, actions: [install], intentIdentifiers: []),
        ])
        // Уведомление об уже установленной версии больше ни к чему.
        if UserDefaults.standard.integer(forKey: Self.lastBuildKey) <= Updater.currentBuild {
            center.removeAllDeliveredNotifications()
        }
    }

    /// Разрешение macOS спрашиваем здесь, при первом найденном обновлении, а не при первом запуске.
    func notify(about release: Updater.Release) async {
        let defaults = UserDefaults.standard
        guard SettingsStore.shared.updateNotifications,
              Self.isDue(build: release.build, lastBuild: defaults.integer(forKey: Self.lastBuildKey),
                         lastDate: defaults.object(forKey: Self.lastDateKey) as? Date) else { return }
        let center = UNUserNotificationCenter.current()
        do {
            guard try await center.requestAuthorization(options: [.alert]) else { return }
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Доступна Harno \(release.title)")
            content.body = String(localized: "Настройки, API-ключи и разрешения сохраняются при обновлении.")
            content.categoryIdentifier = Self.category
            try await center.add(UNNotificationRequest(identifier: "update-\(release.build)", content: content, trigger: nil))
            defaults.set(release.build, forKey: Self.lastBuildKey)
            defaults.set(Date.now, forKey: Self.lastDateKey)
        } catch {
            NSLog("Harno: уведомление об обновлении не показано: %@", error.localizedDescription)
        }
    }

    private func handle(action: String) async {
        guard action == Self.installAction else {
            onOpenSettings?()
            return
        }
        // Приложение могло перезапуститься после уведомления, и о релизе оно ещё не знает.
        let updater = Updater.shared
        if updater.availableRelease == nil { await updater.check() }
        await updater.install()
        if case .installing = updater.state { return }
        onOpenSettings?() // не вышло: ошибка и кнопка — в настройках
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list]) // иначе macOS скрывает уведомление, пока приложение активно
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        Task { @MainActor in await self.handle(action: action) }
        completionHandler()
    }
}
