import AppKit
import CryptoKit
import Foundation
import Network
import Security

// Вход через ChatGPT (Sign in with ChatGPT): пользователь входит своим аккаунтом ChatGPT, и запросы Harno расходуют
// лимиты его подписки — без API-ключа. Протокол — https://developers.openai.com/siwc/token-sharing-open-source:
// OAuth с PKCE через системный браузер и адрес возврата на 127.0.0.1, токены — в Связке ключей,
// запросы — Responses API (store: false, stream: true).

/// Сохранённый вход: токены и аккаунт. Лежит в Связке ключей одной записью.
struct ChatGPTSession: Codable, Equatable {
    var clientID: String
    var accessToken: String
    var refreshToken: String
    var idToken: String
    var expiresAt: Date
    var scope: String
    var subject: String
    var email: String?

    /// Пользователь разрешил расходовать свой план: без этого разрешения вход есть, а запросов нет.
    var hasPlanUsage: Bool { scope.split(separator: " ").contains("chatgpt.tokens.use.direct") }
}

enum ChatGPTError: LocalizedError {
    case cancelled
    case timeout
    case signInFailed(String)
    case signInAgain
    case usageLimit
    case notEligible
    case unavailable
    case api(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: return String(localized: "Вход в ChatGPT отменён.")
        case .timeout: return String(localized: "Вход в ChatGPT не завершён за 5 минут. Попробуйте ещё раз.")
        case .signInFailed(let reason): return String(localized: "Не удалось войти в ChatGPT: \(reason)")
        case .signInAgain: return String(localized: "Войдите в ChatGPT снова: «Настройки → Модели → ChatGPT».")
        case .usageLimit: return String(localized: "Лимит вашего плана ChatGPT исчерпан. Проверьте его в настройках ChatGPT («Управлять лимитами») или выберите другую модель.")
        case .notEligible: return String(localized: "Ваш тариф ChatGPT не позволяет пользоваться планом в других приложениях — нужен Plus, Pro, Go или Business. Или выберите другую модель.")
        case .unavailable: return String(localized: "ChatGPT сейчас недоступен. Повторите чуть позже.")
        case .api(let message): return message
        }
    }

    /// Ошибка ответа Responses API: по коду из тела ({"error": {"code", "message"}} или {"detail": …}).
    static func from(status: Int, body: String) -> ChatGPTError {
        struct Envelope: Decodable {
            struct Detail: Decodable { let code: String?; let message: String? }
            let error: Detail?
            let detail: String?
        }
        let envelope = try? JSONDecoder().decode(Envelope.self, from: Data(body.utf8))
        if let mapped = from(code: envelope?.error?.code) { return mapped }
        switch status {
        case 401: return .signInAgain
        case 429: return .usageLimit
        case 503: return .unavailable
        default:
            let message = envelope?.error?.message ?? envelope?.detail ?? String(body.prefix(300))
            return .api(String(localized: "Ошибка \(status): \(message)"))
        }
    }

    static func from(code: String?, message: String? = nil) -> ChatGPTError? {
        switch code {
        case "subscription_sharing_usage_limit_exceeded": return .usageLimit
        case "subscription_sharing_user_not_eligible": return .notEligible
        case "subscription_sharing_invalid_user": return .signInAgain
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable": return .unavailable
        case nil: return message.map { .api($0) }
        default: return .api(message ?? code ?? "")
        }
    }
}

@MainActor
final class ChatGPTAccount: ObservableObject {
    static let shared = ChatGPTAccount()

    static let issuer = "https://auth.openai.com"
    static let authorizeURL = URL(string: "https://auth.openai.com/api/accounts/authorize")!
    static let tokenURL = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    static let revokeURL = URL(string: "https://auth.openai.com/api/accounts/oauth/revoke")!
    static let jwksURL = URL(string: "https://auth.openai.com/.well-known/jwks.json")!
    static let resource = "https://api.openai.com/v1"
    static let scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    static let manageUsageURL = URL(string: "https://chatgpt.com/settings/usage")!
    private static let callbackPath = "/auth/callback"
    private static let sessionAccount = "chatgpt-session"
    /// Номер, который OpenAI выдаёт приложению при первом входе; нужен и после выхода — для следующего входа.
    private static let clientAccount = "chatgpt-client-id"
    private static let hostAccount = "chatgpt-host-id"

