import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @ObservedObject var fetcher: QuotaFetcher
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 0) {
            headerView
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)

            Divider().opacity(0.5)

            VStack(spacing: 10) {
                if let error = fetcher.lastError {
                    errorBanner(error)
                }

                if fetcher.shouldShowAGYInstallCard {
                    installAGYCard
                }

                if fetcher.needsAGYLogin {
                    signInCard(
                        title: "需要授权 Antigravity 账号",
                        subtitle: "点击后将在浏览器打开官方登录页，授权完成会自动同步额度。",
                        buttonTitle: "浏览器一键登录",
                        isSigningIn: fetcher.isSigningInAGY,
                        onSignIn: { fetcher.signInAGY() },
                        onCancel: { fetcher.cancelAGYSignIn() }
                    )
                }

                if fetcher.needsCodexLogin {
                    signInCard(
                        title: "需要授权 Codex 账号",
                        subtitle: "点击后将在浏览器打开 OpenAI 登录页，授权完成会自动同步额度。",
                        buttonTitle: "浏览器一键登录",
                        isSigningIn: fetcher.isSigningInCodex,
                        onSignIn: { fetcher.signInCodex() },
                        onCancel: { fetcher.cancelCodexSignIn() }
                    )
                }

                if let snapshot = fetcher.snapshot, !snapshot.groups.isEmpty {
                    ForEach(snapshot.groups) { group in
                        groupCard(group)
                    }
                } else if let summary = fetcher.snapshot?.summaryText, !summary.isEmpty {
                    summaryCard(summary)
                } else if fetcher.isLoading {
                    loadingPlaceholder
                } else if !fetcher.shouldShowAGYInstallCard && !fetcher.needsAGYLogin && !fetcher.needsCodexLogin {
                    emptyState
                }
            }
            .padding(14)

            if showSettings {
                Divider().opacity(0.5)
                settingsSection
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(Color.primary.opacity(0.03))
            }

            Divider().opacity(0.5)

            footerView
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
        }
        .frame(width: 356)
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.15))
                    .frame(width: 30, height: 30)
                Image(systemName: "gauge.with.dots.needle.67percent")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("QuotaPulse")
                    .font(.system(size: 13.5, weight: .semibold))
                if let snapshot = fetcher.snapshot {
                    Text(snapshot.formattedUpdatedAt())
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else {
                    Text(fetcher.isLoading ? "正在同步..." : "尚未同步")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button {
                fetcher.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12.5, weight: .medium))
                    .rotationEffect(.degrees(fetcher.isLoading ? 360 : 0))
                    .animation(
                        fetcher.isLoading
                            ? .linear(duration: 0.9).repeatForever(autoreverses: false)
                            : .default,
                        value: fetcher.isLoading
                    )
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(Color.primary.opacity(0.06), in: Circle())
            .help("立即刷新全部额度")
            .disabled(fetcher.isLoading)
        }
    }

    // MARK: - Group Card

    private func groupCard(_ group: QuotaGroup) -> some View {
        let accent = QuotaColor.accentForGroup(group)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 6) {
                Circle()
                    .fill(accent)
                    .frame(width: 7, height: 7)
                Text(group.shortName)
                    .font(.system(size: 13, weight: .semibold))

                Text(group.resolvedProvider.displayName)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(accent.opacity(0.12), in: Capsule())

                Spacer()

                if let primary = group.primaryBucket {
                    Text("余 \(primary.percentInt)%")
                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(QuotaColor.forFraction(primary.clampedFraction))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            QuotaColor.forFraction(primary.clampedFraction).opacity(0.12),
                            in: Capsule()
                        )
                }
            }

            if let models = group.modelSummary, !models.isEmpty {
                Text(models)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            VStack(spacing: 8) {
                ForEach(group.buckets) { bucket in
                    bucketRow(bucket, isCodex: group.resolvedProvider == .codex)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
        )
    }

    private func bucketRow(_ bucket: QuotaBucket, isCodex: Bool) -> some View {
        let color = QuotaColor.forFraction(bucket.clampedFraction)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(bucket.customDisplayLabel)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.88))

                if isCodex {
                    Text("已用 \(bucket.usedPercentInt)%")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                HStack(spacing: 5) {
                    if let clock = bucket.formattedResetClock() {
                        Text("\(bucket.formattedCountdown())后 · \(clock)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(bucket.formattedCountdown())
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }

                    Text("\(bucket.percentInt)%")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(color)
                        .frame(minWidth: 32, alignment: .trailing)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.09))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [color.opacity(0.85), color],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(4, geo.size.width * bucket.clampedFraction))
                        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: bucket.clampedFraction)
                }
            }
            .frame(height: 6)
        }
    }

    // MARK: - States

    private var installAGYCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.accentColor)
                Text("需要安装 Antigravity 官方组件")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
            }

            Text("查询 Antigravity 额度需要先安装官方 `agy` 组件，点击下方按钮即可自动完成，无需打开终端。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let msg = fetcher.installMessage {
                Text(msg)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.accentColor)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                fetcher.installAGYCLI()
            } label: {
                HStack(spacing: 5) {
                    if fetcher.isInstallingAGY {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Text(fetcher.isInstallingAGY ? "正在安装..." : "一键安装组件")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(fetcher.isInstallingAGY)
        }
        .padding(11)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 0.5)
        )
    }

    private func signInCard(
        title: String,
        subtitle: String,
        buttonTitle: String,
        isSigningIn: Bool,
        onSignIn: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
            }

            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let msg = fetcher.authStatusMessage {
                Text(msg)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.accentColor)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button(action: onSignIn) {
                    HStack(spacing: 5) {
                        if isSigningIn {
                            ProgressView()
                                .controlSize(.mini)
                        }
                        Text(isSigningIn ? "等待浏览器授权..." : buttonTitle)
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isSigningIn)

                if isSigningIn {
                    Button("取消", action: onCancel)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
        .padding(11)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 0.5)
        )
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
                .padding(.top, 1)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.primary.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func summaryCard(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, design: .monospaced))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 11))
    }

    private var loadingPlaceholder: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("正在同步 Antigravity 与 Codex 实时额度...")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "tray")
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
            Text("暂无额度数据")
                .font(.system(size: 12.5, weight: .medium))
            Text("点击右上角刷新按钮以同步最新额度")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    // MARK: - Settings Section

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("菜单栏显示")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $fetcher.preferences.menuBarMode) {
                    ForEach(MenuBarDisplayMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 195)
            }

            HStack {
                Text("菜单栏周期")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $fetcher.preferences.preferWeeklyInMenuBar) {
                    Text("5 小时优先").tag(false)
                    Text("每周额度").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 155)
            }

            HStack {
                Text("自动刷新频率")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $fetcher.preferences.refreshIntervalMinutes) {
                    Text("每 1 分钟").tag(1)
                    Text("每 3 分钟").tag(3)
                    Text("每 5 分钟").tag(5)
                    Text("每 15 分钟").tag(15)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 155)
            }

            Toggle(isOn: Binding(
                get: { fetcher.launchAtLogin },
                set: { fetcher.setLaunchAtLogin($0) }
            )) {
                Text("开机自动启动")
                    .font(.system(size: 12))
            }
            .toggleStyle(.switch)
            .controlSize(.small)
        }
    }

    // MARK: - Footer

    private var footerView: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showSettings.toggle()
                }
            } label: {
                Label(showSettings ? "收起设置" : "设置", systemImage: "slider.horizontal.3")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.plain)
            .foregroundStyle(showSettings ? Color.accentColor : .secondary)

            Spacer()

            Button {
                openApp(at: "/Applications/Antigravity.app")
            } label: {
                Text("Antigravity")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)

            Text("·")
                .foregroundStyle(.tertiary)

            Button {
                openApp(at: "/Applications/ChatGPT.app")
            } label: {
                Text("Codex")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)

            Text("·")
                .foregroundStyle(.tertiary)

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Text("退出")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
    }

    private func openApp(at path: String) {
        let appURL = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: appURL.path) {
            NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
