import Foundation
import NaturalLanguage
import Security
#if canImport(Translation)
import Translation
#endif

/// Where translation and "explain" requests go, in order of preference:
/// 1. a custom OpenAI-compatible endpoint the user typed in (with an optional API key from the Keychain);
/// 2. the local Magpie gateway, detected automatically — nothing to configure;
/// 3. macOS's built-in offline translation (translate only; "explain" needs an AI model).
enum TranslateRoute: Equatable {
    case custom(endpoint: String, model: String)
    case magpie(model: String)
    case system

    static let magpieBase = "http://127.0.0.1:3425/v1"
    static var magpieEndpoint: String { magpieBase + "/chat/completions" }

    var label: String {
        switch self {
        case .custom: return "自定义接口"
        case let .magpie(model): return "本机 Magpie 网关 · \(model)"
        case .system: return "系统自带翻译（离线）"
        }
    }

    static func resolve(endpoint rawEndpoint: String, model: String) async -> TranslateRoute? {
        let endpoint = rawEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !endpoint.isEmpty { return .custom(endpoint: endpoint, model: model) }
        if let models = await MagpieGateway.models() {
            let wanted = model.trimmingCharacters(in: .whitespacesAndNewlines)
            return .magpie(model: models.contains(wanted) ? wanted : MagpieGateway.preferred(models))
        }
        return SystemTranslator.isAvailable ? .system : nil
    }

    func translate(_ text: String, explain: Bool) async throws -> String {
        switch self {
        case let .custom(endpoint, model):
            return try await CaptureText.request(text, explain: explain, endpoint: endpoint, model: model, token: GatewayKey.read(for: endpoint))
        case let .magpie(model):
            return try await CaptureText.request(text, explain: explain, endpoint: Self.magpieEndpoint, model: model, token: nil)
        case .system:
            guard !explain else { throw CaptureIssue("「解释」需要 AI 模型。请打开 Magpie，或在「设置 → 截图与 OCR」填写一个 AI 接口。") }
            return try await SystemTranslator.translate(text)
        }
    }
}

/// The Magpie gateway on this Mac, if it is running. Read-only model listing; no key needed.
enum MagpieGateway {
    static func models() async -> [String]? {
        guard let url = URL(string: TranslateRoute.magpieBase + "/models") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 1.5)
        request.httpMethod = "GET"
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.5; config.httpShouldSetCookies = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        struct List: Decodable { struct Model: Decodable { let id: String }; let data: [Model] }
        let ids = (try? JSONDecoder().decode(List.self, from: data))?.data.map(\.id) ?? []
        return ids.isEmpty ? nil : ids
    }

    /// Fast, inexpensive models first: translation does not need the largest one.
    static func preferred(_ models: [String]) -> String {
        for hint in ["haiku", "flash", "mini", "luna", "sonnet"] {
            if let hit = models.first(where: { $0.lowercased().contains(hint) && !$0.lowercased().contains("image") }) { return hit }
        }
        return models[0]
    }
}

/// API key for a custom endpoint, kept in the login Keychain rather than the plain-text config file.
enum GatewayKey {
    private static let service = "local.qingshu.gateway"
    private static func account(_ endpoint: String) -> String { URL(string: endpoint)?.host ?? endpoint }

    static func read(for endpoint: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account(endpoint), kSecReturnData as String: true]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult static func save(_ key: String, for endpoint: String) -> Bool {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account(endpoint)]
        SecItemDelete(base as CFDictionary)
        guard !key.isEmpty else { return true }
        var add = base; add[kSecValueData as String] = Data(key.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

/// macOS's on-device translation. Chinese is translated to English, everything else to Simplified Chinese.
enum SystemTranslator {
    static var isAvailable: Bool {
        #if canImport(Translation)
        if #available(macOS 26, *) { return true }
        #endif
        return false
    }

    static func translate(_ text: String) async throws -> String {
        #if canImport(Translation)
        if #available(macOS 26, *) {
            let recognizer = NLLanguageRecognizer(); recognizer.processString(text)
            let isChinese = [NLLanguage.simplifiedChinese, .traditionalChinese].contains(recognizer.dominantLanguage)
            let source = Locale.Language(identifier: isChinese ? "zh-Hans" : (recognizer.dominantLanguage?.rawValue ?? "en"))
            let target = Locale.Language(identifier: isChinese ? "en" : "zh-Hans")
            do {
                let session = TranslationSession(installedSource: source, target: target)
                return try await session.translate(text).targetText
            } catch {
                throw CaptureIssue("系统翻译不可用：可能还没下载这门语言。请到「系统设置 → 通用 → 语言与地区 → 翻译语言」下载中文和英文；或打开 Magpie，或填写一个 AI 接口。")
            }
        }
        #endif
        throw CaptureIssue("这台 Mac 的系统版本不支持离线翻译。请打开 Magpie，或在「设置 → 截图与 OCR」填写一个 AI 接口。")
    }
}
