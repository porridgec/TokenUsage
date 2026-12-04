import Foundation

/// 支持的订阅数据源（rawValue 同时用作 Keychain 的 account 键）。
enum ProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case deepseek
    case zaiCodingPlan = "zai-coding-plan"
    case opencodeGo = "opencode-go"
    case chatgpt
    case antigravity

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .deepseek: "DeepSeek"
        case .zaiCodingPlan: "Z.AI Coding Plan"
        case .opencodeGo: "OpenCode Go"
        case .chatgpt: "ChatGPT"
        case .antigravity: "Antigravity"
        }
    }

    /// 凭据是否走「用户粘贴 key → Keychain」；ChatGPT 与 Antigravity 走本机 CLI，仅 macOS 提供。
    var usesStoredKey: Bool {
        switch self {
        case .deepseek, .zaiCodingPlan, .opencodeGo: true
        case .chatgpt, .antigravity: false
        }
    }

    /// 小组件圆心 monogram（电池小组件的设备图标位）。
    var monogram: String {
        switch self {
        case .deepseek: "DS"
        case .zaiCodingPlan: "Z"
        case .opencodeGo: "GO"
        case .chatgpt: "AI"
        case .antigravity: "AG"
        }
    }
}

/// 单个额度窗口：已用百分比 + 重置时间（缺失为 nil）。
struct UsageWindow: Identifiable, Equatable, Sendable {
    /// 所属模型分组（单组数据源为 nil；Antigravity 按组展示，如 "Gemini" / "Claude & GPT"）。
    let group: String?
    let label: String
    let usedPercent: Double
    let resetsAt: Date?

    init(label: String, usedPercent: Double, resetsAt: Date?, group: String? = nil) {
        self.group = group
        self.label = label
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }

    var id: String {
        if let group { "\(group)::\(label)" } else { label }
    }

    var remainingPercent: Double { max(0, 100 - usedPercent) }
}

/// DeepSeek 特有：账户余额（多币种账户会有多条，如 CNY + USD，全部展示）。
struct BalanceInfo: Identifiable, Equatable, Sendable {
    let currency: String
    let total: String
    let isAvailable: Bool

    var id: String { currency }

    /// 展示文本：CNY → ¥、USD → $ 前缀，其他币种跟在数字后。
    var displayText: String {
        switch currency {
        case "CNY": "¥\(total)"
        case "USD": "$\(total)"
        default: "\(total) \(currency)"
        }
    }
}

/// 一次成功刷新的统一快照：三个 provider 都归一到这个形状。
struct UsageSnapshot: Equatable, Sendable {
    var windows: [UsageWindow] = []
    var balances: [BalanceInfo] = []
    /// 套餐档位（Z.AI 返回如 "pro"；OpenCode Go 固定 "Go"）。
    var planLevel: String?

    /// 所有窗口里最紧的已用百分比，用于菜单栏标题。
    var worstUsedPercent: Double? {
        windows.map(\.usedPercent).max()
    }
}

extension Double {
    /// 33 → "33"，10.4 → "10.4"：整数不带小数位，非整数保留一位。
    var compactPercentText: String {
        self == self.rounded() ? String(Int(self)) : String(format: "%.1f", self)
    }
}

/// 重置时间的展示风格（设置页二选一，macOS 面板与 iOS 主界面共享）。
enum ResetTimeStyle: String, CaseIterable, Identifiable, Sendable {
    /// 倒计时：「重置 2 天 04:12:30 后」，逐秒跳动。
    case countdown
    /// 绝对时间：「重置 9月27日 20:52」，跨年时补上年份。
    case absolute

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .countdown: "重置倒计时"
        case .absolute: "重置时间"
        }
    }

    /// 设置页里的示例文案。
    var hint: String {
        switch self {
        case .countdown: "例：重置 2天4小时后，按分钟粒度刷新。"
        case .absolute: "例：重置 9月27日 20:52，跨年时自动补年份。"
        }
    }

    /// 倒计时文案：取最大的两个单位（天/小时/分钟），按 locale 惯例格式化
    /// （zh_CN →「2天4小时」「1小时30分钟」；不足 1 分钟自动进位成「1分钟」）。
    /// 已到期返回 nil，由调用方显示「即将重置」。
    static func countdownText(
        from now: Date,
        to target: Date,
        locale: Locale = ResetTimeStyle.displayLocale
    ) -> String? {
        let total = Int(target.timeIntervalSince(now))
        guard total > 0 else { return nil }
        return Duration.seconds(total)
            .formatted(
                .units(allowed: [.days, .hours, .minutes], width: .wide, maximumUnitCount: 2)
                .locale(locale)
            )
    }

    /// 界面文案全中文，日期也固定中文格式：不跟系统语言走，
    /// 否则英文系统上会出现「重置 Sep 26 at 05:41」这种中英混排。
    static let displayLocale = Locale(identifier: "zh_CN")

    /// 绝对时间文案：同年内省略年份（否则每月都写「2026年」太啰嗦），跨年补上。
    /// - Parameters:
    ///   - locale / timeZone: 默认跟随系统（中文格式 + 24 小时制），测试可注入固定值。
    static func absoluteText(
        _ date: Date,
        now: Date = .now,
        locale: Locale = ResetTimeStyle.displayLocale,
        timeZone: TimeZone = .current
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = timeZone
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
            .month(.abbreviated)
            .day()
            .hour()
            .minute()
        // locale / timeZone 是属性而非链式参数（timeZone(_:) 是「时区名格式」）
        style.locale = locale
        style.timeZone = timeZone
        if !sameYear {
            style = style.year()
        }
        return date.formatted(style)
    }
}

