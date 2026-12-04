import Testing
import Foundation
@testable import TokenUsage

/// 失败归一测试：界面靠这个分类决定「换 key」/「跑 codex」/「等网络」，
/// 并据此决定要不要暂停自动重试。
@Suite("失败状态归一")
struct FetchFailureTests {
    private func response(_ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(
            url: URL(string: "https://example.com")!,
            statusCode: status,
            httpVersion: nil,
            headerFields: nil
        )!
    }

    @Test("401/403 → key 失效，修法是换 key")
    func unauthorized() {
        #expect(throws: FetchError.invalidKey) { try HTTP.checkStatus(response(401)) }
        #expect(throws: FetchError.invalidKey) { try HTTP.checkStatus(response(403)) }
        let failure = FetchFailure(error: FetchError.invalidKey)
        #expect(failure.kind == .invalidKey)
        #expect(failure.kind.offersKeyFix)
        #expect(failure.kind.needsManualRetry)
    }

    @Test("5xx / 非鉴权 4xx → 服务端错误（会自愈，照常自动重试）")
    func serverError() {
        #expect(throws: FetchError.http(500)) { try HTTP.checkStatus(response(500)) }
        #expect(throws: FetchError.http(429)) { try HTTP.checkStatus(response(429)) }
        let failure = FetchFailure(error: FetchError.http(500))
        #expect(failure.kind == .server)
        #expect(!failure.kind.needsManualRetry)
        #expect(failure.message == "服务端返回 HTTP 500")
    }

    @Test("ChatGPT 登录过期：提示跑 codex，不给「更新 Key」")
    func credentialExpired() {
        let failure = FetchFailure(error: FetchError.credentialExpired)
        #expect(failure.kind == .credentialExpired)
        #expect(!failure.kind.offersKeyFix)
        #expect(failure.kind.needsManualRetry)
        #expect(failure.message.contains("codex"))
    }

    @Test("网络错误翻成中文（英文系统也不例外）")
    func networkMessages() {
        #expect(FetchFailure(error: URLError(.notConnectedToInternet)).message == "网络未连接")
        #expect(FetchFailure(error: URLError(.timedOut)).message == "请求超时")
        #expect(FetchFailure(error: URLError(.dnsLookupFailed)).message == "无法解析服务器地址")
        #expect(FetchFailure(error: URLError(.networkConnectionLost)).message == "网络连接中断")
        let unknown = FetchFailure(error: URLError(.zeroByteResource))
        #expect(unknown.kind == .network)
        #expect(unknown.message.hasPrefix("网络请求失败"))
    }

    @Test("只有「换凭据才能好」的失败暂停自动重试")
    func retryPolicy() {
        #expect(FetchFailureKind.invalidKey.needsManualRetry)
        #expect(FetchFailureKind.credentialExpired.needsManualRetry)
        // 凭据缺失可能是外部修好的（跑一次 codex / 设备解锁后钥匙串可读），照常重试
        #expect(!FetchFailureKind.credentialsMissing.needsManualRetry)
        #expect(!FetchFailureKind.network.needsManualRetry)
        #expect(!FetchFailureKind.server.needsManualRetry)
        #expect(!FetchFailureKind.badResponse.needsManualRetry)
        #expect(!FetchFailureKind.emptyUsage.needsManualRetry)
    }

    @Test("陈旧时长文案：固定中文，不足一分钟不写「0分钟前」")
    func relativeTime() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(RelativeTimeText.ago(from: now, to: now.addingTimeInterval(-30)) == "1分钟内")
        #expect(RelativeTimeText.ago(from: now, to: now.addingTimeInterval(-3_600)) == "1小时前")
        #expect(RelativeTimeText.ago(from: now, to: now.addingTimeInterval(-187_950)) == "2天4小时前")
    }
}
