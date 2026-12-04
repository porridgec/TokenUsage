import SwiftUI

/// 菜单栏下拉面板：各 provider 的额度卡片 + 刷新 / 设置入口。
struct MenuContent: View {
    let model: AppModel
    /// 参数是要聚焦的 key 输入框（nil = 只打开设置窗口）
    let onOpenSettings: (ProviderKind?) -> Void

    var body: some View {
        VStack(spacing: 10) {
            if model.providers.isEmpty {
                emptyState
            } else {
                ForEach(model.providers) { provider in
                    ProviderCard(
                        provider: provider,
                        snapshot: model.snapshots[provider],
                        snapshotAt: model.snapshotAt[provider],
                        failure: model.failures[provider],
                        onFix: { onOpenSettings(provider) }
                    )
                }
            }

            Divider()

            HStack {
                if let lastRefreshAt = model.lastRefreshAt {
                    Text("上次刷新 \(lastRefreshAt.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await model.refreshAll(force: true) }
                } label: {
                    if model.isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(model.isRefreshing)
                Button("设置…") { onOpenSettings(nil) }
            }
        }
        .padding(12)
        .frame(width: 330)
        .onAppear {
            // 打开面板只补一次常规刷新（不 force）：失效的 key 不该因为「多开几次面板」
            // 就被反复重试，用户要重试请点刷新按钮。
            Task { await model.refreshAll() }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "key")
                .font(.title2)
            Text("尚未配置任何 API key")
                .font(.headline)
            Text("在设置中添加 DeepSeek / Z.AI / OpenCode Go 的 key")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("打开设置") { onOpenSettings(nil) }
        }
        .padding(.vertical, 12)
    }
}

