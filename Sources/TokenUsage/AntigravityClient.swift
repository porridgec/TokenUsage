import Foundation
#if os(macOS)
import Darwin
#endif

/// Antigravity 订阅额度查询（仅 macOS，方案 A：调用官方 `agy` CLI）。
/// 契约（AGENTS.md，2026-12 实测）：
/// 执行 `agy -p "/usage" --output-format json`（不发模型请求、不消耗配额、不接触 OAuth token）。
/// 返回 `command.data.groups[].buckets[]`，按模型组（Gemini / Claude & GPT 等）提供
/// `window`（5h / weekly）、`remaining_fraction`（0...1）与 `reset_time`（ISO8601）。
/// 未开始消耗的桶 `reset_time` 为 Unix epoch 0（1970-01-01T00:00:00Z）或 Go 零时间，解码时过滤为 nil。
struct AntigravityClient: Sendable {
    /// 单次 CLI 查询超时时间（冷启动通常 2–7 秒，30 秒兜底）。
    private static let timeoutSeconds: Double = 30
    /// 限制子进程输出体积（1 MiB），防止异常输出占用过多内存。
    private static let maxOutputBytes = 1_048_576

    /// 检查本机是否安装了可用的 `agy` CLI（仅做轻量路径检查，不启动子进程）。
    static func isAvailable() -> Bool {
        #if os(macOS)
        resolveExecutableURL() != nil
        #else
        false
        #endif
    }

