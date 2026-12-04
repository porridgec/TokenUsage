import Foundation
import Observation
#if os(iOS)
import WidgetKit
#endif

/// 全局状态：已配置的 provider、各家的最新快照 / 失败状态、刷新调度。
/// 每 5 分钟自动刷新一次；打开菜单面板也会触发一次。
@MainActor
@Observable
final class AppModel {
    /// 当前配置了 key 的 provider（读 Keychain 得出，保存 / 删除后刷新）。
    private(set) var providers: [ProviderKind] = []
    private(set) var snapshots: [ProviderKind: UsageSnapshot] = [:]
    /// 各 provider 最近一次失败的分类与文案。成功刷新后清空。
    /// 注意：失败时**不清空** `snapshots`——界面改为「降级展示旧数据 + 警示条」，
    /// 而不是像旧版那样静默显示陈旧数字。
    private(set) var failures: [ProviderKind: FetchFailure] = [:]
    /// 每个 provider 最近一次成功拿到数据的时间（用于「数据停留在 3小时前」）。
    private(set) var snapshotAt: [ProviderKind: Date] = [:]
    private(set) var lastRefreshAt: Date?
    private(set) var isRefreshing = false

    /// 不可自愈的失败（key 失效 / 登录过期 / 凭据缺失）挂起自动重试，
    /// 直到用户点刷新、改 key 或删除该 provider。
    private var manualRetryNeeded: Set<ProviderKind> = []

    /// 设置窗口要聚焦的 key 输入框：面板卡片点「更新 Key」时写入，设置页读到就聚焦。
    var settingsFocusRequest: ProviderKind?

    /// 是否有 provider 处于失败状态（菜单栏图标据此加警示点）。
    var hasFailure: Bool { !failures.isEmpty }

    /// 菜单栏环形图标的取值。
    enum MenuBarRingValue {
        /// 已用百分比（环长 = 已用，颜色按用量分级）
        case percent(Double)
        /// 余额维度：满绿环 = 可用，灰环 = 不可用
        case balanceAvailable(Bool)
        /// 无数据
        case none
    }

    /// 按设置计算菜单栏图标取值。
    /// - providerRaw："all"（默认，全部）或 ProviderKind.rawValue
    /// - metricRaw："tightest"（默认）/ "5h" / "weekly" / "monthly" / "balance"
    /// 所选维度无数据时回退到最紧窗口。
    func menuBarRingValue() -> MenuBarRingValue {
        let defaults = UserDefaults.standard
        let providerRaw = defaults.string(forKey: "menuBarProvider") ?? "all"
        let metricRaw = defaults.string(forKey: "menuBarMetric") ?? "tightest"

        let candidates = snapshots.keys.filter { providerRaw == "all" || $0.rawValue == providerRaw }

        switch metricRaw {
        case "balance":
            for provider in candidates {
                if let balance = snapshots[provider]?.balances.first(where: \.isAvailable) {
                    _ = balance
                    return .balanceAvailable(true)
                }
            }
            for provider in candidates where !(snapshots[provider]?.balances.isEmpty ?? true) {
                return .balanceAvailable(false)
            }
            return .none
        case "5h", "weekly", "monthly":
            let label = switch metricRaw {
            case "5h": "5 小时窗"
            case "weekly": "本周"
            default: "本月"
            }
            // 单家数据源可能包含多个模型分组（如 Antigravity 的 Gemini 与 Claude & GPT），
            // 取同一维度里所有分组的最紧值。
            let values = candidates.flatMap { provider in
                (snapshots[provider]?.windows ?? [])
                    .filter { $0.label == label }
                    .map(\.usedPercent)
            }
            if let worst = values.max() {
                return .percent(worst)
            }
        default:
            break
        }

        // 最紧窗口（默认，或所选维度无数据时的回退）
        let all = candidates.flatMap { snapshots[$0]?.windows ?? [] }.map(\.usedPercent)
        guard let worst = all.max() else { return .none }
        return .percent(worst)
    }

    /// 菜单栏图标设置变化后调用：立即重绘图标（不重新拉网络）。
    func menuBarSettingsChanged() {
        didRefresh?()
    }

    private var autoRefreshTask: Task<Void, Never>?

    /// 每次刷新完成后回调（StatusBarController 用它更新菜单栏标题/图标）。
    var didRefresh: (() -> Void)?

