import SwiftUI

/// 「我的 → 离线内容」真实二级页面：
/// 直接观察当前账号的 `OfflineCacheStore`、可选待同步评分队列 `OfflineReviewQueueStore`
/// 与 `OfflineReviewSyncCoordinator`，如实展示待同步闪卡评分、真实磁盘占用与有效缓存清单，
/// 并在执行清空缓存时严格保护待同步评分不被误删。
@MainActor
struct OfflineContentView: View {
    @ObservedObject var store: OfflineCacheStore
    /// 可选待同步闪卡评分队列；缺省时自动保持兼容（不强迫既有预览/测试传参）。
    let reviewQueue: OfflineReviewQueueStore?
    /// 可选同步协调器；提供联网状态监听与手动「立即同步 / 重试」能力。
    let syncCoordinator: OfflineReviewSyncCoordinator?

    init(
        store: OfflineCacheStore,
        reviewQueue: OfflineReviewQueueStore? = nil,
        syncCoordinator: OfflineReviewSyncCoordinator? = nil
    ) {
        self.store = store
        self.reviewQueue = reviewQueue
        self.syncCoordinator = syncCoordinator
    }

    var body: some View {
        if let reviewQueue {
            OfflineContentBoundBody(
                store: store,
                reviewQueue: reviewQueue,
                syncCoordinator: syncCoordinator
            )
        } else {
            OfflineContentFallbackHost(store: store, syncCoordinator: syncCoordinator)
        }
    }
}

/// 当调用方未显式传入 `reviewQueue` 时，由该宿主用 `@StateObject` 稳定持有一个绑定到同一 `store` 的只读观察实例。
@MainActor
private struct OfflineContentFallbackHost: View {
    @ObservedObject var store: OfflineCacheStore
    let syncCoordinator: OfflineReviewSyncCoordinator?
    @StateObject private var fallbackQueue: OfflineReviewQueueStore

    init(store: OfflineCacheStore, syncCoordinator: OfflineReviewSyncCoordinator?) {
        self.store = store
        self.syncCoordinator = syncCoordinator
        _fallbackQueue = StateObject(wrappedValue: OfflineReviewQueueStore(offlineCache: store))
    }

    var body: some View {
        OfflineContentBoundBody(
            store: store,
            reviewQueue: fallbackQueue,
            syncCoordinator: syncCoordinator
        )
    }
}

