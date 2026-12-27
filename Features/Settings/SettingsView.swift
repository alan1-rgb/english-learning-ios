import SwiftUI

/// 偏好设置页（对齐原型 `settings` 布局与分组顺序，保留全部服务端账号设置与本机偏好业务逻辑）。
/// 颜色全部使用 Speaker 语义令牌（Core/DesignSystem/Tokens.swift），不改动 SettingsService / SettingsModel 接口协议。
@MainActor
struct SettingsView: View {
    @EnvironmentObject private var session: AuthSession
    @StateObject private var model: SettingsModel
    @ObservedObject private var displayPreferences: AppDisplayPreferences
    @ObservedObject private var chatPreferences: ChatReplyPreferences
    private let crashLogStore: CrashLogStore
    private let title: String

    init(
        service: SettingsService,
        title: String = "偏好设置",
        displayPreferences: AppDisplayPreferences = .shared,
        chatPreferences: ChatReplyPreferences = .shared,
        crashLogStore: CrashLogStore = .shared
    ) {
        self.title = title
        self.displayPreferences = displayPreferences
        self.chatPreferences = chatPreferences
        self.crashLogStore = crashLogStore
        _model = StateObject(wrappedValue: SettingsModel(service: service))
    }

    var body: some View {
        // 通过子视图直接观察 session.readingPreferences，确保开关切换后设置页立即刷新，
        // 不会因为 AuthSession 未转发子对象变更而停留在旧界面状态。
        SettingsContentView(
            title: title,
            session: session,
            model: model,
            readingPreferences: session.readingPreferences,
            displayPreferences: displayPreferences,
            chatPreferences: chatPreferences,
            crashLogStore: crashLogStore
        )
    }
}

/// 偏好设置页内可弹出的底部面板类型；使用单一枚举驱动 `.sheet(item:)`，避免 iOS 16 同级多 `.sheet` 冲突。
private enum SettingsSheet: Identifiable {
    case timezone
    case readingSpeed

    var id: Self { self }
}