    private let isDemoMode = ProcessInfo.processInfo.arguments.contains("--demo-data")
    /// 截图 / 回归用：演示模式再模拟一家 key 失效，验证「警示条 + 陈旧数据标记」的排版。
    private let isDemoFailure = ProcessInfo.processInfo.arguments.contains("--demo-failure")

    init() {
        if isDemoMode {
            // README 截图用演示模式：固定三家数据，不联网、不清空。
            // 也不碰 Keychain（连迁移都跳过）：演示不需要真实 key，
            // 而迁移会读真实条目、触发系统授权弹窗挡住主线程（截图就卡在启动这一步）。
            applyDemoData()
        } else {
            KeychainStore.migrateLegacyItems()
            reloadProviders()
            startAutoRefresh()
        }
    }

    private func applyDemoData() {
        providers = [.deepseek, .zaiCodingPlan, .opencodeGo]
        let now = Date()
        snapshots = [
            .zaiCodingPlan: UsageSnapshot(
                windows: [
                    UsageWindow(label: "5 小时窗", usedPercent: 34, resetsAt: Date().addingTimeInterval(3_600)),
                    UsageWindow(label: "本周", usedPercent: 51, resetsAt: Date().addingTimeInterval(172_800)),
                ],
                planLevel: "pro"
            ),
            .opencodeGo: UsageSnapshot(
                windows: [
                    UsageWindow(label: "5 小时窗", usedPercent: 10, resetsAt: Date().addingTimeInterval(3_600)),
                    UsageWindow(label: "本周", usedPercent: 15, resetsAt: Date().addingTimeInterval(200_000)),
                    UsageWindow(label: "本月", usedPercent: 18, resetsAt: Date().addingTimeInterval(1_000_000)),
                ],
                planLevel: "Go"
            ),
            .deepseek: UsageSnapshot(
                balances: [
                    BalanceInfo(currency: "CNY", total: "25.31", isAvailable: true),
                    BalanceInfo(currency: "USD", total: "0.00", isAvailable: true),
                ]
            ),
        ]
        snapshotAt = [.zaiCodingPlan: now, .opencodeGo: now, .deepseek: now]
        if isDemoFailure {
            // 保留 12 分钟前的旧快照，只把状态标成 key 失效——正是真实过期时的界面。
            snapshotAt[.opencodeGo] = now.addingTimeInterval(-12 * 60)
            failures[.opencodeGo] = FetchFailure(
                kind: .invalidKey,
                message: FetchError.invalidKey.errorDescription ?? "API key 失效或无权限（401/403）"
            )
        }
        lastRefreshAt = now
        didRefresh?()
    }

    func isConfigured(_ provider: ProviderKind) -> Bool {
        providers.contains(provider)
    }

    /// 菜单栏标题：所有窗口里最紧的已用百分比。
    var worstUsedPercent: Double? {
        snapshots.values.flatMap(\.windows).map(\.usedPercent).max()
    }

    /// 当前平台上可用的 provider：ChatGPT（~/.codex/auth.json）与 Antigravity（agy CLI）仅 macOS 提供。
    static var availableProviders: [ProviderKind] {
        #if os(macOS)
        ProviderKind.allCases
        #else
        ProviderKind.allCases.filter(\.usesStoredKey)
        #endif
    }

    func reloadProviders() {
        var next: [ProviderKind] = []
        for provider in Self.availableProviders {
            switch provider {
            case .deepseek, .zaiCodingPlan, .opencodeGo:
                switch KeychainStore.loadKeyResult(for: provider) {
                case .success:
                    next.append(provider)
                case .missing:
                    break
                case .failed(let status):
                    // 读不到 ≠ 没配：iCloud 同步条目在钥匙串暂不可用时会这样。
                    // 已配置过的 provider 保留在列表里并标一条警示，不让它凭空消失
                    // （否则界面会变成「尚未配置任何 API key」，用户以为 key 被删了）。
                    if providers.contains(provider) {
                        next.append(provider)
                        failures[provider] = FetchFailure(
                            kind: .credentialsMissing,
                            message: "读取钥匙串失败（OSStatus \(status)），已保留上次配置"
                        )
                    }
                }
            case .chatgpt:
                if ChatGPTClient.Credentials.exists() {
                    next.append(provider)
                }
            case .antigravity:
                if AntigravityClient.isAvailable() {
                    next.append(provider)
                }
            }
        }
        providers = next
        // 清掉已删除 provider 的残留状态，避免菜单栏标题 / 警示点吃到旧数据。
        let configured = Set(providers)
        for stale in Set(snapshots.keys).union(failures.keys) where !configured.contains(stale) {
            snapshots[stale] = nil
            snapshotAt[stale] = nil
            failures[stale] = nil
            manualRetryNeeded.remove(stale)
        }
    }

