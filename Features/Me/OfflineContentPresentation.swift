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

    /// 二次确认弹窗文案（明确说明只清空当前账号且不影响云端与其他账号）。
    static let clearConfirmationTitle = "清空当前账号缓存"
    static let clearConfirmationMessage = "将删除当前账号在本机保存的全部离线缓存文件与清单，不会影响云端学习数据，也不会清除其他账号的缓存。"
    static let clearSuccessMessage = "已清空当前账号的离线缓存"
    static let scopeFooterText = "离线缓存按服务器地址与登录账号物理隔离存储，不包含登录令牌、密码或 Cookie。AI 对话、语音转写、在线朗读与学习进度写入仍需联网。"

    init(
        isBound: Bool,
        isWorking: Bool,
        manifest: OfflineCacheManifest,
        stats: OfflineStorageStats,
        isManifestCorrupted: Bool,
        errorMessage: String?,
        timeZone: TimeZone = .current
    ) {
        self.isBound = isBound
        self.isWorking = isWorking
        self.totalSizeText = Self.formatBytes(stats.totalBytes)
        self.entryCountText = "\(stats.entryCount) 项"
        self.pinnedCountText = stats.pinnedCount > 0 ? "已固定 \(stats.pinnedCount) 项" : nil
        self.entries = isBound ? manifest.sortedEntries : []
        self.errorMessage = errorMessage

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
        // 仅当账号已绑定、未在执行任务，且磁盘确有文件/孤儿文件/损坏清单或缺失记录时允许清空。
        self.canClear = isBound && !isWorking && (!stats.isEmpty || isManifestCorrupted || stats.missingPayloadCount > 0)

        if isBound {
            self.emptyStateTitle = "暂无已缓存内容"
            self.emptyStateMessage = "当前版本已完成本账号离线缓存基础，课文正文与音频等离线写入将在后续版本开放。本页只展示真实落盘的缓存内容，不包含最近浏览历史。"
        } else {
            self.emptyStateTitle = "尚未启用当前账号离线空间"
            self.emptyStateMessage = "尚未确认当前账号的离线缓存归属，请重新登录后启用本账号的独立离线空间。"
        }
    }

    /// 从真实 `OfflineCacheStore` 状态生成当前页面的只读呈现快照。
    @MainActor
    init(store: OfflineCacheStore, timeZone: TimeZone = .current) {
        self.init(
            isBound: store.isBound,
            isWorking: store.isWorking,
            manifest: store.manifest,
            stats: store.stats,
            isManifestCorrupted: store.isManifestCorrupted,
            errorMessage: store.errorMessage,
            timeZone: timeZone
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