    @Published private(set) var session: ChatGPTSession?
    @Published private(set) var signingIn = false
    private var refreshTask: Task<ChatGPTSession, Error>?
    private var renewal: Task<Void, Never>?
    private var callback: LoopbackCallback?
    /// За сколько до истечения токена продлевать вход в фоне.
    private static let renewAhead: TimeInterval = 300

    private init() {
        session = Self.loadSaved()
        scheduleRenewal()
    }

    private static func loadSaved() -> ChatGPTSession? {
        Keychain.get(sessionAccount).flatMap { try? JSONDecoder().decode(ChatGPTSession.self, from: Data($0.utf8)) }
    }

    /// Постоянный номер этого Mac для OpenAI (ext_agent_host_id): случайный, не связан с пользователем.
    private var hostID: String {
        if let saved = Keychain.get(Self.hostAccount), !saved.isEmpty { return saved }
        let id = "urn:uuid:" + UUID().uuidString.lowercased()
        Keychain.set(id, for: Self.hostAccount)
        return id
    }

    // MARK: - Вход и выход

    func signIn() async throws {
        guard !signingIn else { return }
        signingIn = true
        defer { signingIn = false; callback?.stop(); callback = nil }

        // Адрес возврата — 127.0.0.1 (не localhost). Сначала привычный порт 1455, занят — любой свободный.
        var server = LoopbackCallback(path: Self.callbackPath)
        let port: UInt16
        do {
            port = try await server.start(port: 1455)
        } catch {
            server = LoopbackCallback(path: Self.callbackPath)
            port = try await server.start(port: 0)
        }
        callback = server
        let redirect = "http://127.0.0.1:\(port)\(Self.callbackPath)"
        let verifier = Self.randomToken(), state = Self.randomToken(), nonce = Self.randomToken()
        let savedClient = Keychain.get(Self.clientAccount).flatMap { $0.isEmpty ? nil : $0 }
        var query = [
            ("client_id", savedClient ?? "dynamic_agent_client"),
            ("response_type", "code"),
            ("redirect_uri", redirect),
            ("scope", Self.scope),
            ("resource", Self.resource),
            ("state", state),
            ("nonce", nonce),
            ("code_challenge", Self.challenge(for: verifier)),
            ("code_challenge_method", "S256"),
            ("ext_agent_host_id", hostID),
        ]
        if savedClient == nil { query.append(("agent_name_hint", "Harno")) }
        NSWorkspace.shared.open(URL(string: Self.authorizeURL.absoluteString + "?" + Self.formEncode(query))!)

        let params = try await server.wait(timeout: 300)
        NSApp.activate(ignoringOtherApps: true)
        if let error = params["error"] {
            throw error == "access_denied" ? ChatGPTError.cancelled : ChatGPTError.signInFailed(params["error_description"] ?? error)
        }
        guard params["state"] == state else { throw ChatGPTError.signInFailed("state") }
        guard let code = params["code"] else { throw ChatGPTError.signInFailed("code") }
        if let savedClient, let returned = params["client_id"], returned != savedClient {
            throw ChatGPTError.signInFailed("client_id")
        }
        guard let clientID = params["client_id"] ?? savedClient, clientID != "dynamic_agent_client" else {
            throw ChatGPTError.signInFailed("client_id")
        }
        Keychain.set(clientID, for: Self.clientAccount)

        let tokens = try await Self.tokenRequest([
            ("grant_type", "authorization_code"),
            ("client_id", clientID),
            ("code", code),
            ("code_verifier", verifier),
            ("redirect_uri", redirect),
            ("resource", Self.resource),
        ])
        guard let idToken = tokens.id_token, let refreshToken = tokens.refresh_token else {
            throw ChatGPTError.signInFailed("tokens")
        }
        let claims = try await Self.verifyIDToken(idToken, clientID: clientID, nonce: nonce)
        let firstTime = session == nil
        store(ChatGPTSession(clientID: clientID, accessToken: tokens.access_token, refreshToken: refreshToken,
                             idToken: idToken, expiresAt: Date().addingTimeInterval(tokens.expires_in ?? 3600),
                             scope: tokens.scope ?? params["scope"] ?? "", subject: claims.sub, email: claims.email))
        if session?.hasPlanUsage == true {
            let settings = SettingsStore.shared
            if settings.activeProvider == .harno || !settings.isConfigured(settings.activeProvider) {
                settings.activeProvider = .chatGPT
            }
            if firstTime { Self.showWelcomeOnce() }
        }
    }

