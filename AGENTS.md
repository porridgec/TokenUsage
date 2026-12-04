# AGENTS.md

监测 token plan 订阅余额的 macOS 菜单栏应用（SwiftUI + Swift Package）+ iOS 版（SwiftUI，XcodeGen）。
V1 数据源：DeepSeek / Z.AI Coding Plan / OpenCode Go（双端）+ ChatGPT / Antigravity（仅 macOS，分别读 Codex CLI OAuth / 调 `agy` CLI）。

## 项目约定

- 与用户交流、文档、代码注释一律用中文；代码标识符保持英文。
- **界面文案全中文，日期格式也固定中文**：不要用 `.formatted()` 的系统 locale（英文系统会输出「重置 Sep 26 at 05:41」这种中英混排），统一走 `ResetTimeStyle.displayLocale`（zh_CN，24 小时制）+ 同年省略年份。注意 `Date.FormatStyle.timeZone(_:)` 是「时区名格式」不是时区值，要设时区得给 `style.timeZone` 属性赋值。
- macOS 侧是 Swift Package 的 executable target，不建 xcodeproj、不用 XcodeGen/Tuist（iOS 侧例外，见下）。
- 最低 macOS 15。App 形态：菜单栏常驻（NSStatusItem 自绘环形进度图标，NSPopover 下拉面板）+ 独立 NSWindow 设置窗口管理 API key。
- 构建 / 测试：`swift build` / `swift test`；**开发运行用 `Scripts/run-dev.sh`**（构建后用固定开发证书签名再跑；直接 `swift run` 的 ad-hoc 签名每次都变，Keychain 会每次弹访问授权）；**打包安装用 `Scripts/package.sh`**（走 XcodeGen 工程 + 自动签名出 development profile，装到 /Applications，需 Xcode 已登录开发者账号）。
- **iOS 工程**：源是 `project.yml`，`xcodeproj` 是 XcodeGen 生成物（已 gitignore，勿手改勿提交）。构建用 `Scripts/build-ios.sh`，模拟器运行用 `Scripts/run-ios-sim.sh`。iOS target 通过 `includes/excludes` 直接编译 `Sources/TokenUsage` 里的共享文件（AppKit 壳四个文件被 exclude），**没有独立 Core 模块、零 public 样板**——新增共享代码放进 Sources/TokenUsage 即双端可用，新增 macOS 专属文件记得同步加进 excludes。小组件 target 只编入 `SnapshotStore.swift` / `Models.swift` / `Views/UsageRingView.swift`。
- iOS 数据源为三家（无 ChatGPT / Antigravity）：ChatGPT 凭据来自 `~/.codex/auth.json`，Antigravity 依赖本机 `agy` CLI，iOS 上均不存在，`AppModel.availableProviders` 已按平台过滤。
- **小组件数据流**：app 每次刷新把快照 JSON 写入 App Group（`$(TOKENUSAGE_APP_GROUP)`，经 Info.plist 的 `TokenUsageAppGroup` 注入 `SnapshotStore`），widget 只读快照，不碰网络与 key。
- **README 截图（macOS）**：`--shot=` / `--show-panel` / `--show-settings` 必须在**正式安装版**上跑，且用 `open -n -a /Applications/TokenUsage.app --args …` 启动——直接 exec 二进制时 app 拿不到焦点，SwiftUI 控件按「非焦点」外观渲染，**进度条 tint 全变灰**（window 仍 `isKeyWindow=1`，光看日志发现不了）。另：`open` 启动的 cwd 不是仓库根，`--shot=` 目标路径必须写**绝对路径**；一次只截一个窗口（两个窗口同时开会互相抢 key）；外观统一加 `--appearance=dark`（系统外观、启动参数 `-AppleInterfaceStyle`、app 域 `AppleInterfaceStyle` 三者都压不住，只有运行时设 `NSApp.appearance` 有效，见 AppDelegate）；改完截图记得换文件名（-vN）击穿 GitHub Camo 缓存。
- **用量条不要用 `ProgressView`**：macOS 26 真实 `NSPopover` 里 `.tint` 首帧不生效、回落系统 accent 蓝（要等数值变化触发重绘才上色，所以会出现「有的条绿有的条蓝」的灵异现象）；窗口非焦点时控件色还会被灰显改写。列表条已改为自绘 `RemainingBar`（Capsule 轨道 + 按剩余比例的填充，纯形状 + 显式颜色），双端共享（ProviderCard/WindowRow）。
- **Mac → iOS 凭据导入（V1 主路径 = QR）**：Mac 设置页「导出到 iOS」生成二维码（`CredentialTransfer`，格式 `tokenusage-import:v1:<base64url>`），iOS「从 Mac 导入」扫码或粘贴。
- **Keychain 同步（方案 A 已打通，前提 = Xcode 自动签名）**：写 `kSecAttrSynchronizable=true` 条目要求进程带 `keychain-access-groups` entitlement **且**有匹配的 development profile——① CLI 签名（无 entitlement/profile）→ 同步写入 -34018、带 entitlement 无 profile 则启动即杀（exit 137），两者实测 2026-09；② profile 必须显式列出同名 keychain 组，`Mac Team Provisioning Profile: *` 通配组不满足（amfid -413 "No matching profile found"）。解法 = 在你的付费团队 portal 注册 Mac/iPhone 设备后，`package.sh` 走 Xcode 自动签名（entitlements 见 project.yml，团队通过 `DEVELOPMENT_TEAM` 环境变量注入）。另外 `kSecAttrSynchronizableAny` 的**删除**查询不匹配非同步条目，删除需按 true/false 各删一遍（KeychainStore 已处理）；CLI 工具查不到同步条目（无 entitlement），验证以 app 自身日志为准。
- 菜单栏用 `NSStatusItem` + `NSPopover`（AppKit），不要改回 `MenuBarExtra`：其 label 不支持「图标 + 文字」并排，组合时 SwiftUI 只取 Text、丢掉 Image。设置窗口也用 AppKit `NSWindow` 承载。
- 「登录时启动」用 `SMAppService.mainApp`，状态直接读系统登录项数据库（不另存 UserDefaults，系统设置里改动能同步）；注意它按 bundle 标识注册，**`swift run` 的无外壳二进制注册不了**（status = `.notFound`），改开关要在 /Applications 的正式版上验证。
- SF Symbols 的 `gauge.with.needle.*percent` 在 macOS 上**不存在**（iOS only），`NSImage(systemSymbolName:)` 会静默返回 nil——菜单栏图标用 `ImageRenderer` 自绘圆环（`UsageRingView`），别再试这些 symbol 名。
- **图标**：`swift Scripts/make-icon.swift` 用 CoreGraphics 矢量重绘生成——macOS `Configs/Resources/AppIcon.icns`（squircle 渐变底 + 用量环 + 闪电）、iOS `Sources/TokenUsageiOS/Assets.xcassets`（1024 方图）。改设计就改脚本再重跑，别直接改 png/icns。
- **失效处理约定（2026-10 重构，别再退回「静默失效」）**：所有抓取失败归一成 `FetchFailure`（`kind` 决定文案与修复动作），视图不接裸字符串。① 失败时**不清空** `snapshots`：卡片降级展示旧数据 + 橙色警示条 + 「数据停留在 X 前」，旧版「错误只存 errors 字典、卡片优先渲染快照」的写法会让 key 过期后界面一直装作正常；② 失败分流：401/403 → 换 key（给「更新 Key…」并聚焦设置页对应输入框）、ChatGPT 401 → 跑 codex、`URLError` → 手写中文文案（**不要**用 `localizedDescription`，英文系统会漏英文）；③ `needsManualRetry`（key 失效 / 登录过期）挂起自动刷新，只有刷新按钮 / 下拉刷新 / 改 key 走的 `refreshAll(force: true)` 才重试，避免每 5 分钟对必然 401 的端点打一次；④ Z.AI 无 `TOKENS_LIMIT`、DeepSeek 无 `balance_infos` 一律抛 `emptyUsage`，不渲染空白卡；⑤ 任一 provider 失败时菜单栏图标 `showsWarning` 带红点；⑥ Keychain 读失败（`loadKeyResult` 非 `.missing`）要保留 provider 并标警示，当成「未配置」会让数据源凭空消失、面板显示「尚未配置任何 API key」。
- **签名标识是个人团队独占的，已参数化脱敏**（Apple 不回收 Bundle ID / App Group）：仓库默认只保留 `Configs/Base.xcconfig` 中的占位值 `com.example.tokenusage`，个人 `DEVELOPMENT_TEAM` 与 `TOKENUSAGE_BUNDLE_ID` 放在已 gitignore 的 `Configs/Local.xcconfig`（或经环境变量传入），Mac/iOS/Widget Bundle ID、App Group（`group.$(TOKENUSAGE_BUNDLE_ID)`）与钥匙串组（`$(AppIdentifierPrefix)$(TOKENUSAGE_BUNDLE_ID)`）均自动派生。`package.sh` 必须用 `-destination 'platform=macOS'` + `-allowProvisioningDeviceRegistration`：`generic/platform=macOS` 不会登记本机 Mac，会报 "Your team has no devices"（实测 2026-12）。
- **换团队后 Keychain 里旧 key 读不到**：钥匙串条目按团队前缀的 access group 隔离，新团队签名后旧条目不可见、也不会「自动迁移」——需在设置里重新粘贴（之后 iCloud 同步/QR 才能在新组下重建）。
- API key 只存 Keychain：不得写入仓库、UserDefaults 明文或日志输出。

