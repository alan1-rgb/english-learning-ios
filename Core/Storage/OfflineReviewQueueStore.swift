import Combine
import Foundation

/// 离线评分队列记录所属的学习模式。
/// O3 阶段只对 `.flashcard` 开放离线暂存与补传，同时预留 `.spelling` 枚举值，
/// 未来若扩展离线拼写队列，无需改动落盘 schemaVersion 即可向后兼容。
enum OfflineReviewMode: String, Codable, Equatable, Sendable {
    case flashcard
    case spelling
}

/// 单条离线评分记录的同步状态。
/// - `pending`: 尚未尝试上传，或已被用户手动重置等待立即补传；
/// - `failedRetryable`: 遭遇可重试错误（断网、5xx、429 等），保留原幂等键等待退避后或手动重试。
enum OfflineReviewRecordStatus: String, Codable, Equatable, Sendable {
    case pending
    case failedRetryable
}

/// 持久化到 `<accountDir>/pending-reviews.json` 的单条待同步评分记录。
///
/// 关键约束：
/// 1. `idempotencyKey` 在首次入队时冻结，跨重试、跨杀进程重启绝不变更，确保联网补传严格幂等；
/// 2. 仅保存当前账号的摘要（`originDigest` / `accountDigest`）与业务评分参数，绝不落盘 token、密码或明文用户名；
/// 3. `answer` 字段供未来拼写离线模式扩展预留，O3 闪卡模式下固定为 `nil`。
struct OfflineReviewRecord: Codable, Equatable, Identifiable, Sendable {
    let idempotencyKey: UUID
    let originDigest: String
    let accountDigest: String
    let mode: OfflineReviewMode
    let wordId: String
    let wordText: String
    let expectedVersion: Int64
    let rating: StudyRating
    let answer: String?
    let createdAt: Date
    var status: OfflineReviewRecordStatus
    var attemptCount: Int
    var lastAttemptAt: Date?
    var nextRetryAt: Date?
    var lastErrorMessage: String?

    var id: UUID { idempotencyKey }

    /// 构造直接发送给 `POST /api/v1/reviews` 的正式请求体，保持与在线提交完全一致的字段与版本号。
    var reviewRequest: StudyReviewRequest {
        StudyReviewRequest(
            wordId: wordId,
            expectedVersion: expectedVersion,
            rating: rating
        )
    }

    init(
        idempotencyKey: UUID = UUID(),
        originDigest: String,
        accountDigest: String,
        mode: OfflineReviewMode = .flashcard,
        wordId: String,
        wordText: String,
        expectedVersion: Int64,
        rating: StudyRating,
        answer: String? = nil,
        createdAt: Date,
        status: OfflineReviewRecordStatus = .pending,
        attemptCount: Int = 0,
        lastAttemptAt: Date? = nil,
        nextRetryAt: Date? = nil,
        lastErrorMessage: String? = nil
    ) {
        self.idempotencyKey = idempotencyKey
        self.originDigest = originDigest
        self.accountDigest = accountDigest
        self.mode = mode
        self.wordId = wordId
        self.wordText = wordText
        self.expectedVersion = expectedVersion
        self.rating = rating
        self.answer = answer
        self.createdAt = createdAt
        self.status = status
        self.attemptCount = attemptCount
        self.lastAttemptAt = lastAttemptAt
        self.nextRetryAt = nextRetryAt
        self.lastErrorMessage = lastErrorMessage
    }
}

/// 版本化的 `pending-reviews.json` 磁盘根结构。
/// 当未来字段结构需要非兼容变更时可递增 `currentSchemaVersion`，旧文件可安全降级而非崩溃。
struct OfflineReviewQueuePayload: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let updatedAt: Date
    let records: [OfflineReviewRecord]
}

/// 离线评分队列操作可能抛出的结构化错误。
enum OfflineReviewQueueError: Error, Equatable, Sendable {
    /// 当前未绑定账号身份，严禁写盘。
    case unbound
    /// 账号会话代次已变化（登出或切号），拒绝迟到写入。
    case staleGeneration
    /// 路径未通过安全边界或软链校验。
    case invalidPath
    /// 已达到单账号待同步硬上限（500 条），拒绝静默丢弃旧记录。
    case queueFull(limit: Int)
    /// 底层磁盘读写失败。
    case ioFailure(String)
}

