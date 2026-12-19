import Foundation
import SwiftUI

// MARK: - Provider

enum QuotaProvider: String, Codable, Hashable {
    case antigravity = "antigravity"
    case codex = "codex"

    var displayName: String {
        switch self {
        case .antigravity: return "Antigravity"
        case .codex: return "OpenAI"
        }
    }
}

// MARK: - Antigravity CLI JSON Response Models

struct AGYUsageCLIResponse: Codable {
    let status: String?
    let response: String?
    let command: AGYUsageCommand?
}

struct AGYUsageCommand: Codable {
    let name: String?
    let data: AGYUsageData?
}

struct AGYUsageData: Codable {
    let description: String?
    let groups: [QuotaGroup]?
}

// MARK: - Codex App-Server JSON-RPC Response Models

struct CodexRateLimitsRPCResponse: Codable {
    let id: Int?
    let result: CodexRateLimitsResult?
    let error: CodexRPCError?
}

struct CodexRPCError: Codable {
    let code: Int?
    let message: String?
}

struct CodexRateLimitsResult: Codable {
    let ordinaryUsageAllowed: Bool?
    let rateLimits: CodexRateLimitEntry?
    let rateLimitsByLimitId: [String: CodexRateLimitEntry]?
}

struct CodexRateLimitEntry: Codable {
    let limitId: String?
    let limitName: String?
    let normalModelSlug: String?
    let primary: CodexRateLimitWindow?
    let secondary: CodexRateLimitWindow?
    let credits: CodexCreditsInfo?
    let planType: String?
}

struct CodexRateLimitWindow: Codable {
    let usedPercent: Double?
    let windowDurationMins: Int?
    let resetsAt: Double?
}

struct CodexCreditsInfo: Codable {
    let hasCredits: Bool?
    let unlimited: Bool?
    let balance: String?
}

// MARK: - Unified Quota Models

struct QuotaGroup: Codable, Identifiable, Hashable {
    let name: String
    let description: String?
    let buckets: [QuotaBucket]
    let provider: QuotaProvider?

    init(name: String, description: String?, buckets: [QuotaBucket], provider: QuotaProvider? = nil) {
        self.name = name
        self.description = description
        self.buckets = buckets
        self.provider = provider
    }

    var id: String { "\(resolvedProvider.rawValue)::\(name)" }

    var resolvedProvider: QuotaProvider {
        if let provider { return provider }
        if name.lowercased().contains("codex") {
            return .codex
        }
        return .antigravity
    }

    var shortName: String {
        let lower = name.lowercased()
        if lower.contains("gemini") {
            return "Gemini"
        } else if lower.contains("claude") {
            return "Claude / GPT"
        } else if lower == "codex" {
            return "Codex"
        }
        return name
    }

    var tinyName: String {
        let lower = name.lowercased()
        if lower.contains("gemini") {
            return "Gemini"
        } else if lower.contains("claude") {
            return "Claude"
        } else if lower == "codex" {
            return "Codex"
        }
        return name
    }

    var compactTag: String {
        let lower = name.lowercased()
        if lower.contains("gemini") {
            return "G"
        } else if lower.contains("claude") {
            return "C"
        } else if lower.contains("codex") {
            return "Cx"
        }
        return String(name.prefix(2))
    }

    var modelSummary: String? {
        guard let description else { return nil }
        if let range = description.range(of: ":") {
            return description[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return description
    }

    var fiveHourBucket: QuotaBucket? {
        buckets.first { $0.windowKind == .fiveHour }
    }

    var weeklyBucket: QuotaBucket? {
        buckets.first { $0.windowKind == .weekly }
    }

    var primaryBucket: QuotaBucket? {
        fiveHourBucket ?? weeklyBucket ?? buckets.first
    }
}

enum QuotaWindowKind: String, Codable, Hashable {
    case fiveHour = "5h"
    case weekly = "weekly"
    case other = "other"

    var shortLabel: String {
        switch self {
        case .fiveHour: return "5h"
        case .weekly: return "周"
        case .other: return "额度"
        }
    }

    var displayLabel: String {
        switch self {
        case .fiveHour: return "5 小时限额"
        case .weekly: return "每周限额"
        case .other: return "当前限额"
        }
    }
}

struct QuotaBucket: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let description: String?
    let window: String?
    let remainingFraction: Double
    let resetTimeString: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case description
        case window
        case remainingFraction = "remaining_fraction"
        case resetTimeString = "reset_time"
    }