## V1 数据源（三个端点 2026-09 均已实测返回 200）

### DeepSeek（余额）

- `GET https://api.deepseek.com/user/balance`，头 `Authorization: Bearer <key>`
- 返回 `is_available` + `balance_infos[]`（`currency` / `total_balance` / `granted_balance` / `topped_up_balance`）
- 官方文档：api-docs.deepseek.com →「查询余额」

### Z.AI Coding Plan（额度百分比）

- `GET https://api.z.ai/api/monitor/usage/quota/limit`，头 Bearer + `User-Agent: opencode/1.18.31`（带此 UA 实测可用）
- 返回 `data.limits[]` 和 `data.level`（套餐档位，如 `pro`）；每条 limit 含 `type`（`TOKENS_LIMIT` / `TIME_LIMIT`）、`percentage`（已用百分比）、`nextResetTime`（毫秒时间戳）
- 多条 `TOKENS_LIMIT` 用 `unit` 区分窗口：**1=天、3=小时、5=月、6=周**（OpenClaw 源码 `provider-usage.fetch.zai.ts` 映射 1/3/5，Z.AI 官网确认计划为「5 小时 + 每周」双窗口，故 6=周）。实测 Pro 返回 5 小时窗（`unit=3,number=5`）与每周窗（`unit=6,number=1`）；OpenClaw 自己没映射 unit=6，界面上显示为 "Tokens (Limit)"
- `TIME_LIMIT` 是附加工具额度（search / web-reader / zread），月度重置，V1 可忽略（OpenClaw 把它标成 "Monthly"，别被误导）
- 判断多把 key 是否同账号：`GET https://api.z.ai/api/biz/subscription/list`，比对 `customerId`
- 死路：`/api/coding/paas/v4/quota` 返回 404，不要再试

