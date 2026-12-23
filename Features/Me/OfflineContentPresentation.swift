import Foundation

/// 「我的 → 离线内容」页面的纯逻辑呈现模型。
/// 把状态文案、字节格式化、分类汇总和按钮可用性从 SwiftUI 视图中抽离，
/// 便于在不启动界面的情况下进行 100% 确定性的 XCTest 单元测试。
struct OfflineContentPresentation: Equatable {
    /// 单个资源分类的汇总展示模型（如“课文正文 · 2 项 · 12.0 KB”）。
    struct KindSummary: Identifiable, Equatable {
        let kind: OfflineCacheResourceKind
        let title: String
        let symbol: String
        let count: Int
        let bytes: Int64
        let sizeText: String

        var id: String { kind.rawValue }
    }

    let isBound: Bool
    let isWorking: Bool
    let totalSizeText: String
    let entryCountText: String
    let pinnedCountText: String?
    let kindSummaries: [KindSummary]
    let entries: [OfflineCacheEntry]
    let statusNotice: String?
    let errorMessage: String?
    let lastUpdatedText: String?
    let lastClearedText: String?
    let canRefresh: Bool
    let canClear: Bool
    let emptyStateTitle: String
    let emptyStateMessage: String

    // O3 待同步闪卡评分呈现字段
    let pendingReviewCount: Int
    let failedReviewCount: Int
    let pendingReviewCountText: String
    let pendingReviewSubtitleText: String?
    let pendingReviewStatusText: String
    let isOnline: Bool
    let isSyncingReviews: Bool
    let isReviewQueueCorrupted: Bool
    let syncSummaryText: String?
    let syncErrorText: String?
    let lastSyncedText: String?
    let canSyncReviews: Bool
    let syncButtonTitle: String
    let clearProtectionNotice: String?

    /// 二次确认弹窗文案（明确说明只清空当前账号可再生只读缓存，绝不误删待同步闪卡评分，也不影响云端与其他账号）。
    static let clearConfirmationTitle = "清空当前账号缓存"
    static let clearConfirmationMessage = "将删除当前账号在本机保存的可重新下载离线缓存文件与清单，不会删除待同步的闪卡评分，也不会影响云端学习数据或其他账号的缓存。"
    static let clearSuccessMessage = "已清空当前账号的离线缓存"
    static let clearSuccessPreservingReviewsMessage = "已清空可重新下载的离线缓存，待同步闪卡评分已保留。"
    static let scopeFooterText = "离线缓存与待同步评分按服务器地址与登录账号物理隔离存储，不包含登录令牌、密码或 Cookie。闪卡离线评分联网后会自动幂等补传；AI 对话、语音转写、在线朗读与拼写判题仍需联网。"

