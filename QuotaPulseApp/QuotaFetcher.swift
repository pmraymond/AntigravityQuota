import AppKit
import Combine
import Foundation
import ServiceManagement
import SwiftUI
import WidgetKit

@MainActor
final class QuotaFetcher: ObservableObject {
    static let shared = QuotaFetcher()

    @Published var snapshot: QuotaSnapshot?
    @Published var isLoading: Bool = false
    @Published var lastError: String?

    @Published var isAGYMissing: Bool = false
    @Published var isCodexMissing: Bool = false
    @Published var needsAGYLogin: Bool = false
    @Published var needsCodexLogin: Bool = false

    @Published var isInstallingAGY: Bool = false
    @Published var installMessage: String?

    @Published var isSigningInAGY: Bool = false
    @Published var isSigningInCodex: Bool = false
    @Published var authStatusMessage: String?

    @Published var preferences: QuotaPreferences {
        didSet {
            QuotaStore.savePreferences(preferences)
            restartTimer()
        }
    }
    @Published var launchAtLogin: Bool = false

    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var widgetRefreshObserver: NSObjectProtocol?
    private var refreshTask: Task<Void, Never>?
    private var activeAGYLoginProcess: Process?
    private var activeCodexLoginProcess: Process?

    var hasAntigravityApp: Bool {
        let home = QuotaStore.realUserHomeDirectory().path
        return FileManager.default.fileExists(atPath: "/Applications/Antigravity.app")
            || FileManager.default.fileExists(atPath: "\(home)/Applications/Antigravity.app")
    }

    var shouldShowAGYInstallCard: Bool {
        isAGYMissing && (hasAntigravityApp || isCodexMissing)
    }

    static let agyInstallCommand = "curl -fsSL https://antigravity.google/cli/install.sh | bash"