    #if os(macOS)
    /// 解析 `agy` 可执行文件路径：
    /// 1. 环境变量 `ANTIGRAVITY_CLI_PATH`（若已设置且非空，以其为准，不再回退）
    /// 2. 当前进程 PATH
    /// 3. macOS 常见安装目录（GUI .app 启动时 PATH 通常不含 ~/.local/bin 和 Homebrew）
    static func resolveExecutableURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> URL? {
        if let override = environment["ANTIGRAVITY_CLI_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty
        {
            let expanded = (override as NSString).expandingTildeInPath
            return isExecutable(expanded) ? URL(fileURLWithPath: expanded) : nil
        }

        var candidates: [String] = []
        if let pathEnv = environment["PATH"], !pathEnv.isEmpty {
            for dir in pathEnv.split(separator: ":") where !dir.isEmpty {
                candidates.append(URL(fileURLWithPath: String(dir)).appendingPathComponent("agy").path)
            }
        }
        candidates.append(contentsOf: [
            homeDirectory.appendingPathComponent(".local/bin/agy").path,
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            "/Applications/Gemini.app/Contents/MacOS/agy",
            homeDirectory.appendingPathComponent("Applications/Gemini.app/Contents/MacOS/agy").path,
        ])

        var seen: Set<String> = []
        for path in candidates where seen.insert(path).inserted {
            if isExecutable(path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }
    #endif

    func fetchUsage() async throws -> UsageSnapshot {
        #if os(macOS)
        guard let executableURL = Self.resolveExecutableURL() else {
            throw FetchError.credentialsMissing(
                "未找到 Antigravity CLI（agy）。\n请先安装 agy 并在终端运行一次 agy 完成登录。"
            )
        }

        let guardDir = try Self.makeNoBrowserGuardDirectory()
        defer { try? FileManager.default.removeItem(at: guardDir.directory) }

        var environment = ProcessInfo.processInfo.environment
        let fallbackPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        let basePath = environment["PATH"].flatMap { $0.isEmpty ? nil : $0 } ?? fallbackPath
        environment["PATH"] = "\(guardDir.directory.path):\(basePath)"
        environment["BROWSER"] = guardDir.browserScript.path
        // 禁止被动轮询触发后台自动下载 CLI 更新（必须用小写 "true"，"1" 会被忽略）。
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        // 防止用户在旧版 CLI 装了 agy-hud 时在 -p 模式下被嵌套触发状态栏脚本。
        environment["AGY_HUD_NESTED"] = "1"

        let runner = CommandRunner()
        let output: CommandRunner.Output
        do {
            output = try await runner.run(
                executableURL: executableURL,
                arguments: ["-p", "/usage", "--output-format", "json"],
                environment: environment,
                workingDirectoryURL: guardDir.directory,
                timeoutSeconds: Self.timeoutSeconds,
                maxOutputBytes: Self.maxOutputBytes
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw FetchError.commandFailed("无法启动 Antigravity CLI：\(error.localizedDescription)")
        }

        if output.timedOut {
            throw FetchError.commandFailed(
                "Antigravity 查询超时，请检查网络或在终端运行一次 agy 确认登录状态"
            )
        }

        if output.exitCode != 0 {
            // 即使退出码非 0，CLI 仍可能在 stdout 输出结构化错误或认证提示。
            if let authError = Self.classifyFailure(stdout: output.stdout, stderr: output.stderr) {
                throw authError
            }
            throw FetchError.commandFailed(
                "Antigravity CLI 执行失败（退出码 \(output.exitCode)），请在终端运行 agy 检查"
            )
        }

        return try Self.decode(output.stdout)
        #else
        throw FetchError.credentialsMissing("iOS 版暂不支持 Antigravity 数据源")
        #endif
    }

    // MARK: 响应解码

    static func decode(_ data: Data) throws -> UsageSnapshot {
        guard let dto = decodeDTO(from: data) else {
            throw FetchError.badResponse
        }

        if let status = dto.status, status.uppercased() != "SUCCESS" {
            let detail = [dto.error, dto.response].compactMap { $0 }.joined(separator: " ")
            if isAuthFailureText(detail) {
                throw FetchError.commandFailed("Antigravity 未登录或会话已过期，请在终端运行 agy 重新登录")
            }
            if isAPIKeyModeText(detail) {
                throw FetchError.commandFailed("当前 Antigravity 使用 API Key 模式，不包含订阅配额")
            }
            throw FetchError.commandFailed("Antigravity 返回异常状态（\(status)），请在终端运行 agy 检查")
        }

        guard let command = dto.command,
              command.name == "usage",
              let groups = command.data?.groups
        else {
            throw FetchError.badResponse
        }

        var windows: [UsageWindow] = []
        for group in groups {
            let groupTitle = groupDisplayName(group.name)
            var groupEntries: [(sortOrder: Int, originalIndex: Int, window: UsageWindow)] = []

            for (idx, bucket) in (group.buckets ?? []).enumerated() {
                if bucket.disabled == true { continue }
                guard let fraction = bucket.remainingFraction,
                      fraction.isFinite,
                      fraction >= 0,
                      fraction <= 1
                else { continue }

                // 保留一位小数（0.9172... → 已用 8.3%、剩 91.7%；整数如 1.0 → 0%、剩 100%），
                // 同时消除 1 - 0.7 = 0.30000000000000004 这类浮点尾差。
                let usedPercent = ((1 - fraction) * 1000).rounded() / 10
                let meta = windowMeta(window: bucket.window, id: bucket.id, name: bucket.name)
                let resetsAt = parseResetDate(bucket.resetTime)
                groupEntries.append((
                    sortOrder: meta.sortOrder,
                    originalIndex: idx,
                    window: UsageWindow(
                        label: meta.label,
                        usedPercent: usedPercent,
                        resetsAt: resetsAt,
                        group: groupTitle
                    )
                ))
            }

            // 组内按短周期到长周期排序（5 小时窗在前、本周在后），与其他数据源保持一致。
            groupEntries.sort { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.originalIndex < rhs.originalIndex
            }
            windows.append(contentsOf: groupEntries.map(\.window))
        }

        guard !windows.isEmpty else { throw FetchError.emptyUsage }
        return UsageSnapshot(windows: windows, balances: [], planLevel: nil)
    }

    /// 组名精简：常见组名压缩成适合卡片展示的短标题，未知/版本化组名（如 Gemini 4 Argon）原样保留。
    static func groupDisplayName(_ rawName: String?) -> String {
        let trimmed = (rawName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "模型配额" }
        let lower = trimmed.lowercased()
        if lower == "gemini models" || lower == "gemini" {
            return "Gemini"
        }
        if lower.contains("claude") && lower.contains("gpt") {
            return "Claude & GPT"
        }
        return trimmed
    }

    /// 窗口标签与组内排序权重映射（5 小时窗 → 天窗 → 本周 → 本月）。
    static func windowMeta(window: String?, id: String?, name: String?) -> (label: String, sortOrder: Int) {
        let normalizedWindow = (window ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalizedWindow {
        case "5h", "five_hour", "5_hour", "session":
            return ("5 小时窗", 0)
        case "daily", "1d", "24h":
            return ("1 天窗", 1)
        case "weekly", "7d", "week":
            return ("本周", 2)
        case "monthly", "30d", "month":
            return ("本月", 3)
        default:
            break
        }

        let hint = [id, name].compactMap { $0?.lowercased() }.joined(separator: " ")
        if hint.contains("5h") || hint.contains("five hour") || hint.contains("5-hour") {
            return ("5 小时窗", 0)
        }
        if hint.contains("daily") {
            return ("1 天窗", 1)
        }
        if hint.contains("weekly") || hint.contains("week") {
            return ("本周", 2)
        }
        if hint.contains("monthly") || hint.contains("month") {
            return ("本月", 3)
        }

        let fallback = [name, id]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "配额"
        return (fallback, 99)
    }

    /// 解析 ISO8601 重置时间；过滤哨兵时间（Unix epoch 0：1970-01-01T00:00:00Z
    /// 与 Go 零时间：0001-01-01T00:00:00Z），避免未开始消耗的窗口误显示「即将重置」。
    static func parseResetDate(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        guard let date = OpenCodeGoClient.parseDate(string) else { return nil }
        guard date.timeIntervalSince1970 > 0 else { return nil }
        return date
    }

    private static func decodeDTO(from data: Data) -> DTO? {
        let decoder = JSONDecoder()
        if let dto = try? decoder.decode(DTO.self, from: data) {
            return dto
        }
        // 兜底：若 CLI 输出前后混入非 JSON 提示行，截取首尾大括号间的 JSON 再试。
        guard let start = data.firstIndex(of: UInt8(ascii: "{")),
              let end = data.lastIndex(of: UInt8(ascii: "}")),
              start < end
        else { return nil }
        return try? decoder.decode(DTO.self, from: Data(data[start...end]))
    }

    private static func classifyFailure(stdout: Data, stderr: Data) -> FetchError? {
        let combined = [
            String(data: stdout, encoding: .utf8),
            String(data: stderr, encoding: .utf8),
        ]
        .compactMap { $0 }
        .joined(separator: "\n")

        if isAuthFailureText(combined) {
            return .commandFailed("Antigravity 未登录或会话已过期，请在终端运行 agy 重新登录")
        }
        if isAPIKeyModeText(combined) {
            return .commandFailed("当前 Antigravity 使用 API Key 模式，不包含订阅配额")
        }
        return nil
    }

    private static func isAuthFailureText(_ text: String) -> Bool {
        let lower = text.lowercased()
        let markers = [
            "not logged in",
            "sign in",
            "login required",
            "unauthenticated",
            "unauthorized",
            "oauth",
            "credential",
            "401",
            "token expired",
            "re-authenticate",
        ]
        return markers.contains { lower.contains($0) }
    }

    private static func isAPIKeyModeText(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("api key") && (lower.contains("quota") || lower.contains("subscription"))
    }

    // MARK: 响应模型

    private struct DTO: Decodable {
        struct CommandDTO: Decodable {
            struct DataDTO: Decodable {
                struct GroupDTO: Decodable {
                    struct BucketDTO: Decodable {
                        let id: String?
                        let name: String?
                        let window: String?
                        let remainingFraction: Double?
                        let resetTime: String?
                        let disabled: Bool?

                        enum CodingKeys: String, CodingKey {
                            case id
                            case name
                            case window
                            case remainingFraction = "remaining_fraction"
                            case resetTime = "reset_time"
                            case disabled
                        }
                    }

                    let name: String?
                    let buckets: [BucketDTO]?
                }

                let groups: [GroupDTO]?
            }

            let name: String?
            let data: DataDTO?
        }

        let status: String?
        let response: String?
        let error: String?
        let command: CommandDTO?
    }

    // MARK: macOS 子进程执行与浏览器拦截

    #if os(macOS)
    /// 创建独立临时目录并放置直接退出的 `open` 替身脚本，
    /// 防止未登录或会话过期时 `agy -p` 静默弹出浏览器 OAuth 页面。
    private static func makeNoBrowserGuardDirectory() throws -> (directory: URL, browserScript: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokenusage-agy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let scriptContent = Data("#!/bin/sh\nexit 1\n".utf8)
        let openURL = dir.appendingPathComponent("open")
        try scriptContent.write(to: openURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: openURL.path)
        return (dir, openURL)
    }

    /// 线程安全的字节容器（用于在后台读取线程与等待线程间传递管道内容）。
    private final class DataBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Data()

        func set(_ data: Data) {
            lock.lock()
            value = data
            lock.unlock()
        }

        func get() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    /// 单次子进程执行器：并发读取 stdout/stderr（防管道满死锁），
    /// 支持超时/取消自动清理，并避免孙进程继承管道导致永久阻塞。
    private final class CommandRunner: @unchecked Sendable {
        struct Output: Sendable {
            let exitCode: Int32
            let stdout: Data
            let stderr: Data
            let timedOut: Bool
        }

        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false
        private var timedOut = false
        private var exited = false

        func run(
            executableURL: URL,
            arguments: [String],
            environment: [String: String],
            workingDirectoryURL: URL,
            timeoutSeconds: Double,
            maxOutputBytes: Int
        ) async throws -> Output {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        self.executeSync(
                            executableURL: executableURL,
                            arguments: arguments,
                            environment: environment,
                            workingDirectoryURL: workingDirectoryURL,
                            timeoutSeconds: timeoutSeconds,
                            maxOutputBytes: maxOutputBytes,
                            continuation: continuation
                        )
                    }
                }
            } onCancel: {
                self.cancel()
            }
        }

        private func executeSync(
            executableURL: URL,
            arguments: [String],
            environment: [String: String],
            workingDirectoryURL: URL,
            timeoutSeconds: Double,
            maxOutputBytes: Int,
            continuation: CheckedContinuation<Output, any Error>
        ) {
            let process = Process()
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()

            process.executableURL = executableURL
            process.arguments = arguments
            process.environment = environment
            process.currentDirectoryURL = workingDirectoryURL
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            lock.lock()
            if cancelled {
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return
            }
            lock.unlock()

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
                return
            }

            lock.lock()
            self.process = process
            let cancelledDuringLaunch = cancelled
            lock.unlock()
            if cancelledDuringLaunch {
                terminateRunningProcess()
            }

            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + timeoutSeconds)
            timer.setEventHandler { [weak self] in
                self?.markTimedOut()
            }
            timer.resume()
            defer { timer.cancel() }

            let stdoutBox = DataBox()
            let stderrBox = DataBox()

            // 延长 Pipe 生命周期直至读写与子进程彻底结束，避免 Release 模式 ARC 提前释放关掉 fd。
            withExtendedLifetime((stdoutPipe, stderrPipe)) {
                let stdoutFD = stdoutPipe.fileHandleForReading.fileDescriptor
                let stderrFD = stderrPipe.fileHandleForReading.fileDescriptor

                let readGroup = DispatchGroup()
                readGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    stdoutBox.set(self.readPipe(fd: stdoutFD, maxBytes: maxOutputBytes))
                    readGroup.leave()
                }
                readGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    stderrBox.set(self.readPipe(fd: stderrFD, maxBytes: maxOutputBytes))
                    readGroup.leave()
                }

                process.waitUntilExit()

                lock.lock()
                exited = true
                self.process = nil
                lock.unlock()

                readGroup.wait()
            }

