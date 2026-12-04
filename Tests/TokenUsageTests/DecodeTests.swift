import Testing
import Foundation
@testable import TokenUsage

/// 三个客户端的解码测试。
/// fixture 全部来自 2026-09 的真实响应（记录在 AGENTS.md），
/// 端点或字段语义变化时先改这里再动实现。
@Suite("客户端解码")
struct DecodeTests {
    // MARK: DeepSeek

    @Test("DeepSeek：多币种余额全部解码")
    func deepSeekBalance() throws {
        // 多币种账户实测形态：CNY + USD 各一条（接口顺序不保证，解码须全部保留）
        let data = Data(
            """
            {"is_available":true,"balance_infos":[
              {"currency":"CNY","total_balance":"25.31","granted_balance":"0.00","topped_up_balance":"25.31"},
              {"currency":"USD","total_balance":"0.00","granted_balance":"0.00","topped_up_balance":"0.00"}
            ]}
            """.utf8
        )
        let snapshot = try DeepSeekClient.decode(data)
        #expect(snapshot.windows.isEmpty)
        #expect(snapshot.balances.count == 2)
        let cny = try #require(snapshot.balances.first { $0.currency == "CNY" })
        #expect(cny.total == "25.31")
        #expect(cny.displayText == "¥25.31")
        #expect(cny.isAvailable)
        let usd = try #require(snapshot.balances.first { $0.currency == "USD" })
        #expect(usd.displayText == "$0.00")
    }

    // MARK: Z.AI

    @Test("Z.AI：多窗口 + 档位，忽略 TIME_LIMIT")
    func zaiWindows() throws {
        // 2026-09 实测响应（脱敏后结构原样）
        let data = Data(
            """
            {"code":200,"msg":"Operation successful","data":{"limits":[
              {"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":1,"nextResetTime":1790201414056},
              {"type":"TOKENS_LIMIT","unit":6,"number":1,"percentage":33,"nextResetTime":1790316633984},
              {"type":"TIME_LIMIT","unit":5,"number":1,"usage":1000,"currentValue":0,"remaining":1000,"percentage":0,"nextResetTime":1792563033998,"usageDetails":[{"modelCode":"search-prime","usage":0}]}
            ],"level":"pro"},"success":true}
            """.utf8
        )
        let snapshot = try ZAIClient.decode(data)
        #expect(snapshot.planLevel == "pro")
        #expect(snapshot.windows.count == 2)

        let fiveHour = try #require(snapshot.windows.first { $0.label == "5 小时窗" })
        #expect(fiveHour.usedPercent == 1)
        #expect(fiveHour.resetsAt == Date(timeIntervalSince1970: 1_790_201_414.056))

        let monthly = try #require(snapshot.windows.first { $0.label == "本周" })
        #expect(monthly.usedPercent == 33)
    }

    @Test("Z.AI：窗口标签映射与未知组合回退")
    func zaiLabels() {
        #expect(ZAIClient.windowLabel(unit: 3, number: 5) == "5 小时窗")
        #expect(ZAIClient.windowLabel(unit: 6, number: 1) == "本周")
        #expect(ZAIClient.windowLabel(unit: 5, number: 1) == "本月")
        #expect(ZAIClient.windowLabel(unit: 1, number: 30) == "30 天窗")
        #expect(ZAIClient.windowLabel(unit: 9, number: 2) == "窗口 u9×2")
    }

    // MARK: OpenCode Go