@MainActor
private struct SettingsContentView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let title: String
    @ObservedObject var session: AuthSession
    @ObservedObject var model: SettingsModel
    @ObservedObject var readingPreferences: TTSReadingPreferences
    @ObservedObject var displayPreferences: AppDisplayPreferences
    @ObservedObject var chatPreferences: ChatReplyPreferences
    let crashLogStore: CrashLogStore
    @State private var activeSheet: SettingsSheet?
    /// 本机崩溃日志摘要列表与合并导出文件路径；每次进入设置页或清空日志时刷新。
    @State private var crashReports: [CrashLogReport] = []
    @State private var crashExportURL: URL?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.CompactList.groupSpacing) {
                displaySection
                lessonReadingSection
                chatSection
                speechSection
                accountSection
                diagnosticsSection
                logoutButton
            }
            // 外边距只加在页面上；卡片内部另有行内距，不能给每行重复叠加。
            .padding(.horizontal, Tokens.CompactList.pageGutter)
            .padding(.top, Tokens.Spacing.xs)
            .padding(.bottom, Tokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .appPageCanvas(grouped: true)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            refreshCrashLogs()
            await model.refresh()
        }
        .onAppear {
            refreshCrashLogs()
        }
        .task {
            // 已登录页面每次进入都读取 /me；预览的未登录会话不会访问真实 API。
            guard session.phase == .signedIn else { return }
            await model.refresh()
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .timezone:
                // 用独立弹层搜索较长的 IANA 列表，关闭弹层不会触发设置页重新加载并清掉草稿。
                SettingsTimezonePicker(identifiers: model.timezoneChoices, selection: $model.selectedTimezone)
            case .readingSpeed:
                SettingsReadingSpeedSheet(selection: $readingPreferences.readingSpeed)
            }
        }
    }

    // MARK: - 分组 1：显示

    private var displaySection: some View {
        SettingsSection(title: "显示") {
            SettingsGroupCard {
                // 使用菜单而不是分段控件，四个选项在小屏和大字号下仍保有足够宽度。
                Picker("主题", selection: Binding(
                    get: { displayPreferences.themeOverride },
                    set: { displayPreferences.setTheme($0) }
                )) {
                    Text("跟随系统").tag(nil as AppTheme?)
                    Text("浅色").tag(AppTheme.light as AppTheme?)
                    Text("纯黑 OLED").tag(AppTheme.darkOLED as AppTheme?)
                    Text("深蓝着墨").tag(AppTheme.darkTinted as AppTheme?)
                }
                .pickerStyle(.menu)
                .frame(minHeight: Tokens.CompactList.minimumRowHeight)
                .accessibilityIdentifier("settings.theme")
                SettingsDivider()
                SettingsToggleRow(
                    title: "大字号",
                    isOn: $readingPreferences.largeText,
                    identifier: "reading.largeText"
                )
            }
        }
    }

    // MARK: - 分组 2：课文阅读

    private var lessonReadingSection: some View {
        SettingsSection(
            title: "课文阅读",
            footer: "大字号随系统文字大小缩放并作用于全站界面。自动下一句从选中句连续播放，关闭后播放一句即停止；盲听隐藏课文图文，保留播放操作。以上阅读偏好按登录账号保存在此设备。"
        ) {
            SettingsGroupCard {
                SettingsToggleRow(
                    title: "舒适排版",
                    subtitle: "加大英文和段间距",
                    isOn: $readingPreferences.comfortableReading,
                    identifier: "reading.comfortable"
                )
                SettingsDivider()
                SettingsToggleRow(
                    title: "显示中文翻译",
                    isOn: $readingPreferences.showTranslation,
                    identifier: "reading.showTranslation"
                )
                SettingsDivider()
                SettingsToggleRow(
                    title: "单句循环",
                    isOn: $readingPreferences.repeatSentence,
                    identifier: "reading.repeatSentence"
                )
                SettingsDivider()
                SettingsNavigationRow(
                    title: "朗读倍速",
                    detail: "\(readingPreferences.readingSpeed.formatted())×",
                    identifier: "settings.readingSpeed"
                ) {
                    activeSheet = .readingSpeed
                }
                SettingsDivider()
                SettingsToggleRow(
                    title: "自动下一句",
                    isOn: $readingPreferences.autoNext,
                    identifier: "reading.autoNext"
                )
                SettingsDivider()
                SettingsToggleRow(
                    title: "盲听模式",
                    isOn: $readingPreferences.blindMode,
                    identifier: "reading.blindMode"
                )
            }
        }
    }

    // MARK: - 分组 3：聊天

    private var chatSection: some View {
        SettingsSection(title: "聊天") {
            SettingsGroupCard {
                SettingsToggleRow(
                    title: "自动朗读回复",
                    isOn: $chatPreferences.autoReadReplies,
                    identifier: "settings.chatAutoRead"
                )
                SettingsDivider()
                SettingsToggleRow(
                    title: "显示回复翻译",
                    subtitle: "当前服务暂未返回独立译文（未验收）",
                    isOn: $chatPreferences.showReplyTranslation,
                    identifier: "settings.chatShowTranslation"
                )
            }
        }
    }

    // MARK: - 分组 4：语音与发音（本机）

    private var speechSection: some View {
        SettingsSection(
            title: "语音与发音（本机）",
            footer: "开启前瞻后，第一组会等下一组开始准备再播放；正文结束时直接放行。课文逐句朗读，聊天回复按两句分组。以上偏好仅保存在此设备，按登录账号分别记忆，不会同步到服务端。"
        ) {
            SettingsGroupCard {
                SettingsToggleRow(
                    title: "朗读前瞻一组",
                    isOn: $readingPreferences.lookAhead,
                    identifier: "settings.ttsLookAhead"
                )
                SettingsDivider()
                // 词典与这里共享账号偏好，不另建一个仅在当前查词页生效的口音开关。
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    Text("单词发音")
                        .foregroundStyle(palette.textPrimary.color)
                    Picker("单词发音", selection: $readingPreferences.pronunciationAccent) {
                        ForEach(DictionaryAccent.allCases) { accent in
                            Text(accent.title).tag(accent)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("settings.pronunciationAccent")
                }
                .padding(.vertical, Tokens.Spacing.xs)
                .frame(minHeight: Tokens.CompactList.minimumRowHeight, alignment: .leading)
            }
        }
    }

    // MARK: - 分组 5：账号设置（服务端）

    private var accountSection: some View {
        SettingsSection(
            title: "账号设置（服务端）",
            footer: "每日学习日期按当前有效时区计算。时区修改可能延后生效，具体时间以服务端返回为准；时间中的 Z 表示 UTC。每日新词上限由服务端管理。"
        ) {
            if let user = model.user {
                VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                    SettingsGroupCard {
                        accountValueRow("账号", value: user.username, identifier: "settings.username")
                        SettingsDivider()
                        accountValueRow("当前有效时区", value: user.timezone, identifier: "settings.timezone")
                        SettingsDivider()
                        accountValueRow("每日新词上限", value: String(user.dailyNewLimit), identifier: "settings.dailyNewLimit")
                        SettingsDivider()
                        accountValueRow("设置版本", value: String(user.settingsVersion), identifier: "settings.version")
                        SettingsDivider()
                        SettingsNavigationRow(
                            title: "选择账号时区",
                            subtitle: model.selectedTimezone,
                            isDisabled: model.isBusy || model.needsRefresh,
                            identifier: "settings.chooseTimezone"
                        ) {
                            activeSheet = .timezone
                        }
                    }

                    if let notice = user.pendingNotice {
                        // pending 信息始终来自同一份服务端快照，设备时钟到点也不会自行隐藏它。
                        accountNotice(notice, symbol: "clock", tint: palette.accentText.color)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("settings.pendingTimezone")
                    }

                    if model.needsRefresh {
                        Text("上方为上次读取的设置，请刷新确认后再保存。")
                            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                            .foregroundStyle(palette.textSecondary.color)
                    }

                    if model.isBusy {
                        ProgressView(model.isSaving ? "正在保存并核对账号设置…" : "正在读取账号设置…")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .glassCard(.settingsGroup)
                    }

                    if model.conflictDetected {
                        accountNotice(
                            "账号设置已被其他设备修改。请核对最新设置，重新选择时区后再保存。",
                            symbol: "exclamationmark.triangle", tint: palette.error.color
                        )
                        .accessibilityIdentifier("settings.conflict")
                    }

                    if let message = model.errorMessage {
                        accountNotice(message, symbol: "exclamationmark.circle", tint: palette.error.color)
                            .accessibilityIdentifier("settings.error")
                    }

                    if let message = model.statusMessage {
                        accountNotice(message, symbol: "checkmark.circle", tint: palette.success.color)
                            .accessibilityIdentifier("settings.status")
                    }

                    Button {
                        Task { await model.save() }
                    } label: {
                        // 选择当前时区可以撤销尚未生效的变更，用按钮文案提前解释这次操作的含义。
                        Text(model.isSaving ? "正在保存…" : (
                            user.pendingTimezone != nil && model.selectedTimezone == user.timezone
                                ? "取消待生效变更" : "保存时区"
                        ))
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.appPrimary)
                    .disabled(!model.canSave || session.isSigningOut)
                    .accessibilityIdentifier("settings.saveTimezone")

                    Button {
                        Task { await model.refresh() }
                    } label: {
                        Text("刷新账号设置").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.appSecondary)
                    .disabled(model.isBusy || session.isSigningOut)
                    .accessibilityIdentifier("settings.refresh")
                }
            } else if model.isBusy {
                AppStateView.loading(message: "正在读取账号设置…", compact: true)
                    .glassStateCard()
            } else if let message = model.errorMessage {
                AppStateView.error(
                    title: "账号设置加载失败",
                    message: message,
                    actionTitle: "刷新账号设置",
                    isRetrying: model.isBusy || session.isSigningOut,
                    actionIdentifier: "settings.refresh",
                    compact: true
                ) {
                    Task { await model.refresh() }
                }
                .glassStateCard()
                .accessibilityIdentifier("settings.error")
            } else {
                AppStateView.empty(
                    symbol: "person.crop.circle",
                    title: "尚未读取账号设置",
                    message: "登录后可在此查看并同步你的服务端学习时区与每日新词上限。",
                    actionTitle: "刷新账号设置",
                    actionDisabled: model.isBusy || session.isSigningOut,
                    actionIdentifier: "settings.refresh",
                    compact: true
                ) {
                    Task { await model.refresh() }
                }
                .glassStateCard()
            }
        }
    }

    // MARK: - 分组 6：诊断日志（本机）

    private var diagnosticsSection: some View {
        SettingsSection(
            title: "诊断日志",
            footer: "诊断日志仅保存在本机，包含崩溃与主线程卡死记录（含 App 版本、设备型号、脱敏路由记录与原生堆栈），不包含账号密码、令牌或学习正文。"
        ) {
            SettingsGroupCard {
                VStack(alignment: .leading, spacing: 2) {
                    Text("本机崩溃与卡死日志")
                        .foregroundStyle(palette.textPrimary.color)
                    Text(crashLogSummaryText)
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                        .foregroundStyle(palette.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, Tokens.Spacing.xs)
                .frame(maxWidth: .infinity, minHeight: Tokens.CompactList.minimumRowHeight, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings.crashLogs.summary")

                if let exportURL = crashExportURL, !crashReports.isEmpty {
                    SettingsDivider()
                    // 使用 iOS 16 原生 ShareLink，点击直接拉起系统分享表（支持 AirDrop、存文件、发微信）。
                    ShareLink(
                        item: exportURL,
                        subject: Text("English Learning 崩溃日志")
                    ) {
                        HStack(spacing: Tokens.Spacing.sm) {
                            Text("导出崩溃日志")
                                .foregroundStyle(palette.accentText.color)
                            Spacer(minLength: Tokens.Spacing.xs)
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(palette.accentText.color)
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, Tokens.Spacing.xs)
                        .frame(maxWidth: .infinity, minHeight: Tokens.CompactList.minimumRowHeight, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings.crashLogs.export")

                    SettingsDivider()
                    Button(role: .destructive) {
                        crashLogStore.clearAll()
                        refreshCrashLogs()
                    } label: {
                        HStack(spacing: Tokens.Spacing.sm) {
                            Text("清空崩溃日志")
                                .foregroundStyle(palette.error.color)
                            Spacer(minLength: Tokens.Spacing.xs)
                        }
                        .padding(.vertical, Tokens.Spacing.xs)
                        .frame(maxWidth: .infinity, minHeight: Tokens.CompactList.minimumRowHeight, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings.crashLogs.clear")
                }
            }
        }
    }

    /// 汇总本机崩溃日志数量与最近记录时间，无日志时显示“暂无崩溃日志”。
    private var crashLogSummaryText: String {
        guard let latest = crashReports.first else {
            return "暂无崩溃日志"
        }
        return "共 \(crashReports.count) 份 · 最近：\(Self.formatCrashDate(latest.createdAt))"
    }

    /// 重新扫描本机崩溃日志并刷新合并导出文件链接。
    private func refreshCrashLogs() {
        let reports = crashLogStore.listReports()
        crashReports = reports
        crashExportURL = reports.isEmpty ? nil : crashLogStore.combinedExportURL()
    }

    /// 将崩溃时间格式化为便于用户查看的本地时间字符串。
    private static func formatCrashDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    // MARK: - 页底危险操作：退出登录

    private var logoutButton: some View {
        Button(role: .destructive) {
            // 此任务不依赖页面的 .task 生命周期；登出移除视图时仍能完成本地清理。
            Task { await session.logout() }
        } label: {
            HStack(spacing: Tokens.Spacing.sm) {
                if session.isSigningOut {
                    ProgressView()
                        .progressViewStyle(AppProgressViewStyle(tint: palette.error.color))
                }
                Text(session.isSigningOut ? "正在退出…" : "退出登录")
                    .designFont(Tokens.Typography.labelLarge.size, relativeTo: .body, weight: .semibold)
            }
            .foregroundStyle(session.isSigningOut ? palette.textSecondary.color : palette.error.color)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, Tokens.Spacing.lg)
            .padding(.vertical, Tokens.Spacing.sm)
            .background(palette.background.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
            .overlay {
                RoundedRectangle(cornerRadius: Tokens.Radius.button)
                    .strokeBorder(
                        session.isSigningOut ? palette.border.color : palette.error.color,
                        lineWidth: 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.button))
        }
        .buttonStyle(.plain)
        .disabled(session.isSigningOut)
        .accessibilityIdentifier("settings.logout")
    }

    /// 浅色下绿色等状态色用作小字时对比度不够。让图标表达状态，正文始终用主题主文字色；
    /// 提示和开关组使用同一层方向光，长时区和错误说明按实际行数撑高卡片。
    private func accountNotice(_ message: String, symbol: String, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
            Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
            Text(message)
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                .foregroundStyle(palette.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(.settingsGroup)
    }

    /// 账号设置只读字段行：采用上下排列，确保长 IANA 时区名称与大字号完整换行不截断。
    private func accountValueRow(_ title: String, value: String, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            Text(title)
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                .foregroundStyle(palette.textSecondary.color)
            Text(value)
                .foregroundStyle(palette.textPrimary.color)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, Tokens.Spacing.xs)
        .frame(maxWidth: .infinity, minHeight: Tokens.CompactList.minimumRowHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - 偏好设置页私有原型布局组件

/// 组间距由页面管理，非交互标题只保留到卡片的间距，不再用固定高度撑出额外空白。
private struct SettingsSection<Content: View>: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let title: String
    var footer: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .designFont(Tokens.Typography.titleSmall.size, relativeTo: .headline, weight: .bold)
                .foregroundStyle(palette.textPrimary.color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, Tokens.CompactList.headerSpacing)
                .padding(.horizontal, 2)
                .accessibilityAddTraits(.isHeader)

            content()

            if let footer {
                Text(footer)
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(palette.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Tokens.Spacing.xs)
                    .padding(.horizontal, 4)
            }
        }
    }
}

/// 分组卡片容器（对应原型 `.card.group`）：统一承载紧凑圆角和水平行内距。
private struct SettingsGroupCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            content()
        }
        .padding(.horizontal, Tokens.CompactList.rowPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 主页面与倍速面板共用同一层方向光；开关、标题、页脚都不再单独叠玻璃。
        .glassContentBackground(.settingsGroup)
    }
}

/// 行间留出原来的 1pt，但只在中间画一条物理像素线，不改变长组末行位置。
private struct SettingsDivider: View {
    var body: some View {
        AppHairline()
            .frame(height: 1)
    }
}

/// 设置页开关行：左侧主标题与可选副标题，右侧复用 Speaker AppToggleStyle。
private struct SettingsToggleRow: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    let identifier: String

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(palette.textPrimary.color)
                if let subtitle {
                    Text(subtitle)
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                        .foregroundStyle(palette.textSecondary.color)
                }
            }
        }
        .toggleStyle(AppToggleStyle())
        // 开关自身已有 44pt 点击高度，上下各补 4pt 即可，长副标题仍能继续增高。
        .padding(.vertical, Tokens.Spacing.xxs)
        .frame(maxWidth: .infinity, minHeight: Tokens.CompactList.minimumRowHeight, alignment: .leading)
        .accessibilityIdentifier(identifier)
    }
}