            lock.lock()
            let wasCancelled = cancelled
            let wasTimedOut = timedOut
            lock.unlock()

            if wasCancelled && !wasTimedOut {
                continuation.resume(throwing: CancellationError())
                return
            }

            continuation.resume(returning: Output(
                exitCode: process.terminationStatus,
                stdout: stdoutBox.get(),
                stderr: stderrBox.get(),
                timedOut: wasTimedOut
            ))
        }

        private func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
            terminateRunningProcess()
        }

        private func markTimedOut() {
            lock.lock()
            timedOut = true
            lock.unlock()
            terminateRunningProcess()
        }

        private func terminateRunningProcess() {
            lock.lock()
            let running = process
            let pid = running?.processIdentifier ?? 0
            let isRunning = running?.isRunning == true
            lock.unlock()

            guard isRunning, let running else { return }
            running.terminate()
            if pid > 0 {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) {
                    self.forceKillIfStillRunning(pid: pid)
                }
            }
        }

        private func forceKillIfStillRunning(pid: Int32) {
            lock.lock()
            let shouldKill = (process?.processIdentifier == pid) && (process?.isRunning == true)
            lock.unlock()
            if shouldKill {
                kill(pid, SIGKILL)
            }
        }

        private func shouldStopReading() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled || timedOut || exited
        }

        /// 通过 poll + read 分块读取管道直到 EOF 或终止信号，
        /// 既避免管道写满死锁，也防止孙进程继承 fd 造成无限等待。
        private func readPipe(fd: Int32, maxBytes: Int) -> Data {
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)

            while true {
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = Darwin.poll(&pfd, 1, 200)
                if ready == 0 {
                    if shouldStopReading() { break }
                    continue
                }
                if ready < 0 {
                    if errno == EINTR { continue }
                    break
                }

                let readable = (pfd.revents & Int16(POLLIN)) != 0 || (pfd.revents & Int16(POLLHUP)) != 0
                if readable {
                    let count = buffer.withUnsafeMutableBytes { rawBuffer in
                        Darwin.read(fd, rawBuffer.baseAddress, rawBuffer.count)
                    }
                    if count > 0 {
                        let remaining = maxBytes - data.count
                        if remaining > 0 {
                            data.append(contentsOf: buffer.prefix(min(count, remaining)))
                        }
                        continue
                    }
                    if count == 0 { break }
                    if errno == EINTR { continue }
                    break
                }

                if (pfd.revents & Int16(POLLERR | POLLNVAL)) != 0 {
                    break
                }
            }
            return data
        }
    }
    #endif
}