/// 真正渲染「离线内容」全部区块的内部视图：同时直接观察 `store` 与 `reviewQueue` 的 `@Published` 状态。
@MainActor
private struct OfflineContentBoundBody: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var store: OfflineCacheStore
    @ObservedObject var reviewQueue: OfflineReviewQueueStore
    let syncCoordinator: OfflineReviewSyncCoordinator?

    @State private var showsClearConfirmation = false
    @State private var showsRepairQueueConfirmation = false
    /// 处于 5 秒 Undo 撤销窗口内的清空缓存标记，防止窗口内重复点击清空按钮。
    @State private var isClearPending = false
    @State private var feedbackMessage: String?
    @Environment(\.appUndoToast) private var undoToast

    var body: some View {
        Group {
            if let syncCoordinator {
                OfflineContentSyncObserverBody(
                    store: store,
                    reviewQueue: reviewQueue,
                    syncCoordinator: syncCoordinator,
                    isClearPending: isClearPending,
                    feedbackMessage: $feedbackMessage,
                    onRequestClear: requestClearCache,
                    onRequestRepairQueue: { showsRepairQueueConfirmation = true }
                )
            } else {
                contentScaffold(
                    presentation: OfflineContentPresentation(
                        store: store,
                        reviewQueue: reviewQueue,
                        syncCoordinator: nil
                    )
                )
            }
        }
        .appPageCanvas(grouped: true)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle("离线内容")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("destination.offlineStatus")
        .task {
            await reviewQueue.loadFromDisk()
            await store.refresh()
        }
        .refreshable {
            feedbackMessage = nil
            await reviewQueue.loadFromDisk()
            await store.refresh()
        }
        // 仅当独立预览/测试无根层 AppUndoToast 宿主时，使用传统确认框兜底。
        .confirmationDialog(
            OfflineContentPresentation.clearConfirmationTitle,
            isPresented: $showsClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("清空当前账号缓存", role: .destructive) {
                Task { await executeClearCache() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(OfflineContentPresentation.clearConfirmationMessage)
        }
        // O3 数据安全红线：待同步评分文件属于不可再生学习数据，必须永久保留显式二次确认弹窗，绝不改为静默删除。
        .confirmationDialog(
            "修复损坏的待同步评分文件",
            isPresented: $showsRepairQueueConfirmation,
            titleVisibility: .visible
        ) {
            Button("清除损坏文件并重置队列", role: .destructive) {
                AppHaptics.heavy()
                Task {
                    do {
                        try await reviewQueue.clearCurrentAccountQueue()
                        feedbackMessage = "已重置损坏的待同步评分队列。"
                    } catch {
                        feedbackMessage = nil
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前待同步评分文件已损坏无法解析，重置后将移除该损坏文件，以便继续正常暂存离线闪卡评分。")
        }
    }

    /// 发起清空只读离线缓存：
    /// - 存在根层 `AppUndoToast` 时：直接进入 5 秒延迟清空窗口（可随时点「撤销」取消），到期执行 `preservePendingReviews: true` 清空，
    ///   严格保护 O3 `pending-reviews.json` 绝不被误删；
    /// - 无根层宿主（独立单测/预览）时：退回原二次确认弹窗。
    private func requestClearCache() {
        guard !isClearPending else { return }
        guard let undoToast else {
            showsClearConfirmation = true
            return
        }
        isClearPending = true
        feedbackMessage = nil
        let hadPendingReviews = reviewQueue.pendingCount > 0
        let toastText = hadPendingReviews
            ? "已清空可再生离线缓存（已保留待同步评分）"
            : "已清空当前账号离线缓存"
        undoToast.showUndo(toastText) {
            isClearPending = false
        } onCommit: {
            Task { @MainActor in
                await executeClearCache()
                isClearPending = false
            }
        }
    }

    private func executeClearCache() async {
        let hadPendingReviews = reviewQueue.pendingCount > 0
        let cleared = await store.clearCurrentAccount(preservePendingReviews: true)
        if cleared {
            feedbackMessage = hadPendingReviews
                ? OfflineContentPresentation.clearSuccessPreservingReviewsMessage
                : OfflineContentPresentation.clearSuccessMessage
        } else {
            feedbackMessage = nil
            undoToast?.showError("清空离线缓存失败，请重试。")
        }
    }

    @ViewBuilder
    private func contentScaffold(presentation: OfflineContentPresentation) -> some View {
        OfflineContentSectionsView(
            presentation: presentation,
            isClearPending: isClearPending,
            feedbackMessage: feedbackMessage,
            onRefresh: {
                feedbackMessage = nil
                Task {
                    await reviewQueue.loadFromDisk()
                    await store.refresh()
                }
            },
            onSyncNow: {
                guard let syncCoordinator else { return }
                feedbackMessage = nil
                Task {
                    _ = await syncCoordinator.syncNow(manual: true)
                    await store.refresh()
                }
            },
            onRequestClear: requestClearCache,
            onRequestRepairQueue: { showsRepairQueueConfirmation = true },
            hasSyncCoordinator: syncCoordinator != nil
        )
    }
}

/// 专门观察 `@ObservedObject var syncCoordinator` 的薄包装视图，确保同步中/结果/网络状态实时驱动页面刷新。
@MainActor
private struct OfflineContentSyncObserverBody: View {
    @ObservedObject var store: OfflineCacheStore
    @ObservedObject var reviewQueue: OfflineReviewQueueStore
    @ObservedObject var syncCoordinator: OfflineReviewSyncCoordinator
    let isClearPending: Bool
    @Binding var feedbackMessage: String?
    let onRequestClear: () -> Void
    let onRequestRepairQueue: () -> Void

    var body: some View {
        let presentation = OfflineContentPresentation(
            store: store,
            reviewQueue: reviewQueue,
            syncCoordinator: syncCoordinator
        )
        OfflineContentSectionsView(
            presentation: presentation,
            isClearPending: isClearPending,
            feedbackMessage: feedbackMessage,
            onRefresh: {
                feedbackMessage = nil
                Task {
                    await reviewQueue.loadFromDisk()
                    await store.refresh()
                }
            },
            onSyncNow: {
                feedbackMessage = nil
                Task {
                    _ = await syncCoordinator.syncNow(manual: true)
                    await store.refresh()
                }
            },
            onRequestClear: onRequestClear,
            onRequestRepairQueue: onRequestRepairQueue,
            hasSyncCoordinator: true
        )
    }
}

/// 纯呈现布局视图：所有状态文本与开关均来自 `OfflineContentPresentation`。
@MainActor
private struct OfflineContentSectionsView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let presentation: OfflineContentPresentation
    let isClearPending: Bool
    let feedbackMessage: String?
    let onRefresh: () -> Void
    let onSyncNow: () -> Void
    let onRequestClear: () -> Void
    let onRequestRepairQueue: () -> Void
    let hasSyncCoordinator: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Spacing.lg) {
                if !presentation.isBound {
                    AppStateView.empty(
                        symbol: "person.crop.circle.badge.exclamationmark",
                        title: presentation.emptyStateTitle,
                        message: presentation.emptyStateMessage
                    )
                    .accessibilityIdentifier("offline.unbound")
                } else {
                    pendingReviewsCard
                    storageOverviewCard
                    cachedEntriesSection
                    managementSection
                }

                scopeFooter
            }
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.vertical, Tokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 区块 0：待同步闪卡评分卡片（O3）

    private var pendingReviewsCard: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: Tokens.Spacing.xs) {
                    pendingReviewsHeaderTitle
                    Spacer(minLength: Tokens.Spacing.xs)
                    networkStatusBadge
                }
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    pendingReviewsHeaderTitle
                    networkStatusBadge
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Tokens.Spacing.lg) {
                    metricColumn(
                        value: presentation.pendingReviewCountText,
                        label: "待同步评分",
                        identifier: "offline.reviews.pendingCount"
                    )
                    if presentation.failedReviewCount > 0 {
                        metricColumn(
                            value: "\(presentation.failedReviewCount) 条",
                            label: "待重试条目",
                            identifier: "offline.reviews.failedCount"
                        )
                    }
                }
                VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                    metricColumn(
                        value: presentation.pendingReviewCountText,
                        label: "待同步评分",
                        identifier: "offline.reviews.pendingCount"
                    )
                    if presentation.failedReviewCount > 0 {
                        metricColumn(
                            value: "\(presentation.failedReviewCount) 条",
                            label: "待重试条目",
                            identifier: "offline.reviews.failedCount"
                        )
                    }
                }
            }

            Text(presentation.pendingReviewStatusText)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(palette.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("offline.reviews.status")

            if let lastSyncedText = presentation.lastSyncedText {
                Text(lastSyncedText)
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(palette.textSecondary.color)
            }

            if let summaryText = presentation.syncSummaryText {
                Text(summaryText)
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .semibold)
                    .foregroundStyle(palette.success.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("offline.reviews.summary")
            }

            if let syncErrorText = presentation.syncErrorText {
                Text(syncErrorText)
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(palette.error.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("offline.reviews.error")
            }

            if hasSyncCoordinator && presentation.pendingReviewCount > 0 {
                Button(action: onSyncNow) {
                    HStack(spacing: Tokens.Spacing.xs) {
                        if presentation.isSyncingReviews {
                            ProgressView()
                        }
                        Text(presentation.syncButtonTitle)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.appPrimary)
                .disabled(!presentation.canSyncReviews)
                .accessibilityIdentifier("offline.reviews.sync")
            }

            if presentation.isReviewQueueCorrupted {
                Button("修复损坏评分队列", role: .destructive, action: onRequestRepairQueue)
                    .buttonStyle(.appSecondary)
                    .accessibilityIdentifier("offline.reviews.repair")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
        .accessibilityIdentifier("offline.reviews.card")
    }

    private var pendingReviewsHeaderTitle: some View {
        Text("待同步闪卡评分")
            .designFont(Tokens.Typography.titleMedium.size, relativeTo: .title3, weight: .semibold)
            .foregroundStyle(palette.textPrimary.color)
            .accessibilityAddTraits(.isHeader)
    }

    private var networkStatusBadge: some View {
        HStack(spacing: Tokens.Spacing.xxs) {
            Image(systemName: presentation.isOnline ? "wifi" : "wifi.slash")
                .font(.system(size: 13, weight: .semibold))
                .accessibilityHidden(true)
            Text(presentation.isOnline ? "在线" : "离线")
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .semibold)
        }
        .foregroundStyle(presentation.isOnline ? palette.accentText.color : palette.error.color)
        .padding(.horizontal, Tokens.Spacing.sm)
        .padding(.vertical, 6)
        .background(
            presentation.isOnline ? palette.surfaceBlue.color : palette.error.color.opacity(0.12),
            in: Capsule()
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("offline.reviews.networkStatus")
    }

    // MARK: - 区块 1：本机存储概览卡片

    private var storageOverviewCard: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: Tokens.Spacing.xs) {
                    overviewHeaderTitle
                    Spacer(minLength: Tokens.Spacing.xs)
                    if let pinnedText = presentation.pinnedCountText {
                        pinnedBadge(text: pinnedText)
                    }
                }
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    overviewHeaderTitle
                    if let pinnedText = presentation.pinnedCountText {
                        pinnedBadge(text: pinnedText)
                    }
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Tokens.Spacing.lg) {
                    metricColumn(
                        value: presentation.totalSizeText,
                        label: "本机占用",
                        identifier: "offline.stats.totalSize"
                    )
                    metricColumn(
                        value: presentation.entryCountText,
                        label: "已缓存条目",
                        identifier: "offline.stats.entryCount"
                    )
                }
                VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                    metricColumn(
                        value: presentation.totalSizeText,
                        label: "本机占用",
                        identifier: "offline.stats.totalSize"
                    )
                    metricColumn(
                        value: presentation.entryCountText,
                        label: "已缓存条目",
                        identifier: "offline.stats.entryCount"
                    )
                }
            }

            if !presentation.kindSummaries.isEmpty {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    ForEach(presentation.kindSummaries) { summary in
                        HStack(spacing: Tokens.Spacing.xs) {
                            Image(systemName: summary.symbol)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.accentText.color)
                                .frame(width: 20)
                                .accessibilityHidden(true)
                            Text(summary.title)
                                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                                .foregroundStyle(palette.textPrimary.color)
                            Spacer(minLength: Tokens.Spacing.xs)
                            Text("\(summary.count) 项 · \(summary.sizeText)")
                                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                                .foregroundStyle(palette.textSecondary.color)
                                .monospacedDigit()
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.top, Tokens.Spacing.xxs)
            }

            if presentation.lastUpdatedText != nil || presentation.lastClearedText != nil {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                    if let updatedText = presentation.lastUpdatedText {
                        Text(updatedText)
                            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                            .foregroundStyle(palette.textSecondary.color)
                    }
                    if let clearedText = presentation.lastClearedText {
                        Text(clearedText)
                            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                            .foregroundStyle(palette.textSecondary.color)
                    }
                }
            }

            if let notice = presentation.statusNotice {
                Text(notice)
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(palette.error.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("offline.stats.notice")
            }

            if let errorMessage = presentation.errorMessage {
                Text(errorMessage)
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(palette.error.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("offline.stats.error")
            }

            if let feedbackMessage {
                Text(feedbackMessage)
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .semibold)
                    .foregroundStyle(palette.success.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("offline.feedback")
            }

            Button(action: onRefresh) {
                HStack(spacing: Tokens.Spacing.xs) {
                    if presentation.isWorking {
                        ProgressView()
                    }
                    Text(presentation.isWorking ? "正在读取统计…" : "刷新统计")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.appSecondary)
            .disabled(!presentation.canRefresh)
            .accessibilityIdentifier("offline.refresh")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
        .accessibilityIdentifier("offline.overview")
    }

    private var overviewHeaderTitle: some View {
        Text("当前账号本机缓存")
            .designFont(Tokens.Typography.titleMedium.size, relativeTo: .title3, weight: .semibold)
            .foregroundStyle(palette.textPrimary.color)
            .accessibilityAddTraits(.isHeader)
    }

    /// 已固定条目数胶囊：与 Speaker 浅蓝胶囊一致，使用图钉图标表达固定语义。
    private func pinnedBadge(text: String) -> some View {
        HStack(spacing: Tokens.Spacing.xxs) {
            Image(systemName: "pin.fill")
                .font(.system(size: 13, weight: .semibold))
                .accessibilityHidden(true)
            Text(text)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .semibold)
                .monospacedDigit()
        }
        .foregroundStyle(palette.accentText.color)
        .padding(.horizontal, Tokens.Spacing.sm)
        .padding(.vertical, 6)
        .background(palette.surfaceBlue.color, in: Capsule())
        .accessibilityElement(children: .combine)
    }

    private func metricColumn(value: String, label: String, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            Text(value)
                .designFont(Tokens.Typography.titleSize, relativeTo: .title2, weight: .bold)
                .foregroundStyle(palette.textPrimary.color)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            Text(label)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(palette.textSecondary.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    // MARK: - 区块 2：已缓存内容清单

    private var cachedEntriesSection: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            SpeakerSectionHeader(title: "已缓存内容")

            if presentation.entries.isEmpty {
                AppStateView.empty(
                    symbol: "tray",
                    title: presentation.emptyStateTitle,
                    message: presentation.emptyStateMessage,
                    compact: true
                )
                .accessibilityIdentifier("offline.entries.empty")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(presentation.entries.enumerated()), id: \.element.id) { index, entry in
                        entryRow(entry)
                        if index < presentation.entries.count - 1 {
                            SpeakerGroupDivider()
                        }
                    }
                }
                .background(palette.card.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
                .accessibilityIdentifier("offline.entries.list")
            }
        }
    }

    private func entryRow(_ entry: OfflineCacheEntry) -> some View {
        HStack(alignment: .center, spacing: Tokens.Spacing.sm) {
            Image(systemName: entry.kind.symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(palette.accentText.color)
                .frame(width: 40, height: 40)
                .background(palette.surfaceBlue.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                HStack(spacing: Tokens.Spacing.xs) {
                    Text(entry.title ?? entry.key)
                        .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                        .foregroundStyle(palette.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                    if entry.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.accentText.color)
                            .accessibilityLabel("已固定")
                    }
                }

                Text("\(entry.kind.displayTitle) · \(OfflineContentPresentation.formatBytes(entry.byteSize)) · \(OfflineContentPresentation.formatDate(entry.updatedAt))")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(palette.textSecondary.color)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Tokens.Spacing.md)
        .padding(.vertical, Tokens.Spacing.sm)
        .frame(minHeight: 60)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 区块 3：缓存管理（只清当前账号可再生缓存，严格保护待同步评分）

    private var managementSection: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            SpeakerSectionHeader(title: "缓存管理")

            VStack(spacing: 0) {
                Button(role: .destructive, action: onRequestClear) {
                    HStack(spacing: Tokens.Spacing.sm) {
                        Image(systemName: "trash")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(presentation.canClear ? palette.error.color : palette.textSecondary.color)
                            .frame(width: 40, height: 40)
                            .background(
                                (presentation.canClear ? palette.error.color.opacity(0.12) : palette.border.color),
                                in: RoundedRectangle(cornerRadius: Tokens.Radius.button)
                            )
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                            Text("清空当前账号缓存")
                                .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                                .foregroundStyle(presentation.canClear ? palette.error.color : palette.textSecondary.color)
                            Text(presentation.clearProtectionNotice ?? "仅删除本账号可重新下载的离线缓存，不会删除待同步评分，也不影响其他账号")
                                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                                .foregroundStyle(palette.textSecondary.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, Tokens.Spacing.md)
                    .padding(.vertical, Tokens.Spacing.sm)
                    .frame(minHeight: 60)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!presentation.canClear || isClearPending)
                .accessibilityIdentifier("offline.clear")
            }
            .background(palette.card.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        }
    }

    // MARK: - 底部口径说明

    private var scopeFooter: some View {
        Text(OfflineContentPresentation.scopeFooterText)
            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
            .foregroundStyle(palette.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Tokens.Spacing.xxs)
            .accessibilityIdentifier("offline.scopeFooter")
    }
}
