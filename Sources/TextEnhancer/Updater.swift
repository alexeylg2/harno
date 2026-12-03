import AppKit
import Security

/// Обновление из публичного репозитория сборок. Приложение само скачивает архив, поэтому на нём нет метки карантина
/// и macOS не спрашивает «Всё равно открыть?». Новая сборка ставится, только если подписана тем же сертификатом
/// с тем же идентификатором: тогда Универсальный доступ, ключи в Связке ключей и настройки остаются за приложением.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    struct Release: Equatable {
        var version: String
        var build: Int
        var notes: String
        var download: URL
        var page: URL

        var title: String { "\(version) (\(build))" }
    }

    enum State: Equatable {
        case idle, checking, upToDate
        case available(Release)
        case installing
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    var availableRelease: Release? {
        if case .available(let release) = state { return release }
        return nil
    }

    /// Откуда узнавать о релизе, по порядку: посредник на Cloudflare (`worker/` в проекте) отдаёт тот же ответ GitHub
    /// и считает проверки за сутки — только их число, без IP и идентификаторов. Если он недоступен — сам GitHub.
    /// Отладка: `--update-feed <файл.json>` подменяет ответ, чтобы проверить установку без публикации.
    private let feeds: [URL] = {
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "--update-feed"), args.indices.contains(index + 1) {
            return [URL(fileURLWithPath: args[index + 1])]
        }
        return [URL(string: "https://harno-updates.alexeylg.workers.dev/latest")!,
                URL(string: "https://api.github.com/repos/alexeylg2/text-enhancer-releases/releases/latest")!]
    }()

    /// Версии до переименования искали Text-Enhancer.zip; релизы по 0.5.0 (50) выкладывали архив под обоими именами.
    private static let asset = "Harno.zip"
    private static let lastCheckDayKey = "lastUpdateCheckDay"
    private var timer: Timer?

    static var currentBuild: Int { Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0 }

    /// Тихая проверка вскоре после запуска и затем раз в час, но не чаще раза в календарные сутки: если есть новая
    /// версия, появляется кнопка «Обновить». Одна проверка в сутки — и число запросов к посреднику за день
    /// равно числу Mac, где Harno работал; Mac, который не выключают, тоже проверяет каждые сутки.
    func startAutomaticChecks() {
        Task {
            try? await Task.sleep(for: .seconds(5))
            await checkIfDue()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { _ in
            Task { @MainActor in await Updater.shared.checkIfDue() }
        }
    }

    private func checkIfDue() async {
        guard UserDefaults.standard.string(forKey: Self.lastCheckDayKey) != Self.today else { return }
        await check(silently: true)
    }

    private static var today: String {
        let day = Calendar.current.dateComponents([.year, .month, .day], from: .now)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    func check(silently: Bool = false) async {
        switch state {
        case .installing: return
        case .failed where silently: return // фоновая проверка не стирает ошибку, которую пользователь ещё не видел
        default: break
        }
        if !silently { state = .checking }
        var lastError: Error = UpdateError.badFeed
        for feed in feeds {
            do {
                var request = URLRequest(url: feed, timeoutInterval: 15)
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw UpdateError.badFeed }
                guard let release = try Self.parse(data) else { throw UpdateError.badFeed }
                state = release.build > Self.currentBuild ? .available(release) : .upToDate
                UserDefaults.standard.set(Self.today, forKey: Self.lastCheckDayKey)
                if silently, availableRelease != nil { await UpdateNotifier.shared.notify(about: release) }
                return
            } catch {
                lastError = error
            }
        }
        // Тихая проверка не мешает ошибками: нет сети — проверим через час.
        if !silently { state = .failed(lastError.localizedDescription) }
    }

    /// Скачивает, проверяет подпись, подменяет приложение и перезапускает его.
    func install() async {
        guard let release = availableRelease else { return }
        state = .installing
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("TextEnhancer-update-\(UUID().uuidString)")
        do {
            let destination = Bundle.main.bundleURL
            guard FileManager.default.isWritableFile(atPath: destination.deletingLastPathComponent().path) else {
                throw UpdateError.notWritable(destination.deletingLastPathComponent().path)
            }
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

            let (downloaded, _) = try await URLSession.shared.download(from: release.download)
            let zip = work.appendingPathComponent(Self.asset)
            try FileManager.default.moveItem(at: downloaded, to: zip)
            try await Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, work.appendingPathComponent("unpacked").path])

            guard let app = Self.findApp(in: work.appendingPathComponent("unpacked")) else { throw UpdateError.noApp }
            try Self.verifySignature(of: app)
            try Self.relaunch(replacing: destination, with: app, work: work)
        } catch {
            try? FileManager.default.removeItem(at: work)
            state = .failed(error.localizedDescription)
        }
    }

    // MARK: - Подробности

    private static func parse(_ data: Data) throws -> Release? {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        struct Payload: Decodable { let tag_name: String; let body: String?; let html_url: URL; let assets: [Asset] }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        // Метка релиза — v<версия>-<сборка>, её ставит scripts/release.sh.
        guard let match = payload.tag_name.wholeMatch(of: #/v(.+)-(\d+)/#), let build = Int(match.2),
              let asset = payload.assets.first(where: { $0.name == asset }) else { return nil }
        return Release(version: String(match.1), build: build, notes: payload.body ?? "",
                       download: asset.browser_download_url, page: payload.html_url)
    }

    private static func findApp(in folder: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return nil }
        for case let url as URL in enumerator where url.pathExtension == "app" { return url }
        return nil
    }

    /// Новая сборка должна удовлетворять designated requirement текущей: тот же идентификатор и тот же сертификат.
    /// Именно по нему macOS узнаёт приложение в Универсальном доступе и в Связке ключей.
    private static func verifySignature(of app: URL) throws {
        var selfCode: SecCode?
        var selfStatic: SecStaticCode?
        var requirement: SecRequirement?
        var staticCode: SecStaticCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode,
              SecCodeCopyStaticCode(selfCode, [], &selfStatic) == errSecSuccess, let selfStatic,
              SecCodeCopyDesignatedRequirement(selfStatic, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(app as CFURL, [], &staticCode) == errSecSuccess, let staticCode
        else { throw UpdateError.badSignature }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        if SecStaticCodeCheckValidity(staticCode, flags, requirement) == errSecSuccess { return }
        // Переход с Apple Development на Developer ID (нотаризация, ноябрь 2026): сборки со старой подписью
        // принимают и новую — тот же идентификатор, сертификат Developer ID нашей команды.
        var developerID: SecRequirement?
        guard SecRequirementCreateWithString(Self.developerIDRequirement as CFString, [], &developerID) == errSecSuccess,
              let developerID, SecStaticCodeCheckValidity(staticCode, flags, developerID) == errSecSuccess
        else { throw UpdateError.badSignature }
    }

    private static let developerIDRequirement = """
        identifier "com.alexeylg.TextEnhancer" and anchor apple generic \
        and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] \
        and certificate leaf[subject.OU] = "F4V92VDU8H"
        """

    /// Подменить работающее приложение изнутри нельзя, поэтому это делает скрипт: ждёт выхода, ставит новую
    /// версию на место старой (при неудаче возвращает старую), снимает карантин и запускает приложение.
    private static func relaunch(replacing destination: URL, with app: URL, work: URL) throws {
        let script = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        rm -rf "$2.old"
        if mv "$2" "$2.old" && mv "$3" "$2"; then
            rm -rf "$2.old"
        else
            rm -rf "$2"; mv "$2.old" "$2"
        fi
        xattr -dr com.apple.quarantine "$2" 2>/dev/null
        rm -rf "$4"
        open "$2"
        """
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", script, "sh", String(ProcessInfo.processInfo.processIdentifier),
                          destination.path, app.path, work.path]
        try task.run()
        NSApp.terminate(nil)
    }

    private static func run(_ tool: String, _ arguments: [String]) async throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            task.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try task.run() } catch { continuation.resume(throwing: error) }
        }
        guard status == 0 else { throw UpdateError.unpack }
    }
}

enum UpdateError: LocalizedError {
    case badFeed, noApp, unpack, badSignature
    case notWritable(String)

    var errorDescription: String? {
        switch self {
        case .badFeed: return String(localized: "Не удалось прочитать сведения о версии на GitHub.")
        case .noApp: return String(localized: "В архиве обновления нет приложения.")
        case .unpack: return String(localized: "Не удалось распаковать обновление.")
        case .badSignature: return String(localized: "Обновление подписано другим сертификатом — установка отменена.")
        case .notWritable(let folder):
            return String(localized: "Нет прав на запись в «\(folder)». Переместите приложение в «Программы» или обновите вручную.")
        }
    }
}