extension OfflineReviewQueueError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .unbound:
            return "当前账号尚未启用离线空间，无法暂存评分。"
        case .staleGeneration:
            return "账号状态已变更，本次离线评分操作已取消。"
        case .invalidPath:
            return "离线评分存储路径校验失败。"
        case .queueFull(let limit):
            return "待同步评分已达上限（\(limit) 条），请先联网同步后再继续离线练习。"
        case .ioFailure(let reason):
            return reason
        }
    }
}

/// 线程安全的代次守卫盒：防止换账号或退出登录后，后台磁盘任务把旧账号队列写错位置。
private final class OfflineReviewQueueGenerationGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var currentGeneration: UUID

    init(generation: UUID) {
        self.currentGeneration = generation
    }

    func update(_ generation: UUID) {
        lock.lock()
        currentGeneration = generation
        lock.unlock()
    }

    func matches(_ generation: UUID) -> Bool {
        lock.lock()
        let match = (currentGeneration == generation)
        lock.unlock()
        return match
    }
}

/// 后台磁盘读取结果。
private struct OfflineReviewQueueLoadResult: Sendable {
    let records: [OfflineReviewRecord]
    let isCorrupted: Bool
}

/// 专用串行后台磁盘执行器：
/// 所有 `pending-reviews.json` 的读取、原子写盘与空队列删除都在此串行执行，避免并发写覆盖与主线程卡顿。
private actor OfflineReviewQueueDiskWorker {
    private let generationGuard: OfflineReviewQueueGenerationGuard
    private let now: @Sendable () -> Date

    init(
        generationGuard: OfflineReviewQueueGenerationGuard,
        now: @escaping @Sendable () -> Date
    ) {
        self.generationGuard = generationGuard
        self.now = now
    }

    /// 读取并核验 `<accountDir>/pending-reviews.json`。
    /// - 文件不存在：返回空数组且健康；
    /// - 文件损坏、为软链或 `schemaVersion` 不匹配：安全降级返回空数组并标记 `isCorrupted = true`。
    func load(
        accountDirectory: URL,
        expectedOriginDigest: String,
        expectedAccountDigest: String,
        expectedGeneration: UUID
    ) throws -> OfflineReviewQueueLoadResult {
        guard generationGuard.matches(expectedGeneration) else {
            throw OfflineReviewQueueError.staleGeneration
        }

        let fileManager = FileManager.default
        let rawCandidate = accountDirectory.appendingPathComponent(
            OfflineCachePathPolicy.pendingReviewsFileName,
            isDirectory: false
        )
        // 如果文件本身是符号链接，直接拒绝读取并标记损坏，杜绝软链越界读取。
        if OfflineCachePathPolicy.isSymbolicLink(at: rawCandidate) {
            return OfflineReviewQueueLoadResult(records: [], isCorrupted: true)
        }
        guard let safeURL = OfflineCachePathPolicy.resolveSafeMetadataFileURL(
            fileName: OfflineCachePathPolicy.pendingReviewsFileName,
            in: accountDirectory
        ) else {
            return OfflineReviewQueueLoadResult(records: [], isCorrupted: true)
        }

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: safeURL.path, isDirectory: &isDirectory) else {
            return OfflineReviewQueueLoadResult(records: [], isCorrupted: false)
        }
        guard !isDirectory.boolValue else {
            return OfflineReviewQueueLoadResult(records: [], isCorrupted: true)
        }

        guard let data = try? Data(contentsOf: safeURL),
              !data.isEmpty,
              let payload = try? OfflineCacheManifest.makeDecoder().decode(OfflineReviewQueuePayload.self, from: data),
              payload.schemaVersion == OfflineReviewQueuePayload.currentSchemaVersion else {
            return OfflineReviewQueueLoadResult(records: [], isCorrupted: true)
        }

        // 二次防御：只保留属于当前 origin 与账号摘要的记录，即使磁盘被人为拷贝也绝不跨账号提交。
        let filtered = payload.records.filter { record in
            record.originDigest == expectedOriginDigest && record.accountDigest == expectedAccountDigest
        }
        return OfflineReviewQueueLoadResult(records: filtered, isCorrupted: false)
    }

    /// 原子保存队列到 `<accountDir>/pending-reviews.json`；
    /// 当队列为空时自动移除该文件，使后续「清空当前账号缓存」可将无待同步数据的账号目录精确归零为 `0 B`。
    func save(
        records: [OfflineReviewRecord],
        rootDirectory: URL,
        accountDirectory: URL,
        expectedGeneration: UUID
    ) throws {
        guard generationGuard.matches(expectedGeneration) else {
            throw OfflineReviewQueueError.staleGeneration
        }

        let fileManager = FileManager.default
        if records.isEmpty {
            if let safeURL = OfflineCachePathPolicy.resolveSafeMetadataFileURL(
                fileName: OfflineCachePathPolicy.pendingReviewsFileName,
                in: accountDirectory
            ), fileManager.fileExists(atPath: safeURL.path) {
                do {
                    try fileManager.removeItem(at: safeURL)
                } catch {
                    throw OfflineReviewQueueError.ioFailure("清理空的待同步评分文件失败：\(error.localizedDescription)")
                }
            }
            return
        }

        // 确保根目录与账号目录存在并排除 iCloud/iTunes 备份（复用 O1 策略）。
        try ensureExcludedDirectoryExists(rootDirectory, fileManager: fileManager)
        try ensureExcludedDirectoryExists(accountDirectory, fileManager: fileManager)

        guard let safeURL = OfflineCachePathPolicy.resolveSafeMetadataFileURL(
            fileName: OfflineCachePathPolicy.pendingReviewsFileName,
            in: accountDirectory
        ) else {
            throw OfflineReviewQueueError.invalidPath
        }

        guard generationGuard.matches(expectedGeneration) else {
            throw OfflineReviewQueueError.staleGeneration
        }

        let payload = OfflineReviewQueuePayload(
            schemaVersion: OfflineReviewQueuePayload.currentSchemaVersion,
            updatedAt: now(),
            records: records
        )
        do {
            let data = try OfflineCacheManifest.makeEncoder().encode(payload)
            try data.write(to: safeURL, options: [.atomic])
        } catch {
            throw OfflineReviewQueueError.ioFailure("保存待同步评分队列失败：\(error.localizedDescription)")
        }
    }

    /// 强制删除当前账号的 `pending-reviews.json`（用于用户显式放弃队列或修复损坏文件）。
    func deleteQueueFile(
        accountDirectory: URL,
        expectedGeneration: UUID
    ) throws {
        guard generationGuard.matches(expectedGeneration) else {
            throw OfflineReviewQueueError.staleGeneration
        }
        let fileManager = FileManager.default
        let rawCandidate = accountDirectory.appendingPathComponent(
            OfflineCachePathPolicy.pendingReviewsFileName,
            isDirectory: false
        )
        // 如果存在恶意软链，仅删除软链自身而不跟随目标。
        if OfflineCachePathPolicy.isSymbolicLink(at: rawCandidate) {
            try? fileManager.removeItem(at: rawCandidate)
            return
        }
        guard let safeURL = OfflineCachePathPolicy.resolveSafeMetadataFileURL(
            fileName: OfflineCachePathPolicy.pendingReviewsFileName,
            in: accountDirectory
        ) else {
            throw OfflineReviewQueueError.invalidPath
        }
        if fileManager.fileExists(atPath: safeURL.path) {
            do {
                try fileManager.removeItem(at: safeURL)
            } catch {
                throw OfflineReviewQueueError.ioFailure("清除待同步评分队列失败：\(error.localizedDescription)")
            }
        }
    }

    private func ensureExcludedDirectoryExists(_ directory: URL, fileManager: FileManager) throws {
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableURL = directory
            try? mutableURL.setResourceValues(values)
        } catch {
            throw OfflineReviewQueueError.ioFailure("创建离线评分目录失败：\(error.localizedDescription)")
        }
    }
}

