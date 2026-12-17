import CswapCore
import Foundation
import Security

// KYC 查询（docs/02 C12）：sessionKey 存在 App 自己的钥匙串条目里（不碰 cswap 的凭据），
// 查询结果存 App 数据 kyc.json。判断逻辑在 CswapCore/Kyc.swift。

/// sessionKey 的钥匙串存取：通用密码条目，服务名固定，账户名 = 邮箱小写
enum KycKeychain {
    static let service = "com.eric.cswap.kyc-session"

    private static func query(_ email: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: email.lowercased()]
    }

    @discardableResult
    static func save(_ key: String, for email: String) -> Bool {
        let data = Data(key.utf8)
        let q = query(email)
        if SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess { return true }
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "cswap KYC 查询（\(email.lowercased())）"
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func load(for email: String) -> String? {
        var q = query(email)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete(for email: String) {
        SecItemDelete(query(email) as CFDictionary)
    }
}

/// 查询记录（按邮箱小写）
enum KycStore {
    static let file = "kyc.json"

    static func load() -> [String: KycRecord] { AppData.load(file, as: [String: KycRecord].self) ?? [:] }

    static func set(_ r: KycRecord?, for email: String) {
        var all = load()
        all[email.lowercased()] = r
        AppData.save(all, file)
    }
}

/// 请求 claude.ai：先取账号下的组织、核对是不是 cswap 记的那个，再取它的 KYC 状态。
/// 系统网络请求不会被 Cloudflare 拦（已实测；Python requests / curl 会被拦）
enum KycChecker {
    static let base = URL(string: "https://claude.ai")!

    /// 不存 Cookie、不走缓存：sessionKey 只放在这次请求的请求头里
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }()

    static func check(sessionKey: String, organizationUuid: String?) async -> Result<String, KycProblem> {
        switch await get("/api/organizations", key: sessionKey) {
        case .failure(let p): return .failure(p)
        case .success(let body):
            switch KycAPI.pickOrg(body, want: organizationUuid) {
            case .failure(let p): return .failure(p)
            case .success(let org):
                switch await get("/api/organizations/\(org)/kyc_status", key: sessionKey) {
                case .failure(let p): return .failure(p)
                case .success(let body): return KycAPI.parseStatus(body)
                }
            }
        }
    }

    private static func get(_ path: String, key: String) async -> Result<Data, KycProblem> {
        var req = URLRequest(url: base.appending(path: path))
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("sessionKey=\(key)", forHTTPHeaderField: "Cookie")
        do {
            let (data, resp) = try await session.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if let p = KycAPI.problem(status: status, body: data) { return .failure(p) }
            return .success(data)
        } catch {
            return .failure(.failed("连不上 claude.ai"))
        }
    }
}
