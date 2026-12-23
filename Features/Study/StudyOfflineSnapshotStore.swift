import Foundation

/// 单个词条的只读离线学习快照（合并 `StudyWord` 与 `StudyPreview`，用于断网继续翻面和四档评分）。
struct CachedStudyCardSnapshot: Codable, Equatable, Sendable {
    let word: StudyWord
    let preview: StudyPreview
    let cachedAt: Date
    var lastAccessedAt: Date
}

/// 聚合闪卡词条离线包：统一存放在 `OfflineCacheStore` 的单个逻辑键 `study:cards-bundle` 下，
/// 避免一词一文件造成数百条碎片记录刷屏「我的 → 离线内容」页和频繁重写 `manifest.json`。
struct CachedStudyCardsBundle: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let updatedAt: Date
    var cards: [String: CachedStudyCardSnapshot]

    static let empty = CachedStudyCardsBundle(
        schemaVersion: currentSchemaVersion,
        updatedAt: Date(timeIntervalSince1970: 0),
        cards: [:]
    )
}

/// 单个学习范围（`all` / `due`）的队列离线快照。
struct CachedStudyQueueSnapshot: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let cachedAt: Date
    let queue: StudyQueue
}

/// 闪卡只读离线快照仓储：
/// 1. 复⽤ O1 `OfflineCacheStore` 的 `.studySnapshot` 分类、账号隔离与双代次门禁（`OfflineCacheWriteToken`）；
/// 2. 采用 3 个聚合逻辑键：`study:queue:all`、`study:queue:due`、`study:cards-bundle`；
/// 3. `study:cards-bundle` 强制执行软上限（最多 200 词、体积不超过 2 MiB），优先淘汰不在当前队列快照中的最旧词条；
/// 4. 练习期间可通过 `acquireStudyPin()` 临时固定上述 3 个键，防止大课文音频 LRU 淘汰误删正在刷的闪卡快照；
/// 5. 某词在线评分成功、离线暂存或补传冲突后，立刻失效本地旧预览与队列条目，杜绝拿过期 `expectedVersion` 反复刷同词。
@MainActor
final class StudyOfflineSnapshotStore {
    /// 今日学习队列快照键。
    static let queueAllKey = "study:queue:all"
    /// 到期复习队列快照键。
    static let queueDueKey = "study:queue:due"
    /// 闪卡详情与 FSRS 预览聚合快照键。
    static let cardsBundleKey = "study:cards-bundle"

    /// 聚合词条包软上限：最多缓存 200 张词卡（覆盖 `queue 100 + due 100`）。
    nonisolated static let defaultMaxCachedCards = 200
    /// 聚合词条包体积软上限：2 MiB（实际 200 词通常仅 150~250 KiB）。
    nonisolated static let defaultMaxBundleBytes = 2 * 1024 * 1024

    let cacheStore: OfflineCacheStore
    private let maxCachedCards: Int
    private let maxBundleBytes: Int
    private let now: @Sendable () -> Date

    init(
        cacheStore: OfflineCacheStore,
        maxCachedCards: Int = StudyOfflineSnapshotStore.defaultMaxCachedCards,
        maxBundleBytes: Int = StudyOfflineSnapshotStore.defaultMaxBundleBytes,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.cacheStore = cacheStore
        self.maxCachedCards = max(1, maxCachedCards)
        self.maxBundleBytes = max(1024, maxBundleBytes)
        self.now = now
    }

    /// 根据学习范围返回对应的队列快照逻辑键。
    static func queueKey(for scope: StudyModel.Scope) -> String {
        scope == .due ? queueDueKey : queueAllKey
    }

    /// 捕获发起网络请求前的双代次写穿令牌；未绑定账号时返回 `nil`。
    func captureWriteToken() -> OfflineCacheWriteToken? {
        cacheStore.captureWriteToken()
    }

    /// 申请学习页活跃练习期 pin 租约，防止大课文音频写入触发 LRU 误删正在练习的闪卡快照。
    func acquireStudyPin() -> OfflineCachePinLease {
        cacheStore.acquireActivePin(forKeys: [
            Self.queueAllKey,
            Self.queueDueKey,
            Self.cardsBundleKey
        ])
    }

    /// 将在线拉取到的学习队列写穿到本机离线快照。
    func saveQueue(
        _ queue: StudyQueue,
        scope: StudyModel.Scope,
        token: OfflineCacheWriteToken
    ) async {
        let snapshot = CachedStudyQueueSnapshot(
            schemaVersion: CachedStudyQueueSnapshot.currentSchemaVersion,
            cachedAt: now(),
            queue: queue
        )
        guard let data = try? OfflineCacheManifest.makeEncoder().encode(snapshot) else { return }
        let title = scope == .due ? "到期复习队列快照（\(queue.items.count) 词）" : "今日学习队列快照（\(queue.items.count) 词）"
        _ = try? await cacheStore.storePayload(
            data,
            key: Self.queueKey(for: scope),
            kind: .studySnapshot,
            fileExtension: "json",
            title: title,
            generation: token.generation,
            clearGeneration: token.clearGeneration
        )
    }