/// 当前账号的待同步离线评分队列仓储（O3 核心存储层）。
///
/// 设计要点：
/// 1. 严格绑定并复用同一个 `OfflineCacheStore` 的账号目录与 `generation` 生命周期，绝不另建平行目录；
/// 2. 物理文件 `<accountDir>/pending-reviews.json` 已在 `OfflineCacheStore` 登记为受控元数据，不计为孤儿且永不参与 LRU 淘汰；
/// 3. 单账号硬上限 500 条，达上限明确报错并拒绝静默丢弃旧记录；同 `wordId` 自动去重防止重复入队；
/// 4. 登出或 401 触发 `reset()` 时仅清空内存并刷新代次，完整保留磁盘队列，原账号重登调用 `syncAccountBinding()` 自动恢复。
@MainActor
final class OfflineReviewQueueStore: ObservableObject {
    /// 单账号待同步评分条数硬上限；达到上限时拒绝新增并提示用户先联网同步，绝不静默丢弃旧记录。
    nonisolated static let maxPendingCount = 500

    /// 按 FIFO 顺序排列的当前账号待同步评分记录列表。
    @Published private(set) var items: [OfflineReviewRecord] = []
    /// 待同步总条数（与 `items.count` 严格同步，便于 UI 订阅）。
    @Published private(set) var pendingCount: Int = 0
    /// 已尝试上传但暂时失败（可重试）的条数。
    @Published private(set) var failedCount: Int = 0
    /// 当前是否已绑定有效账号空间。
    @Published private(set) var isBound: Bool = false
    /// 磁盘 `pending-reviews.json` 是否损坏或版本不兼容。
    @Published private(set) var isCorrupted: Bool = false
    /// 最近一次队列操作错误提示（如队列满 500 条或写入失败）。
    @Published private(set) var errorMessage: String?