    func cancelSignIn() { callback?.cancel() }

    /// Выход: забываем токены и отзываем их у OpenAI. Номер приложения и Mac остаются — для следующего входа.
    func signOut() async {
        guard let current = session else { return }
        store(nil)
        var request = URLRequest(url: Self.revokeURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.formEncode([
            ("token", current.refreshToken), ("token_type_hint", "refresh_token"), ("client_id", current.clientID),
        ]).utf8)
        if let (_, response) = try? await URLSession.shared.data(for: request),
           (response as? HTTPURLResponse)?.statusCode == 200 { return }
        NSLog("Harno: отзыв токена ChatGPT не подтверждён — приложение можно отключить в настройках ChatGPT")
    }

    /// Действующий токен доступа: за пару минут до истечения обновляем. Обновления идут по одному —
    /// токен обновления одноразовый, два параллельных обновления испортили бы вход.
    func accessToken(renewingWithin margin: TimeInterval = 120) async throws -> String {
        guard var current = session else { throw ChatGPTError.signInAgain }
        // Токены мог уже обновить другой экземпляр с тем же входом (например, после перезапуска приложения).
        // Тогда наш токен обновления израсходован: берём свежие из Связки ключей, иначе OpenAI отклонил бы вход.
        if current.expiresAt.timeIntervalSinceNow <= margin, let saved = Self.loadSaved(),
           saved.subject == current.subject, saved.expiresAt > current.expiresAt {
            session = saved
            scheduleRenewal()
            current = saved
        }
        if current.expiresAt.timeIntervalSinceNow > margin { return current.accessToken }
        if let refreshTask { return try await refreshTask.value.accessToken }
        let task = Task { try await self.refresh(current) }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value.accessToken
    }

    private func refresh(_ current: ChatGPTSession) async throws -> ChatGPTSession {
        let tokens: TokenResponse
        do {
            tokens = try await Self.tokenRequest([
                ("grant_type", "refresh_token"),
                ("client_id", current.clientID),
                ("refresh_token", current.refreshToken),
                ("resource", Self.resource),
            ])
        } catch let failure as OAuthFailure where failure.isTerminal {
            store(nil) // вход отозван или устарел — нужен новый
            throw ChatGPTError.signInAgain
        } catch is OAuthFailure {
            throw ChatGPTError.unavailable
        }
        var updated = current
        updated.accessToken = tokens.access_token
        updated.refreshToken = tokens.refresh_token ?? current.refreshToken
        updated.expiresAt = Date().addingTimeInterval(tokens.expires_in ?? 3600)
        if let scope = tokens.scope { updated.scope = scope }
        // Новые токены сохраняем сразу: старый токен обновления уже израсходован.
        store(updated)
        if let idToken = tokens.id_token {
            do {
                let claims = try await Self.verifyIDToken(idToken, clientID: current.clientID, nonce: nil)
                guard claims.sub == current.subject else { throw ChatGPTError.signInFailed("sub") }
                updated.idToken = idToken
                updated.email = claims.email ?? updated.email
                store(updated)
            } catch let error as ChatGPTError {
                store(nil)
                throw error
            } catch {
                // Ключи подписи OpenAI временно недоступны: токены уже сохранены, проверим при следующем обновлении.
            }
        }
        return updated
    }

    /// Продлевает вход в фоне незадолго до истечения токена (он живёт час). Иначе первый запрос после паузы
    /// ждал бы обновления токенов — лишние 2–3 секунды. После каждого обновления store() назначает следующее.
    private func scheduleRenewal() {
        renewal?.cancel()
        guard session != nil else { renewal = nil; return }
        renewal = Task { [weak self] in
            var retry = false
            while !Task.isCancelled {
                guard let expiresAt = self?.session?.expiresAt else { return }
                // Task.sleep идёт по ContinuousClock: время сна Mac тоже считается, после пробуждения продлим сразу.
                let wait = retry ? 60 : max(expiresAt.timeIntervalSinceNow - Self.renewAhead, 1)
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let self else { return }
                do {
                    _ = try await self.accessToken(renewingWithin: Self.renewAhead)
                    retry = false
                } catch ChatGPTError.signInAgain {
                    return // вход отозван: продлевать нечего, настройки покажут «Войти снова»
                } catch {
                    retry = true // нет сети (например, сразу после сна) — повторим через минуту
                }
            }
        }
    }

