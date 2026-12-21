import AppIntents
import AppKit
import SwiftUI
import WidgetKit

// MARK: - Interactive Refresh Intent

struct RefreshQuotaIntent: AppIntent {
    static var title: LocalizedStringResource = "刷新 QuotaPulse 额度"
    static var description = IntentDescription("立即同步最新的 Antigravity 与 Codex 额度数据。")

    func perform() async throws -> some IntentResult {
        let beforeDate = QuotaStore.snapshotModificationDate()

        if let url = URL(string: "quotapulse://refresh") {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.addsToRecentItems = false
            _ = try? await NSWorkspace.shared.open(url, configuration: config)
        }

        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name("com.raymondlin.QuotaPulse.refreshRequested"),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )

        for _ in 0..<15 {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if let afterDate = QuotaStore.snapshotModificationDate(),
               beforeDate == nil || afterDate > beforeDate! {
                break
            }
        }

        return .result()
    }
}

// MARK: - Timeline Entry & Provider

struct QuotaEntry: TimelineEntry {
    let date: Date
    let snapshot: QuotaSnapshot
    let isPlaceholder: Bool
}

struct QuotaTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> QuotaEntry {
        QuotaEntry(date: Date(), snapshot: .placeholder, isPlaceholder: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (QuotaEntry) -> Void) {
        let snapshot = QuotaStore.loadSnapshot() ?? .placeholder
        completion(QuotaEntry(date: Date(), snapshot: snapshot, isPlaceholder: context.isPreview && QuotaStore.loadSnapshot() == nil))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<QuotaEntry>) -> Void) {
        let now = Date()
        let loaded = QuotaStore.loadSnapshot()
        let snapshot = loaded ?? QuotaSnapshot(
            updatedAt: now,
            groups: [],
            summaryText: nil,
            errorMessage: "请先启动顶部菜单栏的 QuotaPulse 以同步数据"
        )

        let entries: [QuotaEntry] = [0, 5, 10].map { offsetMinutes in
            QuotaEntry(
                date: now.addingTimeInterval(TimeInterval(offsetMinutes * 60)),
                snapshot: snapshot,
                isPlaceholder: false
            )
        }

        let nextRefresh = now.addingTimeInterval(15 * 60)
        completion(Timeline(entries: entries, policy: .after(nextRefresh)))
    }
}

// MARK: - Root Widget View

struct AntigravityQuotaWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: QuotaEntry

    var body: some View {
        Group {
            if entry.snapshot.groups.isEmpty {
                emptyWidgetView
            } else {
                switch family {
                case .systemSmall:
                    SmallQuotaView(entry: entry)
                case .systemLarge:
                    LargeQuotaView(entry: entry)
                default:
                    MediumQuotaView(entry: entry)
                }
            }
        }
        .widgetURL(URL(string: "quotapulse://refresh"))
        .containerBackground(for: .widget) {
            ZStack {
                Color(nsColor: .windowBackgroundColor).opacity(0.65)
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.08),
                        Color.clear
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
    }

    private var emptyWidgetView: some View {
        VStack(spacing: 8) {
            Image(systemName: "gauge.with.dots.needle.67percent")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("QuotaPulse")
                .font(.system(size: 13, weight: .semibold))
            Text(entry.snapshot.errorMessage ?? "点击下方按钮立即刷新")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
            WidgetRefreshButton(compact: false)
                .padding(.top, 2)
        }
        .padding(14)
    }
}

// MARK: - Small Widget (2x2)

private struct SmallQuotaView: View {
    let entry: QuotaEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "gauge.with.dots.needle.67percent")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .widgetAccentable()
                Text("QuotaPulse")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(entry.snapshot.shortUpdatedClock())
                    .font(.system(size: 9))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                WidgetRefreshButton(compact: true)
            }

            Spacer(minLength: 0)

            VStack(spacing: 7) {
                ForEach(entry.snapshot.groups.prefix(3)) { group in
                    smallGroupRow(group)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(12)
    }

    private func smallGroupRow(_ group: QuotaGroup) -> some View {
        let primary = group.fiveHourBucket ?? group.primaryBucket
        let fraction = primary?.clampedFraction ?? 0
        let color = QuotaColor.forFraction(fraction)

        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Circle()
                    .fill(QuotaColor.accentForGroup(group))
                    .frame(width: 6, height: 6)
                Text(group.tinyName)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                if let primary {
                    Text(primary.customShortLabel)
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 2)
                if let primary {
                    Text(primary.compactCountdown(now: entry.date))
                        .font(.system(size: 8.5))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                    Text("\(primary.percentInt)%")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(color)
                        .widgetAccentable()
                }
            }

            ProgressCapsule(fraction: fraction, color: color, height: 4.5)
        }
    }
}

// MARK: - Medium Widget (4x2)

private struct MediumQuotaView: View {
    let entry: QuotaEntry