### OpenCode Go（额度百分比）

- `GET https://opencode.ai/zen/go/v1/usage`，头 `Authorization: Bearer <key>`；**不需要** `x-opencode-session`（那是 chat 端点的要求）
- 返回三个窗口，`percent` 为已用百分比、`resetsAt` 为 ISO8601 重置时间：
  ```json
  {"usage":{"rolling":{"status":"ok","percent":0,"resetsAt":"2026-09-23T22:14:31.419Z"},
            "weekly":{"status":"ok","percent":15,"resetsAt":"2026-09-28T00:00:00.000Z"},
            "monthly":{"status":"ok","percent":18,"resetsAt":"2026-10-09T02:18:25.000Z"}}}
  ```
- 401 / 403 = key 过期或无权限；单个窗口 `percent` 越界（>100 或非有限数）应丢弃该窗口，不要 clamp 成 100%
- key 从 https://opencode.ai/auth 获取；本机开发凭据在 `~/.local/share/opencode/auth.json`（`opencode-go` / `zai-coding-plan` 条目，形如 `{type:"api", key}`），调试时可用，但不得打印或提交 key
- 参考实现：TokenBar（github.com/Nanako0129/TokenBar）的 `crates/tb_core_ffi/src/agent_opencode_go.rs`（移植自 mana.bar），含解码边界处理与响应测试样例