    /// 读取指定学习范围的离线队列快照；若文件损坏或版本不兼容，自动自愈清理并返回 `nil`。
    func loadQueue(scope: StudyModel.Scope) async -> StudyQueue? {
        let key = Self.queueKey(for: scope)
        let targetGeneration = cacheStore.generation
        let capturedClearGeneration = cacheStore.clearGeneration
        guard let (_, fileURL) = await cacheStore.readEntry(
            forKey: key,
            generation: targetGeneration,
            selfHealCorrupted: true
        ) else {
            return nil
        }

        guard let data = try? Data(contentsOf: fileURL),
              !data.isEmpty,
              let decoded = try? OfflineCacheManifest.makeDecoder().decode(CachedStudyQueueSnapshot.self, from: data),
              decoded.schemaVersion == CachedStudyQueueSnapshot.currentSchemaVersion else {
            await cacheStore.invalidateEntry(
                forKey: key,
                generation: targetGeneration,
                clearGeneration: capturedClearGeneration
            )
            return nil
        }
        return decoded.queue
    }

    /// 批量合并写入词条详情与预览快照，并严格执行 200 词与 2 MiB 软上限裁剪。
    /// - Parameters:
    ///   - snapshots: 要写入的 `(word, preview)` 数组。
    ///   - protectedWordIDs: 当前活跃队列中的词条 ID，裁剪时优先保留这些词条。
    ///   - token: 发起请求前捕获的双代次令牌，防止切号或清空缓存后的迟到写回。
    func upsertCardSnapshots(
        _ snapshots: [(word: StudyWord, preview: StudyPreview)],
        protectedWordIDs: Set<String> = [],
        token: OfflineCacheWriteToken
    ) async {
        guard !snapshots.isEmpty else { return }
        guard cacheStore.isBound,
              cacheStore.generation == token.generation,
              cacheStore.clearGeneration == token.clearGeneration else {
            return
        }

        var cards = await loadCardsBundle(expectedGeneration: token.generation)
        guard cacheStore.generation == token.generation,
              cacheStore.clearGeneration == token.clearGeneration else {
            return
        }

        let timestamp = now()
        var newlyInsertedIDs = Set<String>()
        for item in snapshots {
            newlyInsertedIDs.insert(item.word.id)
            cards[item.word.id] = CachedStudyCardSnapshot(
                word: item.word,
                preview: item.preview,
                cachedAt: timestamp,
                lastAccessedAt: timestamp
            )
        }

        let protected = protectedWordIDs.union(newlyInsertedIDs)
        pruneCards(&cards, protectedWordIDs: protected)
        await persistCardsBundle(cards, protectedWordIDs: protected, token: token)
    }

    /// 读取全部已缓存的词条快照映射；若聚合文件损坏则自动自愈清理并返回空字典。
    func loadCardsBundle(expectedGeneration: UUID? = nil) async -> [String: CachedStudyCardSnapshot] {
        let targetGeneration = expectedGeneration ?? cacheStore.generation
        let capturedClearGeneration = cacheStore.clearGeneration
        guard let (_, fileURL) = await cacheStore.readEntry(
            forKey: Self.cardsBundleKey,
            generation: targetGeneration,
            selfHealCorrupted: true
        ) else {
            return [:]
        }

        guard let data = try? Data(contentsOf: fileURL),
              !data.isEmpty,
              let decoded = try? OfflineCacheManifest.makeDecoder().decode(CachedStudyCardsBundle.self, from: data),
              decoded.schemaVersion == CachedStudyCardsBundle.currentSchemaVersion else {
            await cacheStore.invalidateEntry(
                forKey: Self.cardsBundleKey,
                generation: targetGeneration,
                clearGeneration: capturedClearGeneration
            )
            return [:]
        }
        return decoded.cards
    }

    /// 读取单个词条的完整离线快照（同时包含 `word` 与 `preview`）。
    func loadCardSnapshot(wordId: String) async -> CachedStudyCardSnapshot? {
        let bundle = await loadCardsBundle()
        return bundle[wordId]
    }

    /// 查询本机已缓存词条的 `preview.version`，供后台预拉判断是否已经新鲜无需重拉。
    func cachedPreviewVersion(wordId: String) async -> Int64? {
        await loadCardSnapshot(wordId: wordId)?.preview.version
    }