    @Test("OpenCode Go：三窗口解码，毫秒时间戳可解析")
    func goWindows() throws {
        let data = Data(
            """
            {"usage":{"rolling":{"status":"ok","percent":0,"resetsAt":"2026-09-23T22:14:31.419Z"},
                      "weekly":{"status":"ok","percent":15,"resetsAt":"2026-09-28T00:00:00.000Z"},
                      "monthly":{"status":"ok","percent":18,"resetsAt":"2026-10-09T02:18:25.000Z"}}}
            """.utf8
        )
        let snapshot = try OpenCodeGoClient.decode(data)
        #expect(snapshot.planLevel == "Go")
        #expect(snapshot.windows.map(\.label) == ["5 小时窗", "本周", "本月"])
        #expect(snapshot.windows.map(\.usedPercent) == [0, 15, 18])

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let rolling = try #require(snapshot.windows.first?.resetsAt)
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: rolling)
        #expect(parts.year == 2026)
        #expect(parts.month == 9)
        #expect(parts.day == 23)
        #expect(parts.hour == 22 && parts.minute == 14 && parts.second == 31)
    }

    @Test("OpenCode Go：越界窗口丢弃而不是 clamp，合法窗口保留")
    func goOutOfRangeWindowsDrop() throws {
        let data = Data(
            """
            {"usage":{"rolling":{"percent":140.0,"resetsAt":"2026-09-23T22:14:31.419Z"},
                      "weekly":{"percent":63.0},
                      "monthly":{"percent":-5.0}}}
            """.utf8
        )
        let snapshot = try OpenCodeGoClient.decode(data)
        #expect(snapshot.windows.count == 1)
        #expect(snapshot.windows[0].label == "本周")
        #expect(snapshot.windows[0].usedPercent == 63)
        #expect(snapshot.windows[0].resetsAt == nil)
    }

    @Test("OpenCode Go：全部窗口无效时报 emptyUsage 而不是假 0%")
    func goAllInvalidThrows() {
        let data = Data(
            """
            {"usage":{"rolling":{"percent":200.0},"weekly":{"percent":null}}}
            """.utf8
        )
        #expect(throws: FetchError.emptyUsage) {
            _ = try OpenCodeGoClient.decode(data)
        }
    }

    // MARK: ChatGPT

    @Test("ChatGPT：5 小时窗 + 周窗 + 套餐档位")
    func chatgptWindows() throws {
        // 2026-09-24 实测响应（Plus 订阅，脱敏后结构原样）
        let data = Data(
            """
            {"user_id":"user-x","account_id":"","email":"x@y.z","plan_type":"plus",
             "rate_limit":{"allowed":true,"limit_reached":false,
               "primary_window":{"used_percent":6,"limit_window_seconds":18000,"reset_after_seconds":3618,"reset_at":1790191057},
               "secondary_window":{"used_percent":78,"limit_window_seconds":604800,"reset_after_seconds":242968,"reset_at":1790430407}},
             "credits":{"has_credits":false,"balance":"0"}}
            """.utf8
        )
        let snapshot = try ChatGPTClient.decode(data)
        #expect(snapshot.planLevel == "plus")
        #expect(snapshot.windows.count == 2)

        let fiveHour = try #require(snapshot.windows.first)
        #expect(fiveHour.label == "5 小时窗")
        #expect(fiveHour.usedPercent == 6)
        #expect(fiveHour.resetsAt == Date(timeIntervalSince1970: 1_790_191_057))

        let weekly = try #require(snapshot.windows.last)
        #expect(weekly.label == "本周")
        #expect(weekly.usedPercent == 78)
    }

    @Test("ChatGPT：窗口标签按秒数换算")
    func chatgptLabels() {
        #expect(ChatGPTClient.windowLabel(windowSeconds: 18_000, fallback: "") == "5 小时窗")
        #expect(ChatGPTClient.windowLabel(windowSeconds: 604_800, fallback: "") == "本周")
        #expect(ChatGPTClient.windowLabel(windowSeconds: 86_400, fallback: "") == "1 天窗")
        #expect(ChatGPTClient.windowLabel(windowSeconds: nil, fallback: "5 小时窗") == "5 小时窗")
    }

    // MARK: Antigravity

    @Test("Antigravity：真实 agy /usage 响应解码、同组排序与 epoch 0 哨兵时间过滤")
    func antigravityWindows() throws {
        // 2026-12-04 实测 `agy -p "/usage" --output-format json` 响应
        let data = Data(
            #"""
            {"conversation_id":"","status":"SUCCESS","response":"Gemini Models\tWeekly Limit Remaining\t92%\t2026-12-10T16:05:27Z\nGemini Models\tFive Hour Limit Remaining\t86%\t2026-12-04T12:03:12Z\nClaude and GPT models\tWeekly Limit Remaining\t100%\t1970-01-01T00:00:00Z\nClaude and GPT models\tFive Hour Limit Remaining\t100%\t1970-01-01T00:00:00Z\n","duration_seconds":0,"num_turns":0,"usage":{"input_tokens":0,"output_tokens":0,"thinking_tokens":0,"cache_read_tokens":0,"total_tokens":0},"command":{"name":"usage","data":{"description":"Within each group, models share a weekly limit and a 5-hour limit.","groups":[{"name":"Gemini Models","description":"Models within this group: Gemini 4 Neon, Gemini 4 Carbon, Gemini 4 Hydrogen","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","description":"You have used some of your weekly limit, it will fully refresh in 6 days, 6 hours.","window":"weekly","remaining_fraction":0.9172773957252502,"reset_time":"2026-12-10T16:05:27Z"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","description":"You have used some of your 5-hour limit, it will fully refresh in 2 hours, 39 minutes.","window":"5h","remaining_fraction":0.8568538427352905,"reset_time":"2026-12-04T12:03:12Z"}]},{"name":"Claude and GPT models","description":"Models within this group: Claude Opus 5.5, Claude Sonnet 5.5","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},{"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}
            """#.utf8
        )
        let snapshot = try AntigravityClient.decode(data)
        #expect(snapshot.planLevel == nil)
        #expect(snapshot.balances.isEmpty)
        #expect(snapshot.windows.count == 4)
        // 多模型组的窗口 ID 必须互不冲突
        #expect(Set(snapshot.windows.map(\.id)).count == 4)

        // 同组内按 5 小时窗 → 本周 排序
        #expect(snapshot.windows.map(\.group) == ["Gemini", "Gemini", "Claude & GPT", "Claude & GPT"])
        #expect(snapshot.windows.map(\.label) == ["5 小时窗", "本周", "5 小时窗", "本周"])
        #expect(snapshot.windows.map(\.usedPercent) == [14.3, 8.3, 0, 0])

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let gemini5hReset = try #require(snapshot.windows[0].resetsAt)
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: gemini5hReset)
        #expect(parts.year == 2026 && parts.month == 12 && parts.day == 4)
        #expect(parts.hour == 12 && parts.minute == 3 && parts.second == 12)
        #expect(snapshot.windows[1].resetsAt != nil)

        // 未消耗桶的 1970-01-01T00:00:00Z 哨兵时间必须过滤为 nil
        #expect(snapshot.windows[2].resetsAt == nil)
        #expect(snapshot.windows[3].resetsAt == nil)
    }

    @Test("Antigravity：忽略禁用/越界桶、过滤 Go 零时间、兼容前后杂音日志与版本化组名")
    func antigravityEdgeCases() throws {
        let data = Data(
            #"""
            warning: minor notice
            {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
              {"name":"Gemini 4 Argon","buckets":[
                {"id":"gemini-argon-weekly","window":"weekly","remaining_fraction":0.7,"reset_time":"0001-01-01T00:00:00Z"},
                {"id":"disabled-bucket","window":"5h","remaining_fraction":0.5,"disabled":true},
                {"id":"overflow-bucket","window":"5h","remaining_fraction":1.5},
                {"id":"negative-bucket","window":"monthly","remaining_fraction":-0.1}
              ]}
            ]}}}
            """#.utf8
        )
        let snapshot = try AntigravityClient.decode(data)
        #expect(snapshot.windows.count == 1)
        let window = try #require(snapshot.windows.first)
        #expect(window.group == "Gemini 4 Argon")
        #expect(window.label == "本周")
        // 消除 1 - 0.7 的浮点尾差，保证展示整数 70%
        #expect(window.usedPercent == 30)
        #expect(window.remainingPercent.compactPercentText == "70")
        #expect(window.resetsAt == nil)
    }

    @Test("Antigravity：非 SUCCESS 状态与空桶分别报错")
    func antigravityErrors() {
        let authFail = Data(#"{"status":"ERROR","error":"Not logged in, please sign in"}"#.utf8)
        do {
            _ = try AntigravityClient.decode(authFail)
            Issue.record("预期抛出 commandFailed")
        } catch FetchError.commandFailed(let message) {
            #expect(message.contains("重新登录"))
        } catch {
            Issue.record("错误类型不符合预期：\(error)")
        }

        let emptyBuckets = Data(
            #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"x","disabled":true,"remaining_fraction":0.5}]}]}}}"#.utf8
        )
        #expect(throws: FetchError.emptyUsage) {
            _ = try AntigravityClient.decode(emptyBuckets)
        }
    }

    #if os(macOS)
    @Test("Antigravity：ANTIGRAVITY_CLI_PATH 优先且无效时不回退 PATH")
    func antigravityExecutableResolution() {
        let home = URL(fileURLWithPath: "/Users/tester")
        let resolvedOverride = AntigravityClient.resolveExecutableURL(
            environment: ["ANTIGRAVITY_CLI_PATH": "/custom/bin/agy", "PATH": "/usr/bin"],
            homeDirectory: home,
            isExecutable: { $0 == "/custom/bin/agy" || $0 == "/opt/homebrew/bin/agy" }
        )
        #expect(resolvedOverride?.path == "/custom/bin/agy")

        let invalidOverride = AntigravityClient.resolveExecutableURL(
            environment: ["ANTIGRAVITY_CLI_PATH": "/missing/agy", "PATH": "/opt/homebrew/bin"],
            homeDirectory: home,
            isExecutable: { $0 == "/opt/homebrew/bin/agy" }
        )
        #expect(invalidOverride == nil)

        let fallbackLocal = AntigravityClient.resolveExecutableURL(
            environment: ["PATH": "/usr/bin:/bin"],
            homeDirectory: home,
            isExecutable: { $0 == "/Users/tester/.local/bin/agy" }
        )
        #expect(fallbackLocal?.path == "/Users/tester/.local/bin/agy")
    }
    #endif

    // MARK: 凭据互通

    @Test("CredentialTransfer：导入串编解码往返")
    func credentialTransferRoundTrip() throws {
        let keys: [ProviderKind: String] = [
            .deepseek: "sk-ds-test-123",
            .zaiCodingPlan: "sk-zai-test-456",
            .opencodeGo: "sk-go-test-789",
        ]
        let payload = try #require(CredentialTransfer.encode(keys: keys))
        #expect(payload.hasPrefix("tokenusage-import:v1:"))
        let decoded = try #require(CredentialTransfer.decode(payload))
        #expect(decoded == keys)
    }

    @Test("CredentialTransfer：拒绝空串 / 非本格式 / 空 key")
    func credentialTransferRejects() {
        #expect(CredentialTransfer.encode(keys: [:]) == nil)
        #expect(CredentialTransfer.encode(keys: [.deepseek: "  "]) == nil)
        #expect(CredentialTransfer.decode("hello world") == nil)
        #expect(CredentialTransfer.decode("tokenusage-import:v1:not-base64!!") == nil)
        // 只有未知 provider 的 payload 视为无效
        let json = #"{"keys":{"unknown":"x"}}"#
        #expect(CredentialTransfer.decode(
            "tokenusage-import:v1:" + Data(json.utf8)
                .base64EncodedString().replacingOccurrences(of: "+", with: "-")
        ) == nil)
    }

    // MARK: 空响应

    @Test("Z.AI：没有 TOKENS_LIMIT 时报 emptyUsage，不展示空白卡片")
    func zaiEmptyThrows() {
        // 套餐到期 / 降级时 limits 可能是空数组或只有 TIME_LIMIT
        #expect(throws: FetchError.emptyUsage) {
            _ = try ZAIClient.decode(Data(#"{"data":{"limits":[],"level":"pro"}}"#.utf8))
        }
        #expect(throws: FetchError.emptyUsage) {
            _ = try ZAIClient.decode(Data(
                #"{"data":{"limits":[{"type":"TIME_LIMIT","unit":5,"number":1,"percentage":10}]}}"#.utf8
            ))
        }
    }

    @Test("DeepSeek：balance_infos 为空时报 emptyUsage")
    func deepSeekEmptyThrows() {
        #expect(throws: FetchError.emptyUsage) {
            _ = try DeepSeekClient.decode(Data(#"{"is_available":false,"balance_infos":[]}"#.utf8))
        }
    }

    // MARK: 共享模型

    @Test("快照：worstUsedPercent 取所有窗口最大值")
    func worstUsedPercent() {
        var snapshot = UsageSnapshot()
        snapshot.windows = [
            UsageWindow(label: "本周", usedPercent: 15, resetsAt: nil),
            UsageWindow(label: "本月", usedPercent: 18, resetsAt: nil),
        ]
        #expect(snapshot.worstUsedPercent == 18)
        #expect(UsageSnapshot().worstUsedPercent == nil)
    }
}