    private func store(_ value: ChatGPTSession?) {
        session = value
        let json = value.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }
        Keychain.set(json ?? "", for: Self.sessionAccount)
        SettingsStore.shared.credentialsChanged()
        scheduleRenewal()
    }

    /// Окно «Вы используете свой план ChatGPT» — один раз, после первого входа с разрешением на план.
    private static func showWelcomeOnce() {
        let key = "chatGPTWelcomeShown"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let alert = NSAlert()
        alert.messageText = String(localized: "Вы используете свой план ChatGPT")
        alert.informativeText = String(localized: "Запросы Harno через ChatGPT расходуют лимиты вашего плана ChatGPT. Следить за ними и ограничить Harno можно в настройках ChatGPT.")
        alert.addButton(withTitle: String(localized: "Понятно"))
        alert.addButton(withTitle: String(localized: "Управлять лимитами"))
        if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(manageUsageURL) }
    }

    // MARK: - OAuth

    private struct TokenResponse: Decodable {
        let access_token: String
        let refresh_token: String?
        let id_token: String?
        let expires_in: Double?
        let scope: String?
    }

    private struct OAuthFailure: Error {
        let status: Int
        let code: String
        /// Токен обновления больше не годится — только новый вход. Сеть и сбои сервера сюда не относятся.
        var isTerminal: Bool {
            ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
             "refresh_token_invalidated", "refresh_token_reused"].contains(code)
        }
    }

    private static func tokenRequest(_ fields: [(String, String)]) async throws -> TokenResponse {
        var request = URLRequest(url: tokenURL, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(formEncode(fields).utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            struct Failure: Decodable { let error: String? }
            let code = (try? JSONDecoder().decode(Failure.self, from: data))?.error ?? "http_\(status)"
            NSLog("Harno: ChatGPT OAuth %d %@", status, code)
            if fields.first?.1 == "authorization_code" { throw ChatGPTError.signInFailed(code) }
            throw OAuthFailure(status: status, code: code)
        }
        return try JSONDecoder().decode(TokenResponse.self, from: data)
    }

    private struct IDClaims: Decodable {
        let iss: String
        let sub: String
        let aud: Audience
        let exp: Double
        let nonce: String?
        let email: String?

        enum Audience: Decodable {
            case one(String), many([String])
            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let value = try? container.decode(String.self) { self = .one(value) } else { self = .many(try container.decode([String].self)) }
            }
            func contains(_ id: String) -> Bool {
                switch self { case .one(let value): return value == id; case .many(let values): return values.contains(id) }
            }
        }
    }

    /// Проверка ID-токена: подпись RS256 ключом OpenAI, издатель, получатель, срок, nonce.
    private static func verifyIDToken(_ token: String, clientID: String, nonce: String?) async throws -> IDClaims {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let headerData = base64URLDecode(parts[0]), let payload = base64URLDecode(parts[1]),
              let signature = base64URLDecode(parts[2]) else { throw ChatGPTError.signInFailed("id_token") }
        struct Header: Decodable { let alg: String; let kid: String? }
        let header = try JSONDecoder().decode(Header.self, from: headerData)
        guard header.alg == "RS256", let kid = header.kid else { throw ChatGPTError.signInFailed("id_token alg") }

        struct JWKS: Decodable { struct Key: Decodable { let kid: String?; let kty: String; let alg: String?; let use: String?; let n: String?; let e: String? }; let keys: [Key] }
        let (jwksData, _) = try await URLSession.shared.data(from: jwksURL)
        let keys = try JSONDecoder().decode(JWKS.self, from: jwksData).keys
        guard let jwk = keys.first(where: { $0.kid == kid }), jwk.kty == "RSA", jwk.alg ?? "RS256" == "RS256",
              jwk.use ?? "sig" == "sig", let modulus = jwk.n.flatMap(base64URLDecode), let exponent = jwk.e.flatMap(base64URLDecode),
              modulus.drop(while: { $0 == 0 }).count >= 256 else { throw ChatGPTError.signInFailed("id_token key") }
        let key = try rsaPublicKey(modulus: modulus, exponent: exponent)
        let signed = Data((parts[0] + "." + parts[1]).utf8)
        guard SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, signature as CFData, nil) else {
            throw ChatGPTError.signInFailed("id_token signature")
        }
        let claims = try JSONDecoder().decode(IDClaims.self, from: payload)
        guard claims.iss == issuer, claims.aud.contains(clientID), !claims.sub.isEmpty,
              claims.exp > Date().timeIntervalSince1970 - 5 else { throw ChatGPTError.signInFailed("id_token claims") }
        if let nonce, claims.nonce != nonce { throw ChatGPTError.signInFailed("nonce") }
        return claims
    }

    /// Открытый ключ RSA из JWK: DER-последовательность RSAPublicKey { modulus, exponent }.
    private static func rsaPublicKey(modulus: Data, exponent: Data) throws -> SecKey {
        func length(_ count: Int) -> Data {
            if count < 0x80 { return Data([UInt8(count)]) }
            if count <= 0xFF { return Data([0x81, UInt8(count)]) }
            return Data([0x82, UInt8(count >> 8), UInt8(count & 0xFF)])
        }
        func integer(_ bytes: Data) -> Data {
            var value = Data(bytes.drop(while: { $0 == 0 }))
            if let first = value.first, first >= 0x80 { value.insert(0, at: 0) }
            return Data([0x02]) + length(value.count) + value
        }
        let body = integer(modulus) + integer(exponent)
        let der = Data([0x30]) + length(body.count) + body
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(der as CFData, [
            kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic,
        ] as CFDictionary, &error) else { throw ChatGPTError.signInFailed("id_token key") }
        return key
    }

    // MARK: - Мелочи

    private static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URLEncode(Data(bytes))
    }

    private static func challenge(for verifier: String) -> String {
        base64URLEncode(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64URLDecode(_ text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }

    /// Строгое кодирование для адреса и формы: только «безопасные» символы остаются как есть.
    private static func formEncode(_ fields: [(String, String)]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func encode(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value }
        return fields.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
    }
}

/// Принимает возврат из браузера на http://127.0.0.1:<порт>/auth/callback и отдаёт его параметры.
private final class LoopbackCallback: @unchecked Sendable {
    private let path: String
    private let queue = DispatchQueue(label: "harno.chatgpt.callback")
    private var listener: NWListener?
    private var continuation: CheckedContinuation<[String: String], Error>?
    private var result: Result<[String: String], Error>?

    init(path: String) { self.path = path }

    /// Слушает 127.0.0.1 на порту `port` (0 — любой свободный) и возвращает фактический порт.
    func start(port: UInt16) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1",
                                                     port: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        return try await withCheckedThrowingContinuation { (started: CheckedContinuation<UInt16, Error>) in
            queue.async {
                self.started = started
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.started?.resume(returning: listener.port?.rawValue ?? port)
                        self.started = nil
                    case .failed(let error):
                        listener.cancel()
                        if let started = self.started { started.resume(throwing: error); self.started = nil } else { self.finish(.failure(error)) }
                    default: break
                    }
                }
                listener.start(queue: self.queue)
            }
        }
    }

    /// Ожидание запуска слушателя; трогаем только на `queue`.
    private var started: CheckedContinuation<UInt16, Error>?

    func wait(timeout: TimeInterval) async throws -> [String: String] {
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finish(.failure(ChatGPTError.timeout)) }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if let result = self.result { continuation.resume(with: result) } else { self.continuation = continuation }
            }
        }
    }

    func cancel() { queue.async { self.finish(.failure(ChatGPTError.cancelled)) } }

    func stop() { queue.async { self.listener?.cancel(); self.listener = nil } }

    /// Вызывается на `queue`.
    private func finish(_ value: Result<[String: String], Error>) {
        guard result == nil else { return }
        result = value
        continuation?.resume(with: value)
        continuation = nil
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else { connection.cancel(); return }
            let requestLine = data.flatMap { String(data: $0, encoding: .utf8) }?.components(separatedBy: "\r\n").first ?? ""
            let target = requestLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let components = URLComponents(string: "http://127.0.0.1" + target)
            guard requestLine.hasPrefix("GET "), let components, components.path == self.path else {
                self.respond(connection, status: "404 Not Found", body: "Not found")
                return
            }
            var params: [String: String] = [:]
            for item in components.queryItems ?? [] { params[item.name] = item.value ?? "" }
            let ok = params["error"] == nil
            let message = ok
                ? String(localized: "Вход выполнен. Можно вернуться в Harno.")
                : String(localized: "Вход не выполнен. Вернитесь в Harno.")
            self.respond(connection, status: "200 OK", body: """
                <!doctype html><meta charset="utf-8"><title>Harno</title>
                <body style="font:16px -apple-system,sans-serif;text-align:center;padding-top:20vh">\(message)</body>
                """)
            self.finish(.success(params))
        }
    }

    private func respond(_ connection: NWConnection, status: String, body: String) {
        let payload = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + payload, completion: .contentProcessed { _ in connection.cancel() })
    }
}