enum FetchError: LocalizedError, Equatable, Sendable {
    /// 401 / 403：key 失效或无权限。
    case invalidKey
    /// ChatGPT OAuth access token 过期（同样来自 401，但修法完全不同：跑一次 codex）。
    case credentialExpired
    case http(Int)
    /// 200 但响应里没有可用的窗口（不展示「健康的 0%」假数据）。
    case emptyUsage
    case badResponse
    /// 本地凭据缺失（如未登录 Codex CLI、未安装 agy CLI）。
    case credentialsMissing(String)
    /// 本地 CLI 命令执行失败（如超时、未登录/会话过期、退出码异常）。
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidKey: "API key 失效或无权限（401/403）"
        case .credentialExpired: "ChatGPT 登录已过期。在终端运行一次 codex 即可刷新 token。"
        case .http(let code): "服务端返回 HTTP \(code)"
        case .emptyUsage: "响应中没有可用的额度窗口"
        case .badResponse: "响应无法解码"
        case .credentialsMissing(let message): message
        case .commandFailed(let message): message
        }
    }

    /// 归一到界面用的失败分类（决定展示哪种修复动作）。
    var failureKind: FetchFailureKind {
        switch self {
        case .invalidKey: .invalidKey
        case .credentialExpired: .credentialExpired
        case .http: .server
        case .emptyUsage: .emptyUsage
        case .badResponse: .badResponse
        case .credentialsMissing: .credentialsMissing
        case .commandFailed: .commandFailed
        }
    }
}

// MARK: - 失败状态

/// 失败原因分类：决定界面给什么修复动作、要不要暂停自动重试。
enum FetchFailureKind: Equatable, Sendable {
    /// 401/403：key 写错 / 被吊销 / 无权限 → 换 key。
    case invalidKey
    /// ChatGPT OAuth token 过期 → 跑一次 codex。
    case credentialExpired
    /// 本地凭据缺失（没登录过 Codex CLI / 未安装 agy CLI）。
    case credentialsMissing
    /// 本地 CLI 命令执行失败（超时 / 会话过期 / 退出码异常）。
    case commandFailed
    /// 网络层失败（离线 / 超时 / DNS / TLS）。
    case network
    /// 服务端错误（5xx 或非鉴权类 4xx）。
    case server
    case badResponse
    case emptyUsage
    case unknown

    /// 设置页里的一句话原因。
    var displayName: String {
        switch self {
        case .invalidKey: "API key 失效"
        case .credentialExpired: "ChatGPT 登录过期"
        case .credentialsMissing: "本地凭据缺失"
        case .commandFailed: "CLI 执行失败"
        case .network: "网络问题"
        case .server: "服务端错误"
        case .badResponse: "响应格式异常"
        case .emptyUsage: "没有额度数据"
        case .unknown: "未知错误"
        }
    }

    /// 「只能靠用户换凭据才会好」的失败：key 失效、登录过期。
    /// 这类失败后暂停自动重试（否则每 5 分钟对着必然 401 的端点打一次），
    /// 等用户改 key / 跑 codex 后主动刷新（force）再恢复。
    /// 凭据缺失不在此列：本地读文件/钥匙串成本几乎为零，而且常被外部操作修复
    /// （跑一次 codex、设备解锁后钥匙串可读），照常重试更容易自愈。
    var needsManualRetry: Bool {
        switch self {
        case .invalidKey, .credentialExpired: true
        default: false
        }
    }

    /// 界面是否给「更新 Key」入口（ChatGPT 走 OAuth，没有可粘贴的 key）。
    var offersKeyFix: Bool { self == .invalidKey }
}

/// 一次失败的完整描述：分类 + 中文文案。
/// AppModel 用它替代裸 String，视图据此区分「换个 key」/「跑 codex」/「等网络」。
struct FetchFailure: Equatable, Sendable {
    let kind: FetchFailureKind
    let message: String

    init(kind: FetchFailureKind, message: String) {
        self.kind = kind
        self.message = message
    }

    /// 把任意 Error 归一成可展示的失败状态。
    /// 网络层错误在这里翻成中文：不能直接用 `localizedDescription`，
    /// 英文系统会输出英文，违反「界面文案全中文」的约定。
    init(error: any Error) {
        switch error {
        case let error as FetchError:
            self.init(kind: error.failureKind, message: error.errorDescription ?? "未知错误")
        case let error as URLError:
            self.init(kind: .network, message: Self.describe(error))
        default:
            self.init(kind: .unknown, message: "未知错误（\(error.localizedDescription)）")
        }
    }

    static func describe(_ error: URLError) -> String {
        switch error.code {
        case .notConnectedToInternet: "网络未连接"
        case .timedOut: "请求超时"
        case .cannotFindHost, .dnsLookupFailed: "无法解析服务器地址"
        case .cannotConnectToHost: "无法连接服务器"
        case .networkConnectionLost: "网络连接中断"
        case .secureConnectionFailed, .serverCertificateUntrusted,
             .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid:
            "HTTPS 连接失败"
        case .cancelled: "请求已取消"
        default: "网络请求失败（URLError \(error.code.rawValue)）"
        }
    }
}

/// 相对时长文案（「数据停留在 3小时20分钟前」）。固定中文，不跟系统语言。
enum RelativeTimeText {
    /// - Returns: 「3小时20分钟前」；不足一分钟返回「1分钟内」，不写「0分钟前」。
    static func ago(from now: Date, to past: Date) -> String {
        let seconds = Int(now.timeIntervalSince(past))
        guard seconds >= 60 else { return "1分钟内" }
        let span = Duration.seconds(seconds).formatted(
            .units(allowed: [.days, .hours, .minutes], width: .wide, maximumUnitCount: 2)
                .locale(ResetTimeStyle.displayLocale)
        )
        return "\(span)前"
    }
}