    /// 绑定的只读离线缓存仓库：共用同一套账号身份校验与目录策略。
    let offlineCache: OfflineCacheStore
    private let now: @Sendable () -> Date
    private let generationGuard: OfflineReviewQueueGenerationGuard
    private let worker: OfflineReviewQueueDiskWorker

    /// 当前队列所绑定的 `offlineCache.generation`；每次切号或解绑同步刷新。
    private(set) var boundGeneration: UUID
    private var activeLoadTask: Task<Void, Never>?
    private var hasCompletedInitialLoadForGeneration = false

    init(
        offlineCache: OfflineCacheStore,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.offlineCache = offlineCache
        self.now = now
        let initialGeneration = offlineCache.generation
        self.boundGeneration = initialGeneration
        let guardBox = OfflineReviewQueueGenerationGuard(generation: initialGeneration)
        self.generationGuard = guardBox
        self.worker = OfflineReviewQueueDiskWorker(generationGuard: guardBox, now: now)
        self.isBound = offlineCache.isBound

        if offlineCache.isBound {
            syncAccountBinding()
        }
    }

    /// 当前待同步队列中所有词条 ID 集合，供闪卡队列加载和断网回落时剔除已暂存的卡片。
    var queuedWordIDs: Set<String> {
        Set(items.map(\.wordId))
    }

    /// 判断指定 `wordId` 是否已有待同步评分记录。
    func contains(wordId: String) -> Bool {
        items.contains { $0.wordId == wordId }
    }

    /// 按 `idempotencyKey` 查询单条待同步记录。
    func record(for idempotencyKey: UUID) -> OfflineReviewRecord? {
        items.first { $0.idempotencyKey == idempotencyKey }
    }

    /// 同步对齐 `offlineCache` 的最新账号绑定状态（由 `AuthSession` 在 `activate` / `restore` 后立即调用）。
    /// 同步刷新代次、清空上一账号的内存记录，并启动当前账号的异步磁盘恢复任务。
    func syncAccountBinding() {
        activeLoadTask?.cancel()
        activeLoadTask = nil

        let targetGeneration = offlineCache.generation
        boundGeneration = targetGeneration
        generationGuard.update(targetGeneration)
        hasCompletedInitialLoadForGeneration = false

        isBound = offlineCache.isBound
        applyItems([])
        isCorrupted = false
        errorMessage = nil

        guard offlineCache.isBound else {
            hasCompletedInitialLoadForGeneration = true
            return
        }

        let task = Task { [weak self] in
            guard let self else { return }
            await self.performDiskLoad(expectedGeneration: targetGeneration)
        }
        activeLoadTask = task
    }

    /// 显式等待当前账号的磁盘队列恢复完成（便于冷启动恢复后或单元测试做确定性等待）。
    func loadFromDisk() async {
        if let activeLoadTask {
            await activeLoadTask.value
            return
        }
        if boundGeneration != offlineCache.generation || isBound != offlineCache.isBound {
            syncAccountBinding()
            if let activeLoadTask {
                await activeLoadTask.value
            }
            return
        }
        guard isBound else { return }
        await performDiskLoad(expectedGeneration: boundGeneration)
    }