/// 设置页跳转/弹层选择行（对应原型 `.item`）：左侧标题与可选副标题，右侧当前值 + 推进箭头。
private struct SettingsNavigationRow: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let title: String
    var subtitle: String? = nil
    var detail: String? = nil
    var isDisabled: Bool = false
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Tokens.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(isDisabled ? palette.textSecondary.color : palette.textPrimary.color)
                    if let subtitle {
                        Text(subtitle)
                            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                            .foregroundStyle(palette.textSecondary.color)
                    }
                }
                Spacer(minLength: Tokens.Spacing.xs)
                if let detail {
                    Text(detail)
                        .foregroundStyle(palette.textSecondary.color)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.textSecondary.color)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, Tokens.Spacing.xs)
            .frame(maxWidth: .infinity, minHeight: Tokens.CompactList.minimumRowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityIdentifier(identifier)
    }
}

/// 朗读倍速底部选择面板（对应原型 5 档倍速 sheet：0.75× / 1× / 1.25× / 1.5× / 2×）。
private struct SettingsReadingSpeedSheet: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @Binding var selection: Float
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                SettingsGroupCard {
                    ForEach(Array(TTSReadingPreferences.supportedReadingSpeeds.enumerated()), id: \.element) { index, rate in
                        Button {
                            selection = rate
                            dismiss()
                        } label: {
                            HStack {
                                Text("\(rate.formatted())×")
                                    .foregroundStyle(palette.textPrimary.color)
                                Spacer()
                                if selection == rate {
                                    Image(systemName: "checkmark")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(palette.accentText.color)
                                        .accessibilityHidden(true)
                                }
                            }
                            .padding(.vertical, Tokens.Spacing.xs)
                            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selection == rate ? .isSelected : [])
                        .accessibilityIdentifier("settings.readingSpeed.\(rate.formatted())")

                        if index < TTSReadingPreferences.supportedReadingSpeeds.count - 1 {
                            SettingsDivider()
                        }
                    }
                }
                .padding(Tokens.Spacing.md)
            }
            // 让分组外的留白与设置页一致，浅色下不再是白卡叠白底。
            .appPageCanvas(grouped: true)
            .navigationTitle("朗读倍速")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .tint(palette.accentText.color)
        .presentationDetents([.medium])
    }
}