### ChatGPT（Plus / Pro 订阅，Codex CLI OAuth）

- 凭据：**不进 Keychain**，直接读 `~/.codex/auth.json` → `tokens.access_token` + `tokens.account_id`（Codex CLI 登录时写入，`auth_mode` 应为 `chatgpt`）
- `GET https://chatgpt.com/backend-api/wham/usage`，头 `Authorization: Bearer <token>`、`ChatGPT-Account-Id: <account_id>`、`originator: codex_cli_rs`、`Accept: application/json`（2026-09 实测 200）
- 返回 `rate_limit.primary_window`（5 小时，`limit_window_seconds=18000`）与 `secondary_window`（周，604800），各含 `used_percent`（已用百分比）+ `reset_at`（**Unix 秒**，注意与 Z.AI 的毫秒不同）；`plan_type`（如 `plus`）可当档位展示
- 已知限制：access token 过期返回 401，V1 不自动刷新（refresh token 轮换有写坏 auth.json 的风险）。`ChatGPTClient.fetchUsage` 把 401/403 转成 `FetchError.credentialExpired`，界面提示「在终端运行一次 codex」且**不给**「更新 Key」入口（OAuth 没有可粘贴的 key）
- 参考实现：OpenClaw `src/infra/provider-usage.fetch.codex.ts`（github.com/openclaw/openclaw）

### Antigravity（仅 macOS，官方 `agy` CLI 方案 A）

- 凭据：**不进 Keychain、不碰 OAuth token**（复用 Antigravity 内部 OAuth client 直连 Cloud Code 有 Google ToS 封号风险，禁止走直连 OAuth）；直接调用官方 `agy -p "/usage" --output-format json`（2026-12 实测可用，不发模型请求、不消耗配额）
- 可执行文件解析：优先 `ANTIGRAVITY_CLI_PATH`（若设且无效则不回退），再查 `PATH` 及 macOS 常见目录（`~/.local/bin/agy`、`/opt/homebrew/bin/agy`、`/usr/local/bin/agy`、`Gemini.app` 内置路径；注意 `.app` 启动时默认 `PATH` 不含 `~/.local/bin` 与 Homebrew）
- 调用防护：子进程必须注入 `AGY_CLI_DISABLE_AUTO_UPDATE=true`（小写 `"true"`，`"1"` 会被忽略，防被动轮询触发后台下载更新）与 `AGY_HUD_NESTED=1`；并在独立临时目录放直接 `exit 1` 的 `open` 脚本前置进 `PATH`、同时设 `BROWSER` 指向它，防止会话过期时静默弹浏览器 OAuth 页
- 返回结构：`status == "SUCCESS"` + `command.name == "usage"` + `command.data.groups[].buckets[]`，每个 bucket 含 `window`（`5h` / `weekly`）、`remaining_fraction`（0...1）和 `reset_time`（ISO8601）；未消耗桶的 `reset_time` 为 `1970-01-01T00:00:00Z`（Unix epoch 0）或 `0001-01-01T00:00:00Z`，解码时 `timeIntervalSince1970 <= 0` 必须过滤为 `nil`
- 展示：`UsageWindow.group` 区分多模型池（如 `Gemini`、`Claude & GPT`），`ProviderCard` 按组展示且组内保持 `5 小时窗` 在前、`本周` 在后；菜单栏维度取值在多组间取最紧值