    var windowKind: QuotaWindowKind {
        let w = (window ?? "").lowercased()
        let n = name.lowercased()
        if w.contains("5h") || n.contains("five hour") || n.contains("5-hour") || n.contains("5 小时") {
            return .fiveHour
        } else if w.contains("week") || n.contains("weekly") || n.contains("每周") {
            return .weekly
        }
        return .other
    }

    var customShortLabel: String {
        if windowKind != .other {
            return windowKind.shortLabel
        }
        if let window, !window.isEmpty {
            return window
        }
        return windowKind.shortLabel
    }

    var customDisplayLabel: String {
        if windowKind != .other {
            return windowKind.displayLabel
        }
        return name.isEmpty ? windowKind.displayLabel : name
    }

    var clampedFraction: Double {
        min(max(remainingFraction, 0.0), 1.0)
    }

    var percentInt: Int {
        Int((clampedFraction * 100.0).rounded())
    }

    var usedPercentInt: Int {
        max(0, min(100, 100 - percentInt))
    }

    var resetDate: Date? {
        guard let resetTimeString, !resetTimeString.isEmpty else { return nil }
        return QuotaDateParser.parseISO8601(resetTimeString)
    }

    func formattedCountdown(now: Date = Date()) -> String {
        guard let resetDate else { return "—" }
        let interval = resetDate.timeIntervalSince(now)
        if interval <= 60 {
            return "即将重置"
        }
        let totalMinutes = Int(interval / 60)
        let days = totalMinutes / (60 * 24)
        let hours = (totalMinutes % (60 * 24)) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            return "\(days)天\(hours)时"
        } else if hours > 0 {
            return "\(hours)时\(minutes)分"
        } else {
            return "\(minutes)分钟"
        }
    }

    func compactCountdown(now: Date = Date()) -> String {
        guard let resetDate else { return "—" }
        let interval = resetDate.timeIntervalSince(now)
        if interval <= 60 {
            return "即将"
        }
        let totalMinutes = Int(interval / 60)
        let days = totalMinutes / (60 * 24)
        let hours = (totalMinutes % (60 * 24)) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            return "\(days)d\(hours)h"
        } else if hours > 0 {
            return "\(hours)h\(minutes)m"
        } else {
            return "\(minutes)m"
        }
    }

    func formattedResetClock(now: Date = Date()) -> String? {
        guard let resetDate else { return nil }
        let cal = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        if cal.isDateInToday(resetDate) {
            formatter.dateFormat = "今日 HH:mm"
        } else if cal.isDateInTomorrow(resetDate) {
            formatter.dateFormat = "明日 HH:mm"
        } else {
            formatter.dateFormat = "M/d HH:mm"
        }
        return formatter.string(from: resetDate)
    }
}

// MARK: - Persisted Snapshot

struct QuotaSnapshot: Codable, Equatable {
    let updatedAt: Date
    let groups: [QuotaGroup]
    let summaryText: String?
    let errorMessage: String?

    var isEmpty: Bool {
        groups.isEmpty
    }

    var lowestPrimaryFraction: Double? {
        let values = groups.compactMap { $0.primaryBucket?.clampedFraction }
        return values.min()
    }

    func formattedUpdatedAt(now: Date = Date()) -> String {
        let interval = now.timeIntervalSince(updatedAt)
        if interval < 60 {
            return "刚刚更新"
        } else if interval < 3600 {
            return "\(Int(interval / 60)) 分钟前"
        } else {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm"
            return "\(formatter.string(from: updatedAt)) 更新"
        }
    }