    /// 退出登录或 401 失效时解绑队列：
    /// 立即递增/同步代次、取消在途加载并清空内存状态，**绝不删除磁盘上原账号的 `pending-reviews.json`**，
    /// 确保原账号重登后待同步评分完整恢复，且切换其他账号后完全隔离不可见。
    func reset() {
        activeLoadTask?.cancel()
        activeLoadTask = nil

        let targetGeneration = offlineCache.generation
        boundGeneration = targetGeneration
        generationGuard.update(targetGeneration)
        hasCompletedInitialLoadForGeneration = true

        isBound = false
        applyItems([])
        isCorrupted = false
        errorMessage = nil
    }

    /// 将一条闪卡评分原子入队到当前账号的 `pending-reviews.json`。
    /// - 若相同 `wordId` 已在待同步队列中，直接返回既有记录（防重复入队与重复计分）；
    /// - 若队列已满 500 条，拒绝入队并抛出 `.queueFull(limit: 500)`（绝不静默覆盖旧记录）。
    @discardableResult
    func enqueueFlashcard(
        wordId: String,
        wordText: String,
        expectedVersion: Int64,
        rating: StudyRating,
        idempotencyKey: UUID = UUID(),
        expectedGeneration: UUID? = nil
    ) async throws -> OfflineReviewRecord {
        let context = try await prepareMutationContext(expectedGeneration: expectedGeneration)

        // 同词去重：保留原有记录与原幂等键，避免同一张卡被重复暂存。
        if let existing = items.first(where: { $0.wordId == wordId }) {
            return existing
        }

        guard items.count < Self.maxPendingCount else {
            let error = OfflineReviewQueueError.queueFull(limit: Self.maxPendingCount)
            errorMessage = error.localizedDescription
            throw error
        }

        let record = OfflineReviewRecord(
            idempotencyKey: idempotencyKey,
            originDigest: context.originDigest,
            accountDigest: context.accountDigest,
            mode: .flashcard,
            wordId: wordId,
            wordText: wordText,
            expectedVersion: expectedVersion,
            rating: rating,
            answer: nil,
            createdAt: now(),
            status: .pending,
            attemptCount: 0,
            lastAttemptAt: nil,
            nextRetryAt: nil,
            lastErrorMessage: nil
        )

        var updated = items
        updated.append(record)
        try await persist(records: updated, context: context)
        return record
    }

    /// 补传成功或永久冲突确认后，按 `idempotencyKey` 将记录移出队列并原子写盘。
    func remove(
        idempotencyKey: UUID,
        expectedGeneration: UUID? = nil
    ) async throws {
        let context = try await prepareMutationContext(expectedGeneration: expectedGeneration)
        guard items.contains(where: { $0.idempotencyKey == idempotencyKey }) else {
            return
        }
        let updated = items.filter { $0.idempotencyKey != idempotencyKey }
        try await persist(records: updated, context: context)
    }

    /// 记录单次可重试失败：保留原 `idempotencyKey`，状态置为 `.failedRetryable`，递增 `attemptCount` 并写入退避时间 `nextRetryAt`。
    func recordAttemptFailure(
        idempotencyKey: UUID,
        message: String,
        nextRetryAt: Date?,
        expectedGeneration: UUID? = nil
    ) async throws {
        let context = try await prepareMutationContext(expectedGeneration: expectedGeneration)
        guard let index = items.firstIndex(where: { $0.idempotencyKey == idempotencyKey }) else {
            return
        }
        var updated = items
        var target = updated[index]
        target.status = .failedRetryable
        target.attemptCount += 1
        target.lastAttemptAt = now()
        target.nextRetryAt = nextRetryAt
        target.lastErrorMessage = message
        updated[index] = target
        try await persist(records: updated, context: context)
    }

    /// 用户手动点击「立即同步 / 重试」前重置全部记录的退避时间与失败次数，允许立刻重新发起补传。
    func resetRetryBackoffForManualSync(expectedGeneration: UUID? = nil) async throws {
        let context = try await prepareMutationContext(expectedGeneration: expectedGeneration)
        guard !items.isEmpty else { return }
        let updated = items.map { record -> OfflineReviewRecord in
            var copy = record
            copy.status = .pending
            copy.attemptCount = 0
            copy.nextRetryAt = nil
            copy.lastErrorMessage = nil
            return copy
        }
        try await persist(records: updated, context: context)
    }

