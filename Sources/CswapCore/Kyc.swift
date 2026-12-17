import Foundation

// KYC（实名认证）状态：cswap 命令行不提供，App 自己查（docs/02 C12）。
// 只能用 claude.ai 网页登录的 sessionKey 查：cswap 手里的 Claude Code 登录令牌（OAuth）会被这个接口拒绝
// （error_code = oauth_token_not_accepted，已实测）。sessionKey 由用户逐个账号粘贴，存在系统钥匙串；
// 这里只有纯逻辑（查询记录、何时再查、接口回复的归类），网络与钥匙串在 CswapUI/Services/KycService.swift。

/// 最近一次查询遇到的问题
public enum KycProblem: Error, Codable, Sendable, Equatable {
    /// sessionKey 失效（过期、退出登录、改密码被踢下线）：要重新粘贴
    case keyInvalid
    /// sessionKey 能用，但登录的不是这个账号（账号下没有 cswap 记的那个组织）
    case wrongAccount
    /// 网络、Cloudflare、接口异常：稍后自动重试
    case failed(String)
}

/// 一个账号的 KYC 查询记录（App 数据 kyc.json，按邮箱小写存）。有记录 = 用户给这个号存过 sessionKey
public struct KycRecord: Codable, Sendable, Equatable {
    /// 接口返回的 status 原文：verified / completed / not_required / required / pending，也可能是没见过的值
    public var status: String?
    /// 最近一次成功查到状态的时刻
    public var checkedAt: Date?
    /// 最近一次发起查询的时刻（成功失败都算）：决定何时再查
    public var attemptedAt: Date?
    /// 最近一次查询的问题；成功后清空。查失败时保留上次查到的状态
    public var problem: KycProblem?

    public init(status: String? = nil, checkedAt: Date? = nil, attemptedAt: Date? = nil, problem: KycProblem? = nil) {
        self.status = status
        self.checkedAt = checkedAt
        self.attemptedAt = attemptedAt
        self.problem = problem
    }

    /// KYC 状态很少变，正常 6 小时查一次；网络类失败 30 分钟后重试。
    /// sessionKey 失效 / 不是这个号时不自动重试：换了 key 才有意义，反复拿失效的 key 去请求没有用
    public static let interval: TimeInterval = 6 * 3600
    public static let retryInterval: TimeInterval = 30 * 60

    public func isDue(now: Date) -> Bool {
        guard let last = attemptedAt else { return true }
        switch problem {
        case .keyInvalid?, .wrongAccount?: return false
        case .failed?: return now.timeIntervalSince(last) >= Self.retryInterval
        case nil: return now.timeIntervalSince(last) >= Self.interval
        }
    }
}

public enum KycAPI {
    /// 用户粘贴的内容 → sessionKey。兼容直接粘贴整段 Cookie（「…; sessionKey=sk-ant-sid01-…; …」）和带引号的值。
    /// 不像 sessionKey 的返回 nil
    public static func normalizeKey(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = s.range(of: "sessionKey=") {
            s = String(s[r.upperBound...].prefix { $0 != ";" })
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"' \n\t"))
        guard s.hasPrefix("sk-ant-"), s.count >= 20, !s.contains(where: { $0.isWhitespace || $0 == ";" }) else { return nil }
        return s
    }

    /// 接口的 HTTP 回复归类为问题；正常（200）返回 nil
    public static func problem(status: Int, body: Data) -> KycProblem? {
        if status == 200 { return nil }
        let text = String(decoding: body.prefix(4000), as: UTF8.self)
        // Cloudflare 的挑战页是 HTML；claude.ai 自己的错误是 JSON
        if text.lowercased().contains("<html") { return .failed("被 Cloudflare 拦截（HTTP \(status)）") }
        if status == 401 || status == 403 { return .keyInvalid }
        return .failed("HTTP \(status)")
    }

    struct Org: Decodable { var uuid: String }

    /// 从 /api/organizations 的回复里找 cswap 记的那个组织；cswap 没给组织 ID 时取第一个。
    /// 回复解不开 → .failed；没有这个组织 → .wrongAccount
    public static func pickOrg(_ body: Data, want: String?) -> Result<String, KycProblem> {
        guard let orgs = try? JSONDecoder().decode([Org].self, from: body), !orgs.isEmpty else {
            return .failure(.failed("组织列表读不懂"))
        }
        guard let want, !want.isEmpty else { return .success(orgs[0].uuid) }
        return orgs.contains { $0.uuid.lowercased() == want.lowercased() } ? .success(want) : .failure(.wrongAccount)
    }

    struct Status: Decodable { var status: String? }

    /// kyc_status 的回复 → status 原文
    public static func parseStatus(_ body: Data) -> Result<String, KycProblem> {
        guard let s = try? JSONDecoder().decode(Status.self, from: body), let v = s.status, !v.isEmpty else {
            return .failure(.failed("KYC 状态读不懂"))
        }
        return .success(v)
    }
}
