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
    @Published var preferences: QuotaPreferences {
        didSet {
            QuotaStore.savePreferences(preferences)
            restartTimer()
        }
    }
    @Published var launchAtLogin: Bool = false

    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var refreshTask: Task<Void, Never>?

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

        restartTimer()
        refresh()
    }

    deinit {
        timer?.invalidate()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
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
                var errors: [String] = []
                var fallbackSummary: String?

                switch agy {
                case .success(let (groups, summary)):
                    mergedGroups.append(contentsOf: groups)
                    fallbackSummary = summary
                case .failure(let err):
                    errors.append("Antigravity: \(err.localizedDescription)")
                    mergedGroups.append(contentsOf: previousGroups.filter { $0.resolvedProvider == .antigravity })
                }

                switch codex {
                case .success(let groups):
                    mergedGroups.append(contentsOf: groups)
                case .failure(let err):
                    errors.append("Codex: \(err.localizedDescription)")
                    mergedGroups.append(contentsOf: previousGroups.filter { $0.resolvedProvider == .codex })
                }

                let combinedError = errors.isEmpty ? nil : errors.joined(separator: "\n")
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
                } else if self.snapshot == nil {
                    let errorSnapshot = QuotaSnapshot(
                        updatedAt: Date(),
                        groups: [],
                        summaryText: nil,
                        errorMessage: combinedError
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
        case executionFailed(String)
        case invalidJSON(String)

        var errorDescription: String? {
            switch self {
            case .cliNotFound(let hint):
                return hint
            case .executionFailed(let msg):
                return msg.isEmpty ? "CLI 执行失败" : msg
            case .invalidJSON(let msg):
                return "解析额度 JSON 失败：\(msg)"
            }
        }
    }

    // MARK: - Antigravity CLI Execution

    nonisolated private static func resolveAGYBinary() -> String? {
        let home = QuotaStore.realUserHomeDirectory().path
        let candidates = [
            "\(home)/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    nonisolated private static func fetchAGYFromCLI() async -> Result<([QuotaGroup], String?), FetchError> {
        await Task.detached(priority: .userInitiated) {
            runAGYCLISync()
        }.value
    }

    nonisolated private static func runAGYCLISync() -> Result<([QuotaGroup], String?), FetchError> {
        guard let binaryPath = resolveAGYBinary() else {
            return .failure(.cliNotFound("未找到 agy CLI（请检查 ~/.local/bin/agy）"))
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
            if errMsg.lowercased().contains("sign in") {
                return .failure(.executionFailed("请先在终端运行 agy 登录账号"))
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
            "\(home)/.local/bin/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "\(home)/.bun/bin/codex"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    nonisolated private static func fetchCodexFromCLI() async -> Result<[QuotaGroup], FetchError> {
        await Task.detached(priority: .userInitiated) {
            runCodexRPCSync()
        }.value
    }

    nonisolated private static func runCodexRPCSync() -> Result<[QuotaGroup], FetchError> {
        guard let binaryPath = resolveCodexBinary() else {
            return .failure(.cliNotFound("未找到 codex CLI（请安装 ChatGPT App 或 Codex CLI）"))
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

        // Drain stderr asynchronously so pipe buffer never blocks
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
                    "version": "1.1.0"
                ],
                "capabilities": [
                    "experimentalApi": false
                ]
            ]
        ]

        guard writeJSONLine(initReq) else {
            return .failure(.executionFailed("无法向 codex app-server 发送初始化请求"))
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
                return .failure(.executionFailed(rpcErr.message ?? "Codex RPC 错误 (\(rpcErr.code ?? -1))"))
            }
            guard let result = decoded.result else {
                return .failure(.executionFailed("Codex 返回结果为空"))
            }

            var entries: [(String, CodexRateLimitEntry)] = []
            if let byId = result.rateLimitsByLimitId, !byId.isEmpty {
                // Ensure main "codex" entry comes first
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
        env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:\(home)/.bun/bin:\(existingPath)"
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