    func shortUpdatedClock() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: updatedAt)
    }

    static var placeholder: QuotaSnapshot {
        let now = Date()
        let iso = ISO8601DateFormatter()
        let reset5h = iso.string(from: now.addingTimeInterval(4 * 3600 + 30 * 60))
        let reset3d = iso.string(from: now.addingTimeInterval(3 * 86400 + 14 * 3600))
        let reset7d = iso.string(from: now.addingTimeInterval(5 * 86400 + 20 * 3600))
        return QuotaSnapshot(
            updatedAt: now,
            groups: [
                QuotaGroup(
                    name: "Gemini Models",
                    description: "Models within this group: Gemini Neon, Gemini Carbon, Gemini Hydrogen",
                    buckets: [
                        QuotaBucket(
                            id: "gemini-5h",
                            name: "Five Hour Limit Remaining",
                            description: nil,
                            window: "5h",
                            remainingFraction: 0.91,
                            resetTimeString: reset5h
                        ),
                        QuotaBucket(
                            id: "gemini-weekly",
                            name: "Weekly Limit Remaining",
                            description: nil,
                            window: "weekly",
                            remainingFraction: 0.94,
                            resetTimeString: reset7d
                        )
                    ],
                    provider: .antigravity
                ),
                QuotaGroup(
                    name: "Claude and GPT models",
                    description: "Models within this group: Claude Opus, Claude Sonnet",
                    buckets: [
                        QuotaBucket(
                            id: "3p-5h",
                            name: "Five Hour Limit Remaining",
                            description: nil,
                            window: "5h",
                            remainingFraction: 0.92,
                            resetTimeString: reset5h
                        ),
                        QuotaBucket(
                            id: "3p-weekly",
                            name: "Weekly Limit Remaining",
                            description: nil,
                            window: "weekly",
                            remainingFraction: 0.96,
                            resetTimeString: reset7d
                        )
                    ],
                    provider: .antigravity
                ),
                QuotaGroup(
                    name: "Codex",
                    description: "OpenAI Codex · prolite",
                    buckets: [
                        QuotaBucket(
                            id: "codex-weekly",
                            name: "Weekly Limit Remaining",
                            description: nil,
                            window: "weekly",
                            remainingFraction: 0.06,
                            resetTimeString: reset3d
                        )
                    ],
                    provider: .codex
                )
            ],
            summaryText: nil,
            errorMessage: nil
        )
    }
}

// MARK: - User Preferences

enum MenuBarDisplayMode: String, Codable, CaseIterable, Identifiable {
    case full = "full"
    case providers = "providers"
    case iconOnly = "iconOnly"
    case gemini = "gemini"
    case claude = "claude"
    case codex = "codex"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .full: return "完整名称 (Gemini·Claude·Codex)"
        case .providers: return "双平台 (AGY · Codex)"
        case .iconOnly: return "仅显示图标"
        case .gemini: return "仅 Gemini"
        case .claude: return "仅 Claude"
        case .codex: return "仅 Codex"
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? "full"
        switch raw {
        case "both", "all":
            self = .full
        case "antigravity", "lowest":
            self = .providers
        default:
            self = MenuBarDisplayMode(rawValue: raw) ?? .full
        }
    }
}

struct QuotaPreferences: Codable, Equatable {
    var refreshIntervalMinutes: Int = 5
    var menuBarMode: MenuBarDisplayMode = .full
    var preferWeeklyInMenuBar: Bool = false
}

// MARK: - Helpers

enum QuotaDateParser {
    private static let isoWithFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parseISO8601(_ str: String) -> Date? {
        isoWithFrac.date(from: str) ?? isoPlain.date(from: str)
    }

    static func formatISO8601(_ date: Date) -> String {
        isoPlain.string(from: date)
    }
}

enum QuotaColor {
    static func forFraction(_ fraction: Double) -> Color {
        if fraction >= 0.50 {
            return Color(red: 0.16, green: 0.74, blue: 0.48)
        } else if fraction >= 0.20 {
            return Color(red: 0.95, green: 0.62, blue: 0.16)
        } else {
            return Color(red: 0.92, green: 0.28, blue: 0.28)
        }
    }

    static func accentForGroup(_ group: QuotaGroup) -> Color {
        let lower = group.name.lowercased()
        if lower.contains("gemini") {
            return Color(red: 0.26, green: 0.52, blue: 0.96)
        } else if lower.contains("claude") {
            return Color(red: 0.85, green: 0.47, blue: 0.34)
        } else if group.resolvedProvider == .codex {
            return Color(red: 0.06, green: 0.64, blue: 0.50)
        }
        return Color.accentColor
    }
}