    init(
        isBound: Bool,
        isWorking: Bool,
        manifest: OfflineCacheManifest,
        stats: OfflineStorageStats,
        isManifestCorrupted: Bool,
        errorMessage: String?,
        timeZone: TimeZone = .current,
        pendingReviewCount: Int = 0,
        failedReviewCount: Int = 0,
        isReviewQueueCorrupted: Bool = false,
        isSyncingReviews: Bool = false,
        isOnline: Bool = true,
        needsManualRetry: Bool = false,
        lastSyncSummary: String? = nil,
        lastSyncError: String? = nil,
        lastSyncedAt: Date? = nil
    ) {
        self.isBound = isBound
        self.isWorking = isWorking
        self.totalSizeText = Self.formatBytes(stats.totalBytes)
        self.entryCountText = "\(stats.entryCount) 项"
        self.pinnedCountText = stats.pinnedCount > 0 ? "已固定 \(stats.pinnedCount) 项" : nil
        self.entries = isBound ? manifest.sortedEntries : []
        self.errorMessage = errorMessage

        self.pendingReviewCount = max(0, pendingReviewCount)
        self.failedReviewCount = max(0, failedReviewCount)
        self.pendingReviewCountText = "\(self.pendingReviewCount) 条"
        self.pendingReviewSubtitleText = self.pendingReviewCount > 0 ? "待同步 \(self.pendingReviewCount) 条评分" : nil
        self.isOnline = isOnline
        self.isSyncingReviews = isSyncingReviews
        self.isReviewQueueCorrupted = isReviewQueueCorrupted
        self.syncSummaryText = lastSyncSummary
        self.syncErrorText = lastSyncError
        self.lastSyncedText = lastSyncedAt.map { "最近同步：\(Self.formatDate($0, timeZone: timeZone))" }

        if !isBound {
            self.pendingReviewStatusText = "当前账号未启用离线同步空间。"
        } else if isReviewQueueCorrupted {
            self.pendingReviewStatusText = "待同步评分文件已损坏，可先检查或清空损坏记录。"
        } else if isSyncingReviews {
            self.pendingReviewStatusText = "正在按顺序幂等补传本机暂存评分…"
        } else if self.pendingReviewCount == 0 {
            self.pendingReviewStatusText = "暂无待同步评分，离线练习的闪卡评分会在此显示。"
        } else if !isOnline {
            self.pendingReviewStatusText = "当前离线，联网后将自动补传；也可在恢复网络后手动同步。"
        } else if needsManualRetry || self.failedReviewCount > 0 {
            self.pendingReviewStatusText = "部分评分上次同步失败，已保留原请求编号，可点击重试。"
        } else {
            self.pendingReviewStatusText = "联网后会自动按顺序补传，也可点击下方按钮立即同步。"
        }

        self.canSyncReviews = isBound && self.pendingReviewCount > 0 && !isSyncingReviews
        if isSyncingReviews {
            self.syncButtonTitle = "正在同步…"
        } else if needsManualRetry || self.failedReviewCount > 0 {
            self.syncButtonTitle = "重试同步"
        } else {
            self.syncButtonTitle = "立即同步"
        }
        self.clearProtectionNotice = self.pendingReviewCount > 0
            ? "清空缓存仅删除可重新下载的内容，不会删除当前 \(self.pendingReviewCount) 条待同步闪卡评分。"
            : nil

        // 按固定枚举顺序生成非零分类汇总，避免字典遍历顺序不稳定导致界面抖动或测试失败。
        self.kindSummaries = OfflineCacheResourceKind.allCases.compactMap { kind in
            let count = stats.countsByKind[kind] ?? 0
            let bytes = stats.bytesByKind[kind] ?? 0
            guard count > 0 || bytes > 0 else { return nil }
            return KindSummary(
                kind: kind,
                title: kind.displayTitle,
                symbol: kind.symbol,
                count: count,
                bytes: bytes,
                sizeText: Self.formatBytes(bytes)
            )
        }

        if !isBound {
            self.statusNotice = nil
        } else if isManifestCorrupted {
            self.statusNotice = "离线清单已损坏或版本不兼容，请清空当前账号缓存后重新建立。"
        } else if stats.orphanFileCount > 0 && stats.missingPayloadCount > 0 {
            self.statusNotice = "检测到 \(stats.orphanFileCount) 个未登记文件与 \(stats.missingPayloadCount) 条缺失记录，可清空当前账号缓存释放空间。"
        } else if stats.orphanFileCount > 0 {
            self.statusNotice = "检测到 \(stats.orphanFileCount) 个未登记磁盘文件，已计入本机总占用，可清空当前账号缓存释放空间。"
        } else if stats.missingPayloadCount > 0 {
            self.statusNotice = "检测到 \(stats.missingPayloadCount) 条缓存记录对应的本地文件已缺失，已从有效列表中排除。"
        } else {
            self.statusNotice = nil
        }

        self.lastUpdatedText = stats.lastUpdatedAt.map { "最近更新：\(Self.formatDate($0, timeZone: timeZone))" }
        self.lastClearedText = stats.lastClearedAt.map { "最近清空：\(Self.formatDate($0, timeZone: timeZone))" }

        self.canRefresh = isBound && !isWorking
        // 仅当账号已绑定、未在执行任务，且存在可清理的只读缓存/孤儿文件/损坏清单时允许清空；
        // 受保护的待同步评分文件（pending-reviews.json）不计入可清理缓存，避免误删或按钮常亮无法清空。
        self.canClear = isBound && !isWorking && (stats.hasClearableCache || isManifestCorrupted)

        if isBound {
            self.emptyStateTitle = "暂无已缓存内容"
            self.emptyStateMessage = "打开过的课文正文、音频与闪卡快照会自动缓存到本机，断网时可直接读听和继续练习。本页只展示真实落盘的缓存内容，不包含最近浏览历史。"
        } else {
            self.emptyStateTitle = "尚未启用当前账号离线空间"
            self.emptyStateMessage = "尚未确认当前账号的离线缓存归属，请重新登录后启用本账号的独立离线空间。"
        }
    }

    /// 从真实 `OfflineCacheStore`、可选 `OfflineReviewQueueStore` 与 `OfflineReviewSyncCoordinator` 生成呈现快照。
    @MainActor
    init(
        store: OfflineCacheStore,
        reviewQueue: OfflineReviewQueueStore? = nil,
        syncCoordinator: OfflineReviewSyncCoordinator? = nil,
        timeZone: TimeZone = .current
    ) {
        self.init(
            isBound: store.isBound,
            isWorking: store.isWorking,
            manifest: store.manifest,
            stats: store.stats,
            isManifestCorrupted: store.isManifestCorrupted,
            errorMessage: store.errorMessage,
            timeZone: timeZone,
            pendingReviewCount: reviewQueue?.pendingCount ?? 0,
            failedReviewCount: reviewQueue?.failedCount ?? 0,
            isReviewQueueCorrupted: reviewQueue?.isCorrupted ?? false,
            isSyncingReviews: syncCoordinator?.isSyncing ?? false,
            isOnline: syncCoordinator?.isOnline ?? true,
            needsManualRetry: syncCoordinator?.needsManualRetry ?? false,
            lastSyncSummary: syncCoordinator?.lastSyncSummary,
            lastSyncError: syncCoordinator?.lastSyncError ?? reviewQueue?.errorMessage,
            lastSyncedAt: syncCoordinator?.lastSyncedAt
        )
    }

    /// 确定性的字节容量格式化函数（1024 进制，不依赖系统 Locale 词表），
    /// 确保在中文/英文模拟器和真机上展示与单元测试结果完全一致。
    static func formatBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 B" }
        let kb: Double = 1024
        let mb: Double = kb * 1024
        let gb: Double = mb * 1024
        let value = Double(bytes)

        if bytes < 1024 {
            return "\(bytes) B"
        } else if value < mb {
            return String(format: "%.1f KB", value / kb)
        } else if value < gb {
            return String(format: "%.1f MB", value / mb)
        } else {
            return String(format: "%.2f GB", value / gb)
        }
    }

    /// 将时间格式化为简明可读的 `yyyy-MM-dd HH:mm` 字符串。
    static func formatDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