    /// 失效单个词条的本地离线快照与队列中的旧记录：
    /// 在线评分成功、离线暂存评分、联网补传成功或永久冲突出队后立即调用，防止断网用旧 `expectedVersion` 再次刷同一张卡。
    func invalidateCard(wordId: String, token: OfflineCacheWriteToken? = nil) async {
        guard let writeToken = token ?? captureWriteToken() else { return }
        guard cacheStore.generation == writeToken.generation,
              cacheStore.clearGeneration == writeToken.clearGeneration else {
            return
        }

        // 1. 从聚合词条快照包中移除该词。
        var cards = await loadCardsBundle(expectedGeneration: writeToken.generation)
        if cards.removeValue(forKey: wordId) != nil {
            if cards.isEmpty {
                await cacheStore.invalidateEntry(
                    forKey: Self.cardsBundleKey,
                    generation: writeToken.generation,
                    clearGeneration: writeToken.clearGeneration
                )
            } else {
                await persistCardsBundle(cards, protectedWordIDs: [], token: writeToken)
            }
        }

        // 2. 同步从两个范围的队列快照中移除该词，防止断网重进学习页再次展示已评分卡片。
        for scope in StudyModel.Scope.allCases {
            guard cacheStore.generation == writeToken.generation,
                  cacheStore.clearGeneration == writeToken.clearGeneration else {
                return
            }
            if let cachedQueue = await loadQueue(scope: scope),
               cachedQueue.items.contains(where: { $0.wordId == wordId }) {
                let filteredItems = cachedQueue.items.filter { $0.wordId != wordId }
                let updatedQueue = StudyQueue(
                    items: filteredItems,
                    localDate: cachedQueue.localDate,
                    timezone: cachedQueue.timezone,
                    newWordsUsed: cachedQueue.newWordsUsed,
                    dailyNewLimit: cachedQueue.dailyNewLimit,
                    schedulingEnabled: cachedQueue.schedulingEnabled
                )
                await saveQueue(updatedQueue, scope: scope, token: writeToken)
            }
        }
    }

    /// 失效两个范围的队列快照（例如大批量补传收敛后强制下次在线拉取最新服务端队列）。
    func invalidateQueues(token: OfflineCacheWriteToken? = nil) async {
        guard let writeToken = token ?? captureWriteToken() else { return }
        await cacheStore.invalidateEntry(
            forKey: Self.queueAllKey,
            generation: writeToken.generation,
            clearGeneration: writeToken.clearGeneration
        )
        await cacheStore.invalidateEntry(
            forKey: Self.queueDueKey,
            generation: writeToken.generation,
            clearGeneration: writeToken.clearGeneration
        )
    }

    // MARK: - 私有裁剪与编码辅助

    /// 按条数软上限（200 词）裁剪：优先淘汰不在活跃队列快照中的最旧词条。
    private func pruneCards(
        _ cards: inout [String: CachedStudyCardSnapshot],
        protectedWordIDs: Set<String>
    ) {
        guard cards.count > maxCachedCards else { return }
        let sortedVictimIDs = sortedEvictionCandidateIDs(cards: cards, protectedWordIDs: protectedWordIDs)
        var overflow = cards.count - maxCachedCards
        for id in sortedVictimIDs where overflow > 0 {
            cards.removeValue(forKey: id)
            overflow -= 1
        }
    }

    /// 编码并按 2 MiB 软上限自适应裁剪后写入 `OfflineCacheStore`。
    private func persistCardsBundle(
        _ initialCards: [String: CachedStudyCardSnapshot],
        protectedWordIDs: Set<String>,
        token: OfflineCacheWriteToken
    ) async {
        var cards = initialCards
        let encoder = OfflineCacheManifest.makeEncoder()
        let timestamp = now()

        var encodedData: Data?
        while !cards.isEmpty {
            let bundle = CachedStudyCardsBundle(
                schemaVersion: CachedStudyCardsBundle.currentSchemaVersion,
                updatedAt: timestamp,
                cards: cards
            )
            guard let data = try? encoder.encode(bundle) else { return }
            if data.count <= maxBundleBytes || cards.count <= 1 {
                encodedData = data
                break
            }
            // 超过体积上限：按最旧优先淘汰一批，直至落回 2 MiB 以内。
            let victims = sortedEvictionCandidateIDs(cards: cards, protectedWordIDs: protectedWordIDs)
            guard let victim = victims.first else {
                encodedData = data
                break
            }
            cards.removeValue(forKey: victim)
        }

        guard let finalData = encodedData, !cards.isEmpty else { return }
        _ = try? await cacheStore.storePayload(
            finalData,
            key: Self.cardsBundleKey,
            kind: .studySnapshot,
            fileExtension: "json",
            title: "闪卡词条离线包（\(cards.count) 词）",
            generation: token.generation,
            clearGeneration: token.clearGeneration
        )
    }

    /// 确定性淘汰顺序：先淘汰不在 `protectedWordIDs` 中的条目，再按 `lastAccessedAt` / `cachedAt` / `wordId` 升序排列。
    private func sortedEvictionCandidateIDs(
        cards: [String: CachedStudyCardSnapshot],
        protectedWordIDs: Set<String>
    ) -> [String] {
        cards.values
            .sorted { lhs, rhs in
                let lhsProtected = protectedWordIDs.contains(lhs.word.id)
                let rhsProtected = protectedWordIDs.contains(rhs.word.id)
                if lhsProtected != rhsProtected {
                    return !lhsProtected
                }
                if lhs.lastAccessedAt != rhs.lastAccessedAt {
                    return lhs.lastAccessedAt < rhs.lastAccessedAt
                }
                if lhs.cachedAt != rhs.cachedAt {
                    return lhs.cachedAt < rhs.cachedAt
                }
                return lhs.word.id < rhs.word.id
            }
            .map(\.word.id)
    }
}