/// Запросы через план ChatGPT: Responses API с токеном пользователя.
struct ChatGPTProvider: LLMProvider {
    private static let base = "https://api.openai.com/v1"

    /// Модели, доступные этому аккаунту, — в порядке, который отдаёт OpenAI.
    func listModels() async throws -> [String] {
        let token = try await ChatGPTAccount.shared.accessToken()
        var request = URLRequest(url: URL(string: Self.base + "/models")!, timeoutInterval: 30)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw ChatGPTError.from(status: http.statusCode, body: String(decoding: data, as: UTF8.self))
        }
        struct List: Decodable {
            struct Model: Decodable { let slug: String?; let id: String?; let visibility: String? }
            let models: [Model]?
            let data: [Model]?
        }
        let list = try JSONDecoder().decode(List.self, from: data)
        return (list.models ?? list.data ?? []).filter { ($0.visibility ?? "list") == "list" }.compactMap { $0.slug ?? $0.id }
    }

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var model = request.model
                    if model.isEmpty {
                        guard let first = try await listModels().first else { throw LLMError.noModel("ChatGPT") }
                        model = first
                    }
                    let token = try await ChatGPTAccount.shared.accessToken()
                    let headers = ["Authorization": "Bearer \(token)"]
                    // Системный промпт — в instructions: сообщения с ролью system этот путь не принимает.
                    let minimal: [String: Any] = [
                        "model": model,
                        "instructions": request.system,
                        "input": [["role": "user", "content": request.user]],
                        "store": false,
                        "stream": true,
                    ]
                    var full = minimal
                    if request.disableReasoning { full["reasoning"] = ["effort": "low"] }
                    let endpoint = URL(string: Self.base + "/responses")!
                    let bytes: URLSession.AsyncBytes
                    do {
                        bytes = try await HTTPStream.open(try HTTPStream.jsonRequest(endpoint, headers: headers, body: full),
                                                          fallback: try HTTPStream.jsonRequest(endpoint, headers: headers, body: minimal))
                    } catch LLMError.http(let status, let body) {
                        throw ChatGPTError.from(status: status, body: body)
                    }

                    var completed = false
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:"),
                              let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces).data(using: .utf8),
                              let event = try? JSONDecoder().decode(Event.self, from: data) else { continue }
                        switch event.type {
                        case "response.output_text.delta":
                            if let delta = event.delta, !delta.isEmpty { continuation.yield(.text(delta)) }
                        case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
                            continuation.yield(.thinking)
                        case "response.output_item.added" where event.item?.type == "reasoning":
                            continuation.yield(.thinking)
                        case "response.completed":
                            completed = true
                        case "response.failed":
                            throw ChatGPTError.from(code: event.response?.error?.code, message: event.response?.error?.message)
                                ?? ChatGPTError.api(String(localized: "ChatGPT не смог ответить"))
                        case "response.incomplete":
                            let reason = event.response?.incomplete_details?.reason ?? "incomplete"
                            throw ChatGPTError.api(String(localized: "Ответ ChatGPT оборвался (\(reason))."))
                        case "error":
                            throw ChatGPTError.from(code: event.code ?? event.error?.code, message: event.message ?? event.error?.message)
                                ?? ChatGPTError.api(String(localized: "ChatGPT не смог ответить"))
                        default:
                            break
                        }
                        if completed { break }
                    }
                    // Успех — только по response.completed; поток, оборвавшийся раньше, — ошибка.
                    guard completed else { throw ChatGPTError.api(String(localized: "Ответ ChatGPT оборвался.")) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct Event: Decodable {
        struct Item: Decodable { let type: String? }
        struct Failure: Decodable { let code: String?; let message: String? }
        struct Incomplete: Decodable { let reason: String? }
        struct Response: Decodable { let error: Failure?; let incomplete_details: Incomplete? }
        let type: String
        let delta: String?
        let item: Item?
        let response: Response?
        let code: String?
        let message: String?
        let error: Failure?
    }
}
