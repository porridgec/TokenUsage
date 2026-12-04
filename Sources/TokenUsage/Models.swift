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
        case .http(let code): "服务端返回 HTTP \(code)"
        case .emptyUsage: "响应中没有可用的额度窗口"
        case .badResponse: "响应无法解码"
        case .credentialsMissing(let message): message
        case .commandFailed(let message): message
        }
    }
}