    /// - Parameter force: 用户主动刷新（面板刷新按钮 / iOS 下拉刷新 / 改完 key）传 true，
    ///   会清掉「不可自愈失败」的暂停标记并重试；自动刷新传 false。
    func refreshAll(force: Bool = false) async {
        if isDemoMode {
            // 演示模式：不联网，仅保留演示快照
            lastRefreshAt = Date()
            didRefresh?()
            return
        }
        reloadProviders()
        guard !isRefreshing else { return }
        if force { manualRetryNeeded.removeAll() }
        isRefreshing = true
        defer { isRefreshing = false }

        // 并发拉取各家；失败就地归一成 FetchFailure，每完成一家立即更新视图（避免 HTTP 接口干等 agy CLI 冷启动）。
        await withTaskGroup(of: (ProviderKind, FetchOutcome).self) { group in
            for provider in providers {
                // 等用户修凭据的 provider 不再自动重试：key 不会自己变好，
                // 每 5 分钟对必然 401 的端点打一次只是白费请求。
                if !force, manualRetryNeeded.contains(provider) { continue }
                let key = provider.usesStoredKey ? KeychainStore.loadKey(for: provider) : nil
                if provider.usesStoredKey && key == nil { continue }
                group.addTask {
                    switch await Self.fetch(provider: provider, key: key) {
                    case .success(let snapshot):
                        return (provider, FetchOutcome(snapshot: snapshot))
                    case .failure(let error):
                        return (provider, FetchOutcome(failure: FetchFailure(error: error)))
                    }
                }
            }
            for await (provider, outcome) in group {
                if let snapshot = outcome.snapshot {
                    snapshots[provider] = snapshot
                    snapshotAt[provider] = .now
                    failures[provider] = nil
                } else if let failure = outcome.failure {
                    // 旧快照保留：卡片会降级展示它 + 「数据停留在…」标记，而不是静默失效。
                    failures[provider] = failure
                    if failure.kind.needsManualRetry { manualRetryNeeded.insert(provider) }
                }
                didRefresh?()
            }
        }
        lastRefreshAt = Date()
        didRefresh?()
        // iOS：把最新快照写入 App Group 容器，供桌面小组件读取（widget 不碰网络和 key）。
        #if os(iOS)
        SnapshotStore.save(providers: providers, snapshots: snapshots)
        // 立即请求刷新小组件时间线，不必等 30 分钟周期
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    /// key 保存 / 删除后的入口：刷新配置并立即拉一次（force：清掉挂起的失效状态）。
    func providerDidChange() async {
        reloadProviders()
        await refreshAll(force: true)
    }

    private func startAutoRefresh() {
        guard autoRefreshTask == nil else { return }
        autoRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshAll()
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    /// 一次拉取的结果：成功给快照，失败给归一后的失败状态。
    private struct FetchOutcome: Sendable {
        var snapshot: UsageSnapshot?
        var failure: FetchFailure?

        init(snapshot: UsageSnapshot) {
            self.snapshot = snapshot
            self.failure = nil
        }

        init(failure: FetchFailure) {
            self.snapshot = nil
            self.failure = failure
        }
    }

    private nonisolated static func fetch(provider: ProviderKind, key: String?) async -> Result<UsageSnapshot, any Error> {
        do {
            let snapshot: UsageSnapshot
            switch provider {
            case .deepseek: snapshot = try await DeepSeekClient().fetchBalance(key: key ?? "")
            case .zaiCodingPlan: snapshot = try await ZAIClient().fetchQuota(key: key ?? "")
            case .opencodeGo: snapshot = try await OpenCodeGoClient().fetchUsage(key: key ?? "")
            case .chatgpt:
                #if os(macOS)
                snapshot = try await ChatGPTClient().fetchUsage()
                #else
                throw FetchError.credentialsMissing("iOS 版暂不支持 ChatGPT 数据源")
                #endif
            case .antigravity:
                #if os(macOS)
                snapshot = try await AntigravityClient().fetchUsage()
                #else
                throw FetchError.credentialsMissing("iOS 版暂不支持 Antigravity 数据源")
                #endif
            }
            return .success(snapshot)
        } catch {
            return .failure(error)
        }
    }
}