    private init() {
        self.preferences = QuotaStore.loadPreferences()
        self.snapshot = QuotaStore.loadSnapshot()
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self?.refresh()
            }
        }

        widgetRefreshObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.raymondlin.QuotaPulse.refreshRequested"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }

        restartTimer()
        refresh()
    }

    deinit {
        timer?.invalidate()
        activeAGYLoginProcess?.terminate()
        activeCodexLoginProcess?.terminate()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        if let widgetRefreshObserver {
            DistributedNotificationCenter.default().removeObserver(widgetRefreshObserver)
        }
    }

    func restartTimer() {
        timer?.invalidate()
        let seconds = TimeInterval(max(1, preferences.refreshIntervalMinutes) * 60)
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            lastError = "开机自启设置失败：\(error.localizedDescription)"
        }
    }

    // MARK: - In-App One-Click Install & Browser Login

    func installAGYCLI() {
        guard !isInstallingAGY else { return }
        isInstallingAGY = true
        installMessage = "正在下载并安装官方 Antigravity 组件..."

        Task { [weak self] in
            guard let self else { return }
            let result = await Self.runAGYInstaller()
            await MainActor.run {
                self.isInstallingAGY = false
                switch result {
                case .success:
                    self.installMessage = "安装完成，正在同步额度..."
                    self.isAGYMissing = false
                    self.refresh()
                case .failure(let err):
                    self.installMessage = "安装失败：\(err.localizedDescription)"
                }
            }
        }
    }

    func signInAGY() {
        guard !isSigningInAGY else { return }
        guard let binaryPath = Self.resolveAGYBinary() else {
            isAGYMissing = true
            return
        }

        isSigningInAGY = true
        authStatusMessage = "正在打开浏览器，请在网页中完成 Google 账号授权..."

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = ["login"]
        process.environment = Self.buildCLIEnvironment()
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        activeAGYLoginProcess = process

        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome: Result<Void, FetchError> = Self.runBrowserLoginProcess(
                process: process,
                outPipe: outPipe,
                errPipe: errPipe,
                timeoutSeconds: 180
            )
            await MainActor.run {
                guard let self else { return }
                self.activeAGYLoginProcess = nil
                let wasCancelled = !self.isSigningInAGY
                self.isSigningInAGY = false
                if wasCancelled { return }

                switch outcome {
                case .success:
                    self.needsAGYLogin = false
                    self.authStatusMessage = nil
                    self.refresh()
                case .failure(let err):
                    self.authStatusMessage = "登录未完成：\(err.localizedDescription)"
                }
            }
        }
    }

    func cancelAGYSignIn() {
        isSigningInAGY = false
        activeAGYLoginProcess?.terminate()
        activeAGYLoginProcess = nil
        authStatusMessage = nil
    }

    func signInCodex() {
        guard !isSigningInCodex else { return }
        guard let binaryPath = Self.resolveCodexBinary() else {
            isCodexMissing = true
            return
        }

        isSigningInCodex = true
        authStatusMessage = "正在打开浏览器，请在网页中完成 OpenAI 账号授权..."

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = ["login"]
        process.environment = Self.buildCLIEnvironment()
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        activeCodexLoginProcess = process

        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome: Result<Void, FetchError> = Self.runBrowserLoginProcess(
                process: process,
                outPipe: outPipe,
                errPipe: errPipe,
                timeoutSeconds: 180
            )
            await MainActor.run {
                guard let self else { return }
                self.activeCodexLoginProcess = nil
                let wasCancelled = !self.isSigningInCodex
                self.isSigningInCodex = false
                if wasCancelled { return }

                switch outcome {
                case .success:
                    self.needsCodexLogin = false
                    self.authStatusMessage = nil
                    self.refresh()
                case .failure(let err):
                    self.authStatusMessage = "Codex 登录未完成：\(err.localizedDescription)"
                }
            }
        }
    }

    func cancelCodexSignIn() {
        isSigningInCodex = false
        activeCodexLoginProcess?.terminate()
        activeCodexLoginProcess = nil
        authStatusMessage = nil
    }

    // MARK: - Refresh Orchestration

    func refresh() {
        guard !isLoading else { return }
        isLoading = true
        lastError = nil

        let previousGroups = snapshot?.groups ?? []

        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self else { return }

            async let agyResult = Self.fetchAGYFromCLI()
            async let codexResult = Self.fetchCodexFromCLI()

            let (agy, codex) = await (agyResult, codexResult)

            await MainActor.run {
                self.isLoading = false

                var mergedGroups: [QuotaGroup] = []
                var runtimeErrors: [String] = []
                var fallbackSummary: String?

                switch agy {
                case .success(let (groups, summary)):
                    self.isAGYMissing = false
                    self.needsAGYLogin = false
                    self.installMessage = nil
                    mergedGroups.append(contentsOf: groups)
                    fallbackSummary = summary
                case .failure(.cliNotFound):
                    self.isAGYMissing = true
                    self.needsAGYLogin = false
                case .failure(.authRequired):
                    self.isAGYMissing = false
                    self.needsAGYLogin = true
                    mergedGroups.append(contentsOf: previousGroups.filter { $0.resolvedProvider == .antigravity })
                case .failure(let err):
                    self.isAGYMissing = false
                    self.needsAGYLogin = false
                    runtimeErrors.append("Antigravity: \(err.localizedDescription)")
                    mergedGroups.append(contentsOf: previousGroups.filter { $0.resolvedProvider == .antigravity })
                }

                switch codex {
                case .success(let groups):
                    self.isCodexMissing = false
                    self.needsCodexLogin = false
                    mergedGroups.append(contentsOf: groups)
                case .failure(.cliNotFound):
                    self.isCodexMissing = true
                    self.needsCodexLogin = false
                case .failure(.authRequired):
                    self.isCodexMissing = false
                    self.needsCodexLogin = true
                    mergedGroups.append(contentsOf: previousGroups.filter { $0.resolvedProvider == .codex })
                case .failure(let err):
                    self.isCodexMissing = false
                    self.needsCodexLogin = false
                    runtimeErrors.append("Codex: \(err.localizedDescription)")
                    mergedGroups.append(contentsOf: previousGroups.filter { $0.resolvedProvider == .codex })
                }

                let combinedError = runtimeErrors.isEmpty ? nil : runtimeErrors.joined(separator: "\n")
                self.lastError = combinedError

                if !mergedGroups.isEmpty || fallbackSummary != nil {
                    let newSnapshot = QuotaSnapshot(
                        updatedAt: Date(),
                        groups: mergedGroups,
                        summaryText: mergedGroups.isEmpty ? fallbackSummary : nil,
                        errorMessage: combinedError
                    )
                    self.snapshot = newSnapshot
                    QuotaStore.saveSnapshot(newSnapshot)
                    WidgetCenter.shared.reloadAllTimelines()
                } else {
                    let emptyMsg: String
                    if let combinedError {
                        emptyMsg = combinedError
                    } else if self.needsAGYLogin || self.needsCodexLogin {
                        emptyMsg = "请点击顶部菜单栏 QuotaPulse 完成浏览器登录"
                    } else if self.isAGYMissing && self.isCodexMissing {
                        emptyMsg = "请点击顶部菜单栏 QuotaPulse 一键完成初始化"
                    } else {
                        emptyMsg = "暂无可用额度数据"
                    }
                    let errorSnapshot = QuotaSnapshot(
                        updatedAt: Date(),
                        groups: [],
                        summaryText: nil,
                        errorMessage: emptyMsg
                    )
                    self.snapshot = errorSnapshot
                    QuotaStore.saveSnapshot(errorSnapshot)
                    WidgetCenter.shared.reloadAllTimelines()
                }
            }
        }
    }

    // MARK: - Menu Bar Formatting

    var menuBarTitle: String? {
        if preferences.menuBarMode == .iconOnly {
            return nil
        }

        guard let snapshot, !snapshot.groups.isEmpty else {
            return isLoading ? "QuotaPulse …" : "QuotaPulse"
        }

        let useWeekly = preferences.preferWeeklyInMenuBar
        func bucket(for group: QuotaGroup) -> QuotaBucket? {
            useWeekly ? (group.weeklyBucket ?? group.primaryBucket) : (group.fiveHourBucket ?? group.primaryBucket)
        }

        switch preferences.menuBarMode {
        case .iconOnly:
            return nil

        case .full:
            let parts = snapshot.groups.prefix(3).compactMap { group -> String? in
                guard let b = bucket(for: group) else { return nil }
                return "\(group.tinyName) \(b.percentInt)%"
            }
            return parts.isEmpty ? "QuotaPulse" : parts.joined(separator: " · ")

        case .providers:
            var parts: [String] = []
            let agyMin = snapshot.groups
                .filter { $0.resolvedProvider == .antigravity }
                .compactMap { bucket(for: $0)?.percentInt }
                .min()
            if let agyMin {
                parts.append("AGY \(agyMin)%")
            }
            if let codex = snapshot.groups.first(where: { $0.resolvedProvider == .codex }),
               let b = bucket(for: codex) {
                parts.append("Codex \(b.percentInt)%")
            }
            return parts.isEmpty ? "QuotaPulse" : parts.joined(separator: " · ")

        case .gemini:
            if let g = snapshot.groups.first(where: { $0.name.lowercased().contains("gemini") }),
               let b = bucket(for: g) {
                return "Gemini \(b.percentInt)%"
            }
            return "Gemini --"

        case .claude:
            if let c = snapshot.groups.first(where: { $0.name.lowercased().contains("claude") }),
               let b = bucket(for: c) {
                return "Claude \(b.percentInt)%"
            }
            return "Claude --"

        case .codex:
            if let c = snapshot.groups.first(where: { $0.resolvedProvider == .codex }),
               let b = bucket(for: c) {
                return "Codex \(b.percentInt)%"
            }
            return "Codex --"
        }
    }

    // MARK: - Error Type

    enum FetchError: LocalizedError {
        case cliNotFound(String)
        case authRequired
        case executionFailed(String)
        case invalidJSON(String)

        var errorDescription: String? {
            switch self {
            case .cliNotFound(let hint):
                return hint
            case .authRequired:
                return "需要重新登录授权"
            case .executionFailed(let msg):
                return msg.isEmpty ? "查询失败" : msg
            case .invalidJSON(let msg):
                return "解析额度数据失败：\(msg)"
            }
        }
    }

    // MARK: - Browser Login Runner

    nonisolated private static func runBrowserLoginProcess(
        process: Process,
        outPipe: Pipe,
        errPipe: Pipe,
        timeoutSeconds: Double
    ) -> Result<Void, FetchError> {
        do {
            try process.run()
        } catch {
            return .failure(.executionFailed(error.localizedDescription))
        }

        let group = DispatchGroup()
        var stdoutData = Data()
        var stderrData = Data()

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            stdoutData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        if group.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            process.terminate()
            return .failure(.executionFailed("登录超时，请重试"))
        }

        process.waitUntilExit()
        if process.terminationStatus == 0 {
            return .success(())
        }

        let errStr = String(data: stderrData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let outStr = String(data: stdoutData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let detail = !errStr.isEmpty ? errStr : (!outStr.isEmpty ? outStr : "退出码 \(process.terminationStatus)")
        return .failure(.executionFailed(detail))
    }

    // MARK: - One-Click Official agy CLI Installer

    nonisolated private static func runAGYInstaller() async -> Result<Void, FetchError> {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-c", agyInstallCommand]
            process.environment = buildCLIEnvironment()

            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe

            do {
                try process.run()
            } catch {
                return .failure(.executionFailed(error.localizedDescription))
            }

            let group = DispatchGroup()
            var stderrData = Data()
            var stdoutData = Data()

            group.enter()
            DispatchQueue.global(qos: .utility).async {
                stdoutData = outPipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                stderrData = errPipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }

            if group.wait(timeout: .now() + 120) == .timedOut {
                process.terminate()
                return .failure(.executionFailed("下载安装超时，请检查网络后重试"))
            }

            process.waitUntilExit()
            if process.terminationStatus == 0 && resolveAGYBinary() != nil {
                return .success(())
            }
            let err = String(data: stderrData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let out = String(data: stdoutData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let msg = !err.isEmpty ? err : (!out.isEmpty ? out : "安装失败（退出码 \(process.terminationStatus)）")
            return .failure(.executionFailed(msg))
        }.value
    }

    // MARK: - Smart Binary Discovery (Static + nvm/volta/pnpm + Login Shell Fallback)

    nonisolated private static func resolveViaLoginShell(command: String) -> String? {
        for shell in ["/bin/zsh", "/bin/bash"] where FileManager.default.isExecutableFile(atPath: shell) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: shell)
            process.arguments = ["-lc", "command -v \(command)"]
            process.environment = buildCLIEnvironment()

            let outPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = Pipe()

            do {
                try process.run()
            } catch {
                continue
            }

            let sema = DispatchSemaphore(value: 0)
            var outData = Data()
            DispatchQueue.global(qos: .utility).async {
                outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                sema.signal()
            }

            if sema.wait(timeout: .now() + 4) == .timedOut {
                process.terminate()
                continue
            }
            process.waitUntilExit()

            if process.terminationStatus == 0,
               let raw = String(data: outData, encoding: .utf8) {
                let candidate = raw
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .last(where: { $0.hasPrefix("/") })
                if let candidate, FileManager.default.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    nonisolated private static func findInNVM(binaryName: String) -> String? {
        let home = QuotaStore.realUserHomeDirectory().path
        let nvmVersionsDir = URL(fileURLWithPath: "\(home)/.nvm/versions/node", isDirectory: true)
        guard let versions = try? FileManager.default.contentsOfDirectory(
            at: nvmVersionsDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        for dir in versions.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
            let candidate = dir.appendingPathComponent("bin/\(binaryName)").path
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    // MARK: - Antigravity CLI Execution

    nonisolated private static func resolveAGYBinary() -> String? {
        let home = QuotaStore.realUserHomeDirectory().path
        let candidates = [
            "\(home)/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            "\(home)/.bun/bin/agy"
        ]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return found
        }
        return resolveViaLoginShell(command: "agy")
    }

    nonisolated private static func fetchAGYFromCLI() async -> Result<([QuotaGroup], String?), FetchError> {
        await Task.detached(priority: .userInitiated) {
            runAGYCLISync()
        }.value
    }

    nonisolated private static func runAGYCLISync() -> Result<([QuotaGroup], String?), FetchError> {
        guard let binaryPath = resolveAGYBinary() else {
            return .failure(.cliNotFound("未检测到官方 agy 组件"))
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = ["usage", "--json"]
        process.environment = buildCLIEnvironment()

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            return .failure(.executionFailed(error.localizedDescription))
        }

        let group = DispatchGroup()
        var stdoutData = Data()
        var stderrData = Data()

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            stdoutData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        let waitResult = group.wait(timeout: .now() + 25)
        if waitResult == .timedOut {
            process.terminate()
            return .failure(.executionFailed("查询超时（25s），请检查网络"))
        }

        process.waitUntilExit()

        let stdoutStr = String(data: stdoutData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stderrStr = String(data: stderrData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        guard process.terminationStatus == 0 else {
            let errMsg = !stderrStr.isEmpty ? stderrStr : stdoutStr
            let lower = errMsg.lowercased()
            if lower.contains("sign in") || lower.contains("not authenticated") || lower.contains("unauthenticated") || lower.contains("login") {
                return .failure(.authRequired)
            }
            return .failure(.executionFailed(errMsg))
        }

        let jsonCandidate: Data
        if let firstBrace = stdoutStr.firstIndex(of: "{"),
           let lastBrace = stdoutStr.lastIndex(of: "}") {
            jsonCandidate = Data(String(stdoutStr[firstBrace...lastBrace]).utf8)
        } else {
            jsonCandidate = stdoutData
        }

        do {
            let decoded = try JSONDecoder().decode(AGYUsageCLIResponse.self, from: jsonCandidate)
            let rawGroups = decoded.command?.data?.groups ?? []
            let sortedGroups = rawGroups.map { g -> QuotaGroup in
                let sortedBuckets = sortBuckets(g.buckets)
                return QuotaGroup(
                    name: g.name,
                    description: g.description,
                    buckets: sortedBuckets,
                    provider: .antigravity
                )
            }

            let summaryText = decoded.response?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .success((sortedGroups, sortedGroups.isEmpty ? summaryText : nil))
        } catch {
            return .failure(.invalidJSON(error.localizedDescription))
        }
    }

    // MARK: - Codex App-Server JSON-RPC Execution

    nonisolated private static func resolveCodexBinary() -> String? {
        let home = QuotaStore.realUserHomeDirectory().path
        let candidates = [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "\(home)/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            "\(home)/Applications/Codex.app/Contents/Resources/codex",
            "\(home)/.local/bin/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "\(home)/.bun/bin/codex",
            "\(home)/.volta/bin/codex",
            "\(home)/.local/share/pnpm/codex",
            "\(home)/.npm-global/bin/codex"
        ]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return found
        }
        if let nvmFound = findInNVM(binaryName: "codex") {
            return nvmFound
        }
        return resolveViaLoginShell(command: "codex")
    }

    nonisolated private static func fetchCodexFromCLI() async -> Result<[QuotaGroup], FetchError> {
        await Task.detached(priority: .userInitiated) {
            runCodexRPCSync()
        }.value
    }

    nonisolated private static func runCodexRPCSync() -> Result<[QuotaGroup], FetchError> {
        guard let binaryPath = resolveCodexBinary() else {
            return .failure(.cliNotFound("未检测到 Codex CLI"))
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = ["app-server", "--stdio"]
        process.environment = buildCLIEnvironment()

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            return .failure(.executionFailed(error.localizedDescription))
        }

        defer {
            try? inPipe.fileHandleForWriting.close()
            if process.isRunning {
                process.terminate()
            }
        }

        DispatchQueue.global(qos: .utility).async {
            _ = errPipe.fileHandleForReading.readDataToEndOfFile()
        }

        func writeJSONLine(_ dict: [String: Any]) -> Bool {
            guard let data = try? JSONSerialization.data(withJSONObject: dict),
                  var line = String(data: data, encoding: .utf8) else {
                return false
            }
            line.append("\n")
            guard let lineData = line.data(using: .utf8) else { return false }
            do {
                try inPipe.fileHandleForWriting.write(contentsOf: lineData)
                return true
            } catch {
                return false
            }
        }

        let initReq: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": [
                "clientInfo": [
                    "name": "quotapulse",
                    "title": "QuotaPulse",
                    "version": "1.1.2"
                ],
                "capabilities": [
                    "experimentalApi": false
                ]
            ]
        ]

        guard writeJSONLine(initReq) else {
            return .failure(.executionFailed("无法连接到 Codex 服务"))
        }

        let sema = DispatchSemaphore(value: 0)
        var rpcResult: Result<[QuotaGroup], FetchError> = .failure(.executionFailed("未收到 Codex 响应"))

        DispatchQueue.global(qos: .userInitiated).async {
            defer { sema.signal() }
            let handle = outPipe.fileHandleForReading
            var buffer = Data()
            var sentRateLimitReq = false

            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)

                while let newlineRange = buffer.range(of: Data([0x0A])) {
                    let lineData = buffer.subdata(in: 0..<newlineRange.lowerBound)
                    buffer.removeSubrange(0...newlineRange.lowerBound)

                    guard !lineData.isEmpty,
                          let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                        continue
                    }

                    if let id = obj["id"] as? Int {
                        if id == 1 && !sentRateLimitReq {
                            sentRateLimitReq = true
                            _ = writeJSONLine([
                                "jsonrpc": "2.0",
                                "method": "initialized",
                                "params": [String: Any]()
                            ])
                            _ = writeJSONLine([
                                "jsonrpc": "2.0",
                                "id": 2,
                                "method": "account/rateLimits/read",
                                "params": [String: Any]()
                            ])
                        } else if id == 2 {
                            rpcResult = parseCodexRPCResponse(lineData)
                            return
                        }
                    }
                }
            }
        }

        if sema.wait(timeout: .now() + 20) == .timedOut {
            return .failure(.executionFailed("Codex 查询超时（20s）"))
        }

        return rpcResult
    }

    nonisolated private static func parseCodexRPCResponse(_ data: Data) -> Result<[QuotaGroup], FetchError> {
        do {
            let decoded = try JSONDecoder().decode(CodexRateLimitsRPCResponse.self, from: data)
            if let rpcErr = decoded.error {
                let msg = rpcErr.message ?? "Codex RPC 错误 (\(rpcErr.code ?? -1))"
                let lower = msg.lowercased()
                if lower.contains("login") || lower.contains("sign in") || lower.contains("unauthorized") || lower.contains("unauthenticated") || lower.contains("401") {
                    return .failure(.authRequired)
                }
                return .failure(.executionFailed(msg))
            }
            guard let result = decoded.result else {
                return .failure(.executionFailed("Codex 返回结果为空"))
            }

            var entries: [(String, CodexRateLimitEntry)] = []
            if let byId = result.rateLimitsByLimitId, !byId.isEmpty {
                let sortedKeys = byId.keys.sorted { lhs, rhs in
                    if lhs == "codex" { return true }
                    if rhs == "codex" { return false }
                    return lhs < rhs
                }
                for key in sortedKeys {
                    if let entry = byId[key] {
                        entries.append((key, entry))
                    }
                }
            } else if let primaryEntry = result.rateLimits {
                entries.append((primaryEntry.limitId ?? "codex", primaryEntry))
            }

            var groups: [QuotaGroup] = []
            for (limitKey, entry) in entries {
                var buckets: [QuotaBucket] = []

                if let w = entry.primary, let bucket = makeCodexBucket(idPrefix: "\(limitKey)-primary", window: w) {
                    buckets.append(bucket)
                }
                if let w = entry.secondary, let bucket = makeCodexBucket(idPrefix: "\(limitKey)-secondary", window: w) {
                    buckets.append(bucket)
                }

                guard !buckets.isEmpty else { continue }

                let groupName: String
                if limitKey.lowercased() == "codex" {
                    groupName = "Codex"
                } else if let display = entry.limitName, !display.isEmpty {
                    groupName = "Codex · \(display)"
                } else {
                    groupName = "Codex (\(limitKey))"
                }

                var summaryParts: [String] = []
                if let plan = entry.planType, !plan.isEmpty {
                    summaryParts.append("Plan: \(plan)")
                }
                if let credits = entry.credits {
                    if credits.unlimited == true {
                        summaryParts.append("Credits: Unlimited")
                    } else if credits.hasCredits == true, let bal = credits.balance {
                        summaryParts.append("Credits: \(bal)")
                    }
                }
                let description = summaryParts.isEmpty ? "OpenAI Codex" : "OpenAI Codex · \(summaryParts.joined(separator: " · "))"

                groups.append(QuotaGroup(
                    name: groupName,
                    description: description,
                    buckets: sortBuckets(buckets),
                    provider: .codex
                ))
            }

            if groups.isEmpty {
                return .failure(.executionFailed("Codex 未返回有效限额窗口"))
            }
            return .success(groups)
        } catch {
            return .failure(.invalidJSON(error.localizedDescription))
        }
    }

    nonisolated private static func makeCodexBucket(idPrefix: String, window: CodexRateLimitWindow) -> QuotaBucket? {
        guard let used = window.usedPercent else { return nil }
        let remaining = max(0.0, min(1.0, (100.0 - used) / 100.0))
        let mins = window.windowDurationMins ?? 0

        let windowKey: String
        let bucketName: String
        if mins > 0 && mins <= 360 {
            windowKey = "5h"
            bucketName = mins == 300 ? "5 小时限额" : "\(mins / 60) 小时限额"
        } else if mins >= 9000 {
            windowKey = "weekly"
            bucketName = "每周限额"
        } else if mins > 0 {
            let hours = max(1, mins / 60)
            windowKey = "\(hours)h"
            bucketName = "\(hours) 小时限额"
        } else {
            windowKey = "other"
            bucketName = "当前限额"
        }

        let resetTimeStr: String?
        if let resetsAt = window.resetsAt, resetsAt > 0 {
            resetTimeStr = QuotaDateParser.formatISO8601(Date(timeIntervalSince1970: resetsAt))
        } else {
            resetTimeStr = nil
        }

        return QuotaBucket(
            id: idPrefix,
            name: bucketName,
            description: "已用 \(Int(used.rounded()))%",
            window: windowKey,
            remainingFraction: remaining,
            resetTimeString: resetTimeStr
        )
    }

    // MARK: - Shared CLI Utilities

    nonisolated private static func buildCLIEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = QuotaStore.realUserHomeDirectory().path
        env["HOME"] = home
        let existingPath = env["PATH"] ?? "/usr/bin:/bin"
        env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:\(home)/.bun/bin:\(home)/.volta/bin:\(home)/.local/share/pnpm:\(existingPath)"
        return env
    }

    nonisolated private static func sortBuckets(_ buckets: [QuotaBucket]) -> [QuotaBucket] {
        buckets.sorted { lhs, rhs in
            let rank: (QuotaWindowKind) -> Int = { kind in
                switch kind {
                case .fiveHour: return 0
                case .weekly: return 1
                case .other: return 2
                }
            }
            return rank(lhs.windowKind) < rank(rhs.windowKind)
        }
    }
}
