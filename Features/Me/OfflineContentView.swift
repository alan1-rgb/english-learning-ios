import SwiftUI

/// 「我的 → 离线内容」真实二级页面：
/// 直接观察当前账号的 `OfflineCacheStore`，如实展示本机真实磁盘占用与有效缓存清单，
/// 绝不把最近浏览历史或系统临时音频文件冒充为已离线缓存。
@MainActor
struct OfflineContentView: View {
    @ObservedObject var store: OfflineCacheStore
    @State private var showsClearConfirmation = false
    @State private var feedbackMessage: String?

    private var presentation: OfflineContentPresentation {
        OfflineContentPresentation(store: store)
    }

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
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle("离线内容")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("destination.offlineStatus")
        .task {
            await store.refresh()
        }
        .refreshable {
            feedbackMessage = nil
            await store.refresh()
        }
        .confirmationDialog(
            OfflineContentPresentation.clearConfirmationTitle,
            isPresented: $showsClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("清空当前账号缓存", role: .destructive) {
                Task {
                    let cleared = await store.clearCurrentAccount()
                    feedbackMessage = cleared ? OfflineContentPresentation.clearSuccessMessage : nil
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(OfflineContentPresentation.clearConfirmationMessage)
        }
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
                                .foregroundStyle(Tokens.Colors.primary)
                                .frame(width: 20)
                                .accessibilityHidden(true)
                            Text(summary.title)
                                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                                .foregroundStyle(Tokens.Colors.textPrimary)
                            Spacer(minLength: Tokens.Spacing.xs)
                            Text("\(summary.count) 项 · \(summary.sizeText)")
                                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                                .foregroundStyle(Tokens.Colors.textTertiary)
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
                            .foregroundStyle(Tokens.Colors.textTertiary)
                    }
                    if let clearedText = presentation.lastClearedText {
                        Text(clearedText)
                            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                            .foregroundStyle(Tokens.Colors.textTertiary)
                    }
                }
            }

            if let notice = presentation.statusNotice {
                Text(notice)
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("offline.stats.notice")
            }

            if let errorMessage = presentation.errorMessage {
                Text(errorMessage)
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("offline.stats.error")
            }

            if let feedbackMessage {
                Text(feedbackMessage)
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .semibold)
                    .foregroundStyle(Tokens.Colors.success)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("offline.feedback")
            }

            Button {
                feedbackMessage = nil
                Task { await store.refresh() }
            } label: {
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
            .foregroundStyle(Tokens.Colors.textPrimary)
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
        .foregroundStyle(Tokens.Colors.primary)
        .padding(.horizontal, Tokens.Spacing.sm)
        .padding(.vertical, 6)
        .background(Tokens.Colors.surfaceBlue, in: Capsule())
        .accessibilityElement(children: .combine)
    }

    private func metricColumn(value: String, label: String, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            Text(value)
                .designFont(Tokens.Typography.titleSize, relativeTo: .title2, weight: .bold)
                .foregroundStyle(Tokens.Colors.textPrimary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            Text(label)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(Tokens.Colors.textTertiary)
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
                .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
                .accessibilityIdentifier("offline.entries.list")
            }
        }
    }

    private func entryRow(_ entry: OfflineCacheEntry) -> some View {
        HStack(alignment: .center, spacing: Tokens.Spacing.sm) {
            Image(systemName: entry.kind.symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Tokens.Colors.primary)
                .frame(width: 40, height: 40)
                .background(Tokens.Colors.surfaceBlue, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                HStack(spacing: Tokens.Spacing.xs) {
                    Text(entry.title ?? entry.key)
                        .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                        .foregroundStyle(Tokens.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if entry.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Tokens.Colors.primary)
                            .accessibilityLabel("已固定")
                    }
                }

                Text("\(entry.kind.displayTitle) · \(OfflineContentPresentation.formatBytes(entry.byteSize)) · \(OfflineContentPresentation.formatDate(entry.updatedAt))")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.textTertiary)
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

    // MARK: - 区块 3：缓存管理（只清当前账号）

    private var managementSection: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            SpeakerSectionHeader(title: "缓存管理")

            VStack(spacing: 0) {
                Button(role: .destructive) {
                    showsClearConfirmation = true
                } label: {
                    HStack(spacing: Tokens.Spacing.sm) {
                        Image(systemName: "trash")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(presentation.canClear ? Tokens.Colors.error : Tokens.Colors.textSecondary)
                            .frame(width: 40, height: 40)
                            .background(
                                (presentation.canClear ? Tokens.Colors.error.opacity(0.12) : Tokens.Colors.border),
                                in: RoundedRectangle(cornerRadius: Tokens.Radius.button)
                            )
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                            Text("清空当前账号缓存")
                                .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                                .foregroundStyle(presentation.canClear ? Tokens.Colors.error : Tokens.Colors.textSecondary)
                            Text("仅删除本账号在本机的离线缓存文件，不影响其他账号")
                                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                                .foregroundStyle(Tokens.Colors.textTertiary)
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
                .disabled(!presentation.canClear)
                .accessibilityIdentifier("offline.clear")
            }
            .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        }
    }

    // MARK: - 底部口径说明

    private var scopeFooter: some View {
        Text(OfflineContentPresentation.scopeFooterText)
            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
            .foregroundStyle(Tokens.Colors.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Tokens.Spacing.xxs)
            .accessibilityIdentifier("offline.scopeFooter")
    }
}