    /// 显式清空当前账号的待同步评分队列并删除 `pending-reviews.json`（仅用于用户主动放弃待同步数据或修复损坏文件）。
    func clearCurrentAccountQueue(expectedGeneration: UUID? = nil) async throws {
        let context = try await prepareMutationContext(expectedGeneration: expectedGeneration)
        try await worker.deleteQueueFile(
            accountDirectory: context.accountDirectory,
            expectedGeneration: context.generation
        )
        guard offlineCache.generation == context.generation, boundGeneration == context.generation else {
            throw OfflineReviewQueueError.staleGeneration
        }
        applyItems([])
        isCorrupted = false
        errorMessage = nil
        await offlineCache.refresh()
    }

    // MARK: - 私有辅助

    private struct MutationContext {
        let generation: UUID
        let originDigest: String
        let accountDigest: String
        let accountDirectory: URL
    }

    /// 校验当前绑定与代次，并在修改内存列表前确保同代次的初始磁盘恢复已完成，杜绝并发覆盖。
    private func prepareMutationContext(expectedGeneration: UUID?) async throws -> MutationContext {
        if boundGeneration != offlineCache.generation || isBound != offlineCache.isBound {
            syncAccountBinding()
        }
        let targetGeneration = expectedGeneration ?? offlineCache.generation
        guard offlineCache.isBound,
              isBound,
              offlineCache.generation == targetGeneration,
              boundGeneration == targetGeneration else {
            throw offlineCache.isBound ? OfflineReviewQueueError.staleGeneration : OfflineReviewQueueError.unbound
        }

        if !hasCompletedInitialLoadForGeneration, let loadTask = activeLoadTask {
            await loadTask.value
        }

        guard offlineCache.isBound,
              isBound,
              offlineCache.generation == targetGeneration,
              boundGeneration == targetGeneration,
              let originDigest = offlineCache.currentOriginDigest,
              let accountDigest = offlineCache.currentAccountDigest,
              let accountDirectory = offlineCache.currentAccountDirectoryURL() else {
            throw offlineCache.isBound ? OfflineReviewQueueError.staleGeneration : OfflineReviewQueueError.unbound
        }

        return MutationContext(
            generation: targetGeneration,
            originDigest: originDigest,
            accountDigest: accountDigest,
            accountDirectory: accountDirectory
        )
    }

    private func performDiskLoad(expectedGeneration: UUID) async {
        guard offlineCache.isBound,
              offlineCache.generation == expectedGeneration,
              boundGeneration == expectedGeneration,
              let originDigest = offlineCache.currentOriginDigest,
              let accountDigest = offlineCache.currentAccountDigest,
              let accountDirectory = offlineCache.currentAccountDirectoryURL() else {
            return
        }

        do {
            let result = try await worker.load(
                accountDirectory: accountDirectory,
                expectedOriginDigest: originDigest,
                expectedAccountDigest: accountDigest,
                expectedGeneration: expectedGeneration
            )
            guard offlineCache.generation == expectedGeneration, boundGeneration == expectedGeneration else {
                return
            }
            applyItems(result.records)
            isCorrupted = result.isCorrupted
            errorMessage = result.isCorrupted ? "待同步评分记录文件已损坏，请检查或清空后重试。" : nil
            hasCompletedInitialLoadForGeneration = true
        } catch OfflineReviewQueueError.staleGeneration {
            return
        } catch {
            guard offlineCache.generation == expectedGeneration, boundGeneration == expectedGeneration else {
                return
            }
            errorMessage = "读取本机待同步评分失败，请稍后重试。"
            hasCompletedInitialLoadForGeneration = true
        }
    }

    private func persist(records: [OfflineReviewRecord], context: MutationContext) async throws {
        try await worker.save(
            records: records,
            rootDirectory: offlineCache.storageRootDirectoryURL,
            accountDirectory: context.accountDirectory,
            expectedGeneration: context.generation
        )
        guard offlineCache.generation == context.generation, boundGeneration == context.generation else {
            throw OfflineReviewQueueError.staleGeneration
        }
        applyItems(records)
        isCorrupted = false
        errorMessage = nil
        // 同步刷新离线缓存仓库的磁盘统计，确保 `totalBytes` 与 `pendingReviewsBytes` 实时准确。
        await offlineCache.refresh()
    }

    private func applyItems(_ newItems: [OfflineReviewRecord]) {
        items = newItems
        pendingCount = newItems.count
        failedCount = newItems.reduce(0) { partial, record in
            partial + (record.status == .failedRetryable ? 1 : 0)
        }
    }
}
