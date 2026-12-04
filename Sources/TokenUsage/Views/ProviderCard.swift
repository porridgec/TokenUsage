import SwiftUI

// 以下两个视图双端共享（macOS 菜单栏面板 / iOS 主界面）。

/// 单个 provider 的额度卡片。
/// 刷新失败时不清空旧数据，而是「降级展示 + 警示条 + 数据停留在多久前」：
/// 旧版把错误存在另一个字典里、卡片又优先渲染快照，于是 key 失效后界面会一直
/// 装作一切正常（要重启 app 或开设置页才看得到红字）。
struct ProviderCard: View {
    let provider: ProviderKind
    let snapshot: UsageSnapshot?
    /// 该快照的拉取时间（nil 表示还没成功过）。
    let snapshotAt: Date?
    let failure: FetchFailure?
    /// key 失效时的修复入口：打开设置并聚焦这个 provider 的输入框。
    var onFix: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(provider.displayName).font(.headline)
                Spacer()
                if let planLevel = snapshot?.planLevel {
                    Text(planLevel)
                        .font(.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quinary, in: Capsule())
                }
            }

            if let failure {
                FailureBanner(
                    failure: failure,
                    // ChatGPT 走 OAuth，没有可粘贴的 key，不提供「更新 Key」
                    onFix: failure.kind.offersKeyFix ? onFix : nil
                )
            }

            if let snapshot {
                ForEach(windowSections(snapshot.windows)) { section in
                    if let title = section.title {
                        Text(title)
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundStyle(.secondary)
                            .padding(.top, section.index > 0 ? 4 : 0)
                    }
                    ForEach(section.windows) { window in
                        WindowRow(window: window)
                    }
                }
                // 多币种余额逐行展示（DeepSeek 账户可能同时有 CNY 和 USD）
                ForEach(snapshot.balances) { balance in
                    Text("余额 \(balance.displayText)")
                        .font(.subheadline)
                        .foregroundStyle(balance.isAvailable ? .primary : .secondary)
                }
                if failure != nil, let snapshotAt {
                    StaleMark(snapshotAt: snapshotAt)
                }
            } else if failure == nil {
                ProgressView().controlSize(.small)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(.quinary.opacity(0.5))
        )
    }

    private struct WindowSection: Identifiable {
        let index: Int
        let title: String?
        let windows: [UsageWindow]

        var id: String { "\(index)::\(title ?? "")" }
    }

    /// 按出现顺序把同组窗口归并成小节；无分组的数据源退化为单个无标题小节。
    private func windowSections(_ windows: [UsageWindow]) -> [WindowSection] {
        var grouped: [(title: String?, windows: [UsageWindow])] = []
        for window in windows {
            if let lastIndex = grouped.indices.last, grouped[lastIndex].title == window.group {
                grouped[lastIndex].windows.append(window)
            } else {
                grouped.append((title: window.group, windows: [window]))
            }
        }
        return grouped.enumerated().map { idx, item in
            WindowSection(index: idx, title: item.title, windows: item.windows)
        }
    }
}

/// 失败警示条：一句话原因 +（能修时）更新入口。
private struct FailureBanner: View {
    let failure: FetchFailure
    let onFix: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .padding(.top, 1)
                Text(failure.message)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            if let onFix {
                Button("更新 Key…", action: onFix)
                    .font(.caption)
                    .buttonStyle(.borderless)
                    // 与上方警示文案左对齐（图标宽 + 间距）
                    .padding(.leading, 14)
            }
        }
    }
}

/// 陈旧数据标记：失败但保留了旧快照时，交代数字是什么时候的。
private struct StaleMark: View {
    let snapshotAt: Date

    var body: some View {
        // 每分钟重算一次即可，不必让整张卡片跟着逐秒重绘
        TimelineView(.periodic(from: .now, by: 60)) { context in
            Text("数据停留在 \(RelativeTimeText.ago(from: context.date, to: snapshotAt))")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }
}

/// 单个窗口行：标签 + 用量条 + 剩余百分比 + 重置时间。
struct WindowRow: View {
    let window: UsageWindow

    /// 展示风格由设置页决定（默认值倒计时），改完立即生效，无需重启。
    @AppStorage("resetTimeStyle") private var resetTimeStyle = ResetTimeStyle.countdown.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(window.label)
                    .foregroundStyle(.secondary)
                    .frame(width: 76, alignment: .leading)
                // 电池语义：条长 = 剩余额度，与环形图标一致（绿=充足，随消耗缩短变橙/红）
                RemainingBar(remainingPercent: window.remainingPercent, tint: tint)
                Text("剩 \(window.remainingPercent.compactPercentText)%")
                    .monospacedDigit()
                    .frame(width: 64, alignment: .trailing)
            }
            if let resetsAt = window.resetsAt {
                resetTimeText(resetsAt)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .padding(.leading, 76)
            }
        }
    }

    /// 倒计时是分钟粒度，30 秒重绘一次即可保持新鲜，不必逐秒跳动。
    @ViewBuilder
    private func resetTimeText(_ resetsAt: Date) -> some View {
        if style == .countdown {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                if let countdown = ResetTimeStyle.countdownText(from: context.date, to: resetsAt) {
                    Text("重置 \(countdown)后")
                } else {
                    Text("即将重置")
                }
            }
        } else {
            Text("重置 \(ResetTimeStyle.absoluteText(resetsAt))")
        }
    }

    private var style: ResetTimeStyle {
        ResetTimeStyle(rawValue: resetTimeStyle) ?? .countdown
    }

    /// 剩余 <15% 红、<40% 橙、≥40% 绿（与环形图标阈值一致）。
    private var tint: Color {
        switch window.remainingPercent {
        case ..<15: .red
        case ..<40: .orange
        default: .green
        }
    }
}

/// 自绘电池条：胶囊轨道 + 按剩余比例的填充。
/// 不用 ProgressView 的原因（macOS 26 实测）：真实 NSPopover 里 `.tint` 首帧不生效、
/// 回落系统 accent 蓝，要等数值变化触发重绘才上色；纯形状 + 显式颜色完全可控，
/// 顺带免疫「非焦点窗口控件灰显」那类问题（面板未激活时打开也保持正确配色）。
private struct RemainingBar: View {
    let remainingPercent: Double
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            let fraction = CGFloat(min(max(remainingPercent, 0), 100) / 100)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.25))
                Capsule()
                    .fill(tint)
                    .frame(width: max(geo.size.width * fraction, 4))
            }
        }
        .frame(height: 6)
        .animation(.easeOut(duration: 0.3), value: remainingPercent)
    }
}