    var body: some View {
        let visibleGroups = Array(entry.snapshot.groups.prefix(3))
        let isThreeColumn = visibleGroups.count >= 3

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "gauge.with.dots.needle.67percent")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .widgetAccentable()
                Text("QuotaPulse")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("\(entry.snapshot.shortUpdatedClock()) 更新")
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                WidgetRefreshButton(compact: false)
            }

            HStack(spacing: isThreeColumn ? 8 : 10) {
                ForEach(visibleGroups) { group in
                    mediumGroupColumn(group, compact: isThreeColumn)
                }
            }
        }
        .padding(13)
    }

    private func mediumGroupColumn(_ group: QuotaGroup, compact: Bool) -> some View {
        let primary = group.fiveHourBucket ?? group.primaryBucket
        let weekly = group.weeklyBucket
        let hasTwoDistinctBuckets = (primary != nil && weekly != nil && primary?.id != weekly?.id)
        let primaryFraction = primary?.clampedFraction ?? 0
        let primaryColor = QuotaColor.forFraction(primaryFraction)

        return VStack(alignment: .leading, spacing: compact ? 5 : 7) {
            HStack(alignment: .center, spacing: 4) {
                Circle()
                    .fill(QuotaColor.accentForGroup(group))
                    .frame(width: 6.5, height: 6.5)
                Text(compact ? group.tinyName : group.shortName)
                    .font(.system(size: compact ? 11.5 : 12, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 2)
                if let primary {
                    Text("\(primary.percentInt)%")
                        .font(.system(size: compact ? 14.5 : 16, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(primaryColor)
                        .widgetAccentable()
                }
            }

            Spacer(minLength: 0)

            VStack(spacing: compact ? 5.5 : 7) {
                if let primary {
                    compactBucketBar(
                        label: primary.customShortLabel,
                        bucket: primary,
                        now: entry.date,
                        compact: compact
                    )
                }
                if hasTwoDistinctBuckets, let weekly {
                    compactBucketBar(
                        label: weekly.customShortLabel,
                        bucket: weekly,
                        now: entry.date,
                        compact: compact
                    )
                } else if let primary {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("已用 \(primary.usedPercentInt)%")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        if let clock = primary.formattedResetClock(now: entry.date) {
                            Text("重置 \(clock)")
                                .font(.system(size: 9.5))
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.top, 1)
                }
            }
        }
        .padding(compact ? 8.5 : 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
        )
    }

    private func compactBucketBar(label: String, bucket: QuotaBucket, now: Date, compact: Bool) -> some View {
        let color = QuotaColor.forFraction(bucket.clampedFraction)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(label)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 2)
                Text(bucket.compactCountdown(now: now))
                    .font(.system(size: compact ? 8.5 : 9.5))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                if !compact {
                    Text("\(bucket.percentInt)%")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(color)
                }
            }
            ProgressCapsule(fraction: bucket.clampedFraction, color: color, height: compact ? 4.5 : 5)
        }
    }
}

// MARK: - Large Widget (4x4)

private struct LargeQuotaView: View {
    let entry: QuotaEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "gauge.with.dots.needle.67percent")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .widgetAccentable()
                Text("QuotaPulse")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("\(entry.snapshot.shortUpdatedClock()) 更新")
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                WidgetRefreshButton(compact: false)
            }

            VStack(spacing: 7) {
                ForEach(entry.snapshot.groups.prefix(3)) { group in
                    largeGroupCard(group)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(14)
    }

    private func largeGroupCard(_ group: QuotaGroup) -> some View {
        let accent = QuotaColor.accentForGroup(group)
        let badgeText: String = {
            if group.resolvedProvider == .codex, let plan = group.modelSummary, !plan.isEmpty {
                return "OpenAI · \(plan)"
            }
            return group.resolvedProvider.displayName
        }()

        return VStack(alignment: .leading, spacing: 5.5) {
            HStack(spacing: 6) {
                Circle()
                    .fill(accent)
                    .frame(width: 7, height: 7)
                Text(group.shortName)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(badgeText)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1)
                    .background(accent.opacity(0.12), in: Capsule())
                    .lineLimit(1)
                Spacer()
                if let primary = group.primaryBucket {
                    Text("\(primary.percentInt)%")
                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(QuotaColor.forFraction(primary.clampedFraction))
                        .widgetAccentable()
                }
            }

            VStack(spacing: 5.5) {
                ForEach(group.buckets) { bucket in
                    let color = QuotaColor.forFraction(bucket.clampedFraction)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Text(bucket.customDisplayLabel)
                                .font(.system(size: 10.5, weight: .medium))
                            if group.resolvedProvider == .codex {
                                Text("已用 \(bucket.usedPercentInt)%")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.tertiary)
                            }
                            Spacer(minLength: 2)
                            if let clock = bucket.formattedResetClock(now: entry.date) {
                                Text("\(bucket.formattedCountdown(now: entry.date))后 · \(clock)")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Text("\(bucket.percentInt)%")
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(color)
                                .frame(minWidth: 30, alignment: .trailing)
                        }
                        ProgressCapsule(fraction: bucket.clampedFraction, color: color, height: 5)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8.5)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
        )
    }
}

// MARK: - Reusable Refresh Button & Capsule Bar

private struct WidgetRefreshButton: View {
    let compact: Bool

    var body: some View {
        Button(intent: RefreshQuotaIntent()) {
            if compact {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 9.5, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .background(Color.primary.opacity(0.10), in: Circle())
                    .overlay(
                        Circle()
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                    )
            } else {
                HStack(spacing: 3.5) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("刷新")
                        .font(.system(size: 10, weight: .medium))
                }
                .padding(.horizontal, 7.5)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.10), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                )
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary.opacity(0.88))
    }
}

private struct ProgressCapsule: View {
    let fraction: Double
    let color: Color
    let height: CGFloat

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.11))
                Capsule()
                    .fill(color)
                    .frame(width: max(height, geo.size.width * min(max(fraction, 0), 1)))
                    .widgetAccentable()
            }
        }
        .frame(height: height)
    }
}

// MARK: - Widget Definition

struct QuotaPulseWidget: Widget {
    let kind: String = "QuotaPulseWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: QuotaTimelineProvider()) { entry in
            AntigravityQuotaWidgetView(entry: entry)
        }
        .configurationDisplayName("QuotaPulse")
        .description("实时查看 Antigravity（Gemini / Claude）与 OpenAI Codex 的剩余限额。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

@main
struct QuotaPulseWidgetBundle: WidgetBundle {
    var body: some Widget {
        QuotaPulseWidget()
    }
}