/// 搜索只影响本地列表；选择后先更新草稿，用户点击设置页的保存按钮才会上传。
private struct SettingsTimezonePicker: View {
    // 系统负责搜索与行复用；这里只同步三套主题，不改变其它页面的 UISearchBar。
    @Environment(\.appPalette) private var palette
    let identifiers: [String]
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var matches: [String] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? identifiers : identifiers.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                if matches.isEmpty {
                    Text("没有匹配的时区，请使用英文城市名搜索。")
                        .foregroundStyle(palette.textSecondary.color)
                        .listRowBackground(palette.card.color)
                }
                ForEach(matches, id: \.self) { identifier in
                    Button {
                        selection = identifier
                        dismiss()
                    } label: {
                        HStack {
                            Text(identifier)
                                .foregroundStyle(palette.textPrimary.color)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            if selection == identifier {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(palette.accentText.color)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .listRowBackground(palette.card.color)
                    .accessibilityValue(selection == identifier ? "已选择" : "")
                }
            }
            .scrollContentBackground(.hidden)
            .appPageCanvas(grouped: true)
            .searchable(text: $search, prompt: "搜索时区，例如 Shanghai、Tokyo 或 UTC")
            .navigationTitle("账号时区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

struct SettingsView_Previews: PreviewProvider {
    @MainActor static var previews: some View {
        // 预览使用内存存储，不触碰开发者设备中的 Keychain，也不会自动请求接口。
        let store = InMemoryTokenStore()
        let client = APIClient(tokenStore: store)
        let session = AuthSession(tokenStore: store, service: AuthService(client: client))
        Group {
            NavigationStack {
                SettingsView(service: SettingsService(client: client))
                    .environmentObject(session)
            }
            .preferredColorScheme(.light)
            .previewDisplayName("偏好设置 · 浅色")

            NavigationStack {
                SettingsView(service: SettingsService(client: client))
                    .environmentObject(session)
            }
            .preferredColorScheme(.dark)
            .previewDisplayName("偏好设置 · 深色")
        }
    }
}
