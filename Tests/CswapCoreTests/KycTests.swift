import Foundation
import Testing
@testable import CswapCore

@Suite("KYC")
struct KycTests {
    @Test func normalizeKey() {
        let key = "sk-ant-sid01-AbCdEf0123456789_xyz-AA"
        #expect(KycAPI.normalizeKey(key) == key)
        #expect(KycAPI.normalizeKey("  \(key)\n") == key)
        #expect(KycAPI.normalizeKey("\"\(key)\"") == key)
        // 整段 Cookie 粘进来
        #expect(KycAPI.normalizeKey("anthropic-device-id=abc; sessionKey=\(key); lastActiveOrg=xyz") == key)
        #expect(KycAPI.normalizeKey("") == nil)
        #expect(KycAPI.normalizeKey("hello world") == nil)
        #expect(KycAPI.normalizeKey("sk-ant-sid01-has space inside") == nil)
    }

    @Test func httpProblems() {
        let json = Data(#"{"type":"error","error":{"details":{"error_code":"account_session_invalid"}}}"#.utf8)
        #expect(KycAPI.problem(status: 200, body: json) == nil)
        #expect(KycAPI.problem(status: 403, body: json) == .keyInvalid)
        #expect(KycAPI.problem(status: 401, body: json) == .keyInvalid)
        // Cloudflare 挑战页不算 key 失效
        let cf = Data("<!DOCTYPE html><html><title>Just a moment...</title></html>".utf8)
        #expect(KycAPI.problem(status: 403, body: cf) == .failed("被 Cloudflare 拦截（HTTP 403）"))
        #expect(KycAPI.problem(status: 500, body: json) == .failed("HTTP 500"))
    }

    @Test func pickOrg() {
        let body = Data(#"[{"uuid":"AAA-1","name":"a"},{"uuid":"bbb-2","name":"b"}]"#.utf8)
        #expect(KycAPI.pickOrg(body, want: "bbb-2") == .success("bbb-2"))
        #expect(KycAPI.pickOrg(body, want: "aaa-1") == .success("aaa-1"))   // 大小写不敏感
        #expect(KycAPI.pickOrg(body, want: "ccc-3") == .failure(.wrongAccount))
        #expect(KycAPI.pickOrg(body, want: nil) == .success("AAA-1"))
        #expect(KycAPI.pickOrg(Data("[]".utf8), want: "x") == .failure(.failed("组织列表读不懂")))
    }

    @Test func parseStatus() {
        #expect(KycAPI.parseStatus(Data(#"{"status":"verified","extra":1}"#.utf8)) == .success("verified"))
        #expect(KycAPI.parseStatus(Data(#"{"foo":1}"#.utf8)) == .failure(.failed("KYC 状态读不懂")))
    }

    @Test func due() {
        let t = fixtureNow
        #expect(KycRecord().isDue(now: t))
        #expect(!KycRecord(status: "verified", attemptedAt: t.addingTimeInterval(-3600)).isDue(now: t))
        #expect(KycRecord(status: "verified", attemptedAt: t.addingTimeInterval(-7 * 3600)).isDue(now: t))
        #expect(!KycRecord(attemptedAt: t.addingTimeInterval(-10 * 60), problem: .failed("x")).isDue(now: t))
        #expect(KycRecord(attemptedAt: t.addingTimeInterval(-31 * 60), problem: .failed("x")).isDue(now: t))
        // key 失效 / 不是这个号：等用户换 key，不自动重试
        #expect(!KycRecord(attemptedAt: t.addingTimeInterval(-30 * 86400), problem: .keyInvalid).isDue(now: t))
        #expect(!KycRecord(attemptedAt: t.addingTimeInterval(-30 * 86400), problem: .wrongAccount).isDue(now: t))
    }

    @Test func recordRoundTrip() throws {
        let r = KycRecord(status: "pending", checkedAt: fixtureNow, attemptedAt: fixtureNow, problem: .failed("HTTP 500"))
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        #expect(try dec.decode(KycRecord.self, from: enc.encode(r)) == r)
    }

    @Test func marks() {
        #expect(KycMark.of(nil) == nil)
        #expect(KycMark.of(KycRecord()) == nil)
        #expect(KycMark.of(KycRecord(status: "verified"))?.kind == .passed)
        #expect(KycMark.of(KycRecord(status: "completed")) == KycMark(kind: .passed, text: "已通过", level: .ok))
        #expect(KycMark.of(KycRecord(status: "not_required"))?.kind == .notRequired)
        #expect(KycMark.of(KycRecord(status: "pending"))?.level == .warn)
        #expect(KycMark.of(KycRecord(status: "required")) == KycMark(kind: .required, text: "需要认证", level: .bad))
        #expect(KycMark.of(KycRecord(status: "something_new")) == KycMark(kind: .unknown, text: "something_new", level: .off))
    }

    @Test func rowShowsMark() {
        var a = account(2)
        #expect(OverviewBuilder.row(a, activeNumber: 1, now: fixtureNow).kyc == nil)
        a.kyc = KycRecord(status: "verified", checkedAt: fixtureNow, attemptedAt: fixtureNow)
        #expect(OverviewBuilder.row(a, activeNumber: 1, now: fixtureNow).kyc?.kind == .passed)
    }

    @Test func detail() {
        let t = fixtureNow
        // 没存 key：未设置，展开粘贴框
        let none = KycDetail.build(nil, checking: false, now: t)
        #expect(!none.hasKey && none.needsKey && none.status.text == "未设置")
        // 刚存好、还没查完
        let fresh = KycDetail.build(KycRecord(), checking: true, now: t)
        #expect(fresh.status.text == "正在查询…" && !fresh.needsKey && fresh.note == nil)
        // 查到了：显示状态与查询时间
        let ok = KycDetail.build(KycRecord(status: "verified", checkedAt: t.addingTimeInterval(-600), attemptedAt: t), checking: false, now: t)
        #expect(ok.status == Verdict(level: .ok, text: "已通过"))
        #expect(ok.note?.hasSuffix(" 查询") == true && ok.noteLevel == .off)
        // key 失效：保留上次的状态，红字提示并展开粘贴框
        let expired = KycDetail.build(KycRecord(status: "verified", checkedAt: t, attemptedAt: t, problem: .keyInvalid), checking: false, now: t)
        #expect(expired.status.text == "已通过" && expired.needsKey && expired.noteLevel == .bad)
        // 不是这个号、从没查到过
        let wrong = KycDetail.build(KycRecord(attemptedAt: t, problem: .wrongAccount), checking: false, now: t)
        #expect(wrong.status.text == "查不到" && wrong.needsKey)
        // 网络失败：不要求换 key
        let net = KycDetail.build(KycRecord(attemptedAt: t, problem: .failed("连不上 claude.ai")), checking: false, now: t)
        #expect(!net.needsKey && net.noteLevel == .warn && net.note?.contains("连不上 claude.ai") == true)
    }

    @Test func decodesOrganizationUuid() throws {
        let l = try Fixture.list()
        #expect(l.accounts.allSatisfy { $0.organizationUuid?.isEmpty == false })
        #expect(l.accounts.allSatisfy { $0.kyc == nil })
    }
}
