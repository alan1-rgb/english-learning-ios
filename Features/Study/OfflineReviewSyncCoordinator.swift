import Combine
import Foundation

/// 离线评分补传的显式错误与冲突分类结果：
/// - `permanentConflictDequeue`：版本冲突（409）、词条不存在（404）、请求/业务永久拒绝（400/422/business）→ 以服务端为准立即出队，绝不死循环重试，且继续处理队列后续条目；
/// - `retryableWithBackoff`：断网/传输层异常、HTTP 5xx、429 限流、解码/回执校验失败 → 保留原记录与原 `Idempotency-Key`，记录指数退避时间并立即中止本轮循环（遇阻即止）；
/// - `unauthorizedPause`：HTTP 401 登录过期 → 保留磁盘原记录与原 `Idempotency-Key`（不扣重试次数），立即暂停自动同步待原账号重登恢复；
/// - `cancelledNoPenalty`：任务取消或会话/账号代次变更 → 原样保留记录且不计失败次数，立即终止本轮。
enum OfflineReviewSyncErrorDisposition: Equatable, Sendable {
    case permanentConflictDequeue(reason: String)
    case retryableWithBackoff(reason: String)
    case unauthorizedPause
    case cancelledNoPenalty
}

/// 离线评分补传错误分类器（纯函数，无副作用，便于单元测试精确覆盖全部状态码与错误分支）。
enum OfflineReviewSyncErrorClassifier {
    static func classify(_ error: Error) -> OfflineReviewSyncErrorDisposition {
        if error is CancellationError {
            return .cancelledNoPenalty
        }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled {
                return .cancelledNoPenalty
            }
            return .retryableWithBackoff(reason: "网络连接中断，已保留评分等待重试。")
        }
        if let apiError = error as? APIError {
            switch apiError {
            case .http(let statusCode, let code, let message):
                switch statusCode {
                case 401:
                    return .unauthorizedPause
                case 409:
                    let text = code == "CARD_VERSION_CONFLICT"
                        ? "词条已在其他端更新，已以服务端为准跳过过期评分。"
                        : (message ?? "词条版本已变更，已以服务端为准跳过过期评分。")
                    return .permanentConflictDequeue(reason: text)
                case 404:
                    return .permanentConflictDequeue(reason: message ?? "词条已不在学习队列中，已自动移除该条待同步评分。")
                case 400, 422:
                    return .permanentConflictDequeue(reason: message ?? "评分记录已失效（HTTP \(statusCode)），已自动出队。")
                case 429:
                    return .retryableWithBackoff(reason: "服务器繁忙（429），已按退避策略稍后重试。")
                case 500...599:
                    return .retryableWithBackoff(reason: "服务器暂时不可用（HTTP \(statusCode)），稍后将自动重试。")
                default:
                    // 403 等非预期 4xx 若重试无意义，按可重试但停止本轮避免静默丢单；此处显式区分。
                    if (400..<500).contains(statusCode) {
                        return .retryableWithBackoff(reason: message ?? "请求暂未通过（HTTP \(statusCode)），请稍后手动重试。")
                    }
                    return .retryableWithBackoff(reason: message ?? "服务端返回异常状态（HTTP \(statusCode)），稍后重试。")
                }
            case .business(_, let message):
                // 服务端显式返回 success:false 的业务拒绝，重复重放同一载荷不会变成功，立即出队防毒丸死循环。
                return .permanentConflictDequeue(reason: message ?? "服务端已拒绝该过期评分，已自动出队。")
            case .network(let underlying):
                if underlying is CancellationError {
                    return .cancelledNoPenalty
                }
                if let urlError = underlying as? URLError, urlError.code == .cancelled {
                    return .cancelledNoPenalty
                }
                return .retryableWithBackoff(reason: "网络不可用，已保留评分等待恢复后自动同步。")
            case .decoding, .invalidResponse:
                // 响应体损坏或回执字段校验未通过时，不能证明服务器未落库，必须保留原 Idempotency-Key 重试。
                return .retryableWithBackoff(reason: "服务端回执校验未通过，将保留原请求编号重试。")
            case .encoding, .invalidRequest:
                return .retryableWithBackoff(reason: "请求构造异常，已保留评分等待手动重试。")
            }
        }
        return .retryableWithBackoff(reason: "同步遇到临时异常，稍后将自动重试。")
    }
}

/// 单轮补传执行结果摘要，供 UI 展示与单元测试断言。
struct OfflineReviewSyncRunResult: Equatable, Sendable {
    let savedCount: Int
    let discardedConflictCount: Int
    let retryableFailureCount: Int
    let pausedForAuth: Bool
    let skippedBecauseBusyOrOffline: Bool

    static let idle = OfflineReviewSyncRunResult(
        savedCount: 0,
        discardedConflictCount: 0,
        retryableFailureCount: 0,
        pausedForAuth: false,
        skippedBecauseBusyOrOffline: false
    )

    static let skipped = OfflineReviewSyncRunResult(
        savedCount: 0,
        discardedConflictCount: 0,
        retryableFailureCount: 0,
        pausedForAuth: false,
        skippedBecauseBusyOrOffline: true
    )

    /// 本轮是否有任意记录收敛出队（正常保存或永久冲突出队）。
    var didConvergeAnyRecord: Bool {
        savedCount > 0 || discardedConflictCount > 0
    }
}

/// 离线闪卡评分幂等补传协调器（O3 同步引擎）。
///
/// 内置五重防空转护栏：
/// 1. **单飞互斥**：`isSyncing == true` 直接短路返回，绝不并发重放同一条队列；
/// 2. **双代次校验**：每条发送前核对 `SessionContext.identifier` 与 `OfflineCacheStore.generation`，换号/登出瞬间终止；
/// 3. **指数退避 + 自动重试上限**：自动同步严格遵守 `nextRetryAt` 退避冷却与 5 次自动上限（5s→15s→45s→120s→300s），
///    达上限暂停自动同步并提示手动重试；手动点击「立即同步 / 重试」会重置退避和暂停状态；
/// 4. **单轮遇阻即止**：遇网络错、5xx、429 或 401 立刻跳出本轮循环，绝不拿剩余 N 条评分连续撞墙；
/// 5. **终态立即出队**：2xx 校验合法或 409/404/400/422 永久冲突立即移出队列并失效旧预览快照，彻底杜绝毒丸死循环。
@MainActor
final class OfflineReviewSyncCoordinator: ObservableObject {
    /// 默认指数退避阶梯（秒）：5s → 15s → 45s → 120s → 300s。
    nonisolated static let defaultBackoffSeconds: [TimeInterval] = [5, 15, 45, 120, 300]
    /// 默认连续自动重试失败上限：达 5 次后自动暂停后台重试，等待用户检查网络后手动点击重试。
    nonisolated static let defaultMaxAutoAttempts = 5

    /// 当前是否正在执行一轮 FIFO 补传（单飞互斥锁）。
    @Published private(set) var isSyncing = false
    /// 当前设备网络是否可达（由 `NetworkReachabilityProviding` 实时同步）。
    @Published private(set) var isOnline: Bool
    /// 是否因连续失败达上限或 401 暂停自动后台重试。
    @Published private(set) var isAutoRetryPaused = false
    /// 是否需要提示用户手动点击「重试」以打破暂停或冷却态。
    @Published private(set) var needsManualRetry = false
    /// 最近一次同步结果摘要文案（例如“已同步 2 条评分”或“已按服务端为准移除 1 条过期评分”）。
    @Published private(set) var lastSyncSummary: String?
    /// 最近一次同步失败原因说明。
    @Published private(set) var lastSyncError: String?
    /// 最近一次成功收敛同步的时间。
    @Published private(set) var lastSyncedAt: Date?
    /// 最近一轮同步因永久冲突出队的条数。
    @Published private(set) var lastDiscardedConflictCount: Int = 0
    /// 每次有记录成功保存或永久冲突出队时递增，供 `StudyModel` / `TodayModel` 按需刷新。
    @Published private(set) var syncCompletedVersion: Int = 0

    let queueStore: OfflineReviewQueueStore
    private let service: StudyService
    private let snapshotStore: StudyOfflineSnapshotStore?
    private let networkMonitor: any NetworkReachabilityProviding
    private let sessionContext: SessionContext
    private let expectedSessionIdentifier: UUID
    private let expectedCacheGeneration: UUID
    private let backoffSeconds: [TimeInterval]
    private let maxAutoAttempts: Int
    private let now: @Sendable () -> Date
    private let onSyncConverged: (@MainActor (OfflineReviewSyncRunResult) -> Void)?

    private var activeAutoSyncTask: Task<Void, Never>?
    private var isStopped = false

    init(
        service: StudyService,
        queueStore: OfflineReviewQueueStore,
        snapshotStore: StudyOfflineSnapshotStore? = nil,
        networkMonitor: any NetworkReachabilityProviding = SystemNetworkMonitor(),
        sessionContext: SessionContext = .shared,
        backoffSeconds: [TimeInterval] = OfflineReviewSyncCoordinator.defaultBackoffSeconds,
        maxAutoAttempts: Int = OfflineReviewSyncCoordinator.defaultMaxAutoAttempts,
        now: @escaping @Sendable () -> Date = { Date() },
        startMonitoringImmediately: Bool = true,
        onSyncConverged: (@MainActor (OfflineReviewSyncRunResult) -> Void)? = nil
    ) {
        // 强制将补传请求绑定到当前登录会话，严禁切号后借用新账号 token 提交旧队列。
        self.service = StudyService(client: service.client.scopedToCurrentSession())
        self.queueStore = queueStore
        self.snapshotStore = snapshotStore
        self.networkMonitor = networkMonitor
        self.sessionContext = sessionContext
        self.expectedSessionIdentifier = sessionContext.identifier
        self.expectedCacheGeneration = queueStore.offlineCache.generation
        self.backoffSeconds = backoffSeconds.isEmpty ? Self.defaultBackoffSeconds : backoffSeconds
        self.maxAutoAttempts = max(1, maxAutoAttempts)
        self.now = now
        self.isOnline = networkMonitor.isOnline
        self.onSyncConverged = onSyncConverged

        if startMonitoringImmediately {
            startMonitoring()
        }
    }

    deinit {
        networkMonitor.stop()
    }

    /// 计算第 `attemptCount` 次失败后的退避等待秒数（1-based，超长钳位到阶梯最大值 300 秒）。
    func backoffInterval(forAttempt attemptCount: Int) -> TimeInterval {
        let index = max(0, min(attemptCount - 1, backoffSeconds.count - 1))
        return backoffSeconds[index]
    }

    /// 启动网络可达性监听：仅当网络从离线跃迁为在线且存在待同步记录时，触发一次受控自动同步。
    func startMonitoring() {
        isStopped = false
        isOnline = networkMonitor.isOnline
        networkMonitor.start { [weak self] online in
            Task { @MainActor [weak self] in
                guard let self, !self.isStopped else { return }
                let wasOffline = !self.isOnline
                self.isOnline = online
                if wasOffline && online && self.queueStore.pendingCount > 0 && !self.isAutoRetryPaused {
                    self.scheduleAutoSync()
                }
            }
        }
    }

    /// 停止监听并取消在途自动同步任务（登出、换号或根视图卸载时调用）。
    func stop() {
        isStopped = true
        activeAutoSyncTask?.cancel()
        activeAutoSyncTask = nil
        networkMonitor.stop()
    }

    /// App 回到前台时调用（零定时器轮询，只在确有待同步记录且在线、未暂停时触发）。
    func handleAppDidBecomeActive() {
        guard !isStopped, isSessionAndGenerationValid(), isOnline,
              queueStore.pendingCount > 0, !isAutoRetryPaused else {
            return
        }
        scheduleAutoSync()
    }

    /// 会话绑定恢复后调用：先确保磁盘队列恢复完毕，再在在线且非空时触发自动补传。
    func handleSessionActivated() async {
        guard !isStopped, isSessionAndGenerationValid() else { return }
        await queueStore.loadFromDisk()
        guard !isStopped, isSessionAndGenerationValid(), isOnline,
              queueStore.pendingCount > 0, !isAutoRetryPaused else {
            return
        }
        _ = await syncNow(manual: false)
    }

    /// 执行一轮 FIFO 串行幂等补传。
    /// - Parameter manual: `true` 表示用户手动点击「立即同步 / 重试」，会清除退避冷却和自动暂停状态并立即尝试；
    ///   `false` 表示系统事件触发的自动补传，严格受在线态、退避窗口与 5 次自动上限约束。
    @discardableResult
    func syncNow(manual: Bool) async -> OfflineReviewSyncRunResult {
        guard !isStopped, isSessionAndGenerationValid() else {
            return .skipped
        }

        // 单飞互斥锁：已有补传在运行，直接短路返回防止并发重放。
        guard !isSyncing else {
            return .skipped
        }

        await queueStore.loadFromDisk()
        guard !isStopped, isSessionAndGenerationValid() else {
            return .skipped
        }

        // 空队列 O(1) 短路，零网络请求。
        if queueStore.items.isEmpty {
            isAutoRetryPaused = false
            needsManualRetry = false
            return .idle
        }

        // 自动同步在离线态或已暂停态直接跳过；手动同步允许打破暂停与退避，但在离线态给出即时反馈。
        if !manual {
            guard isOnline, !isAutoRetryPaused else {
                return .skipped
            }
        }

        isSyncing = true
        lastSyncError = nil
        defer { isSyncing = false }

        if manual {
            isAutoRetryPaused = false
            needsManualRetry = false
            try? await queueStore.resetRetryBackoffForManualSync(expectedGeneration: expectedCacheGeneration)
        }

        let snapshotItems = queueStore.items
        var savedCount = 0
        var discardedConflictCount = 0
        var retryableFailureCount = 0
        var pausedForAuth = false

        for record in snapshotItems {
            // 每条发送前均校验取消与双代次，确保切号/登出瞬间终止。
            guard !Task.isCancelled, !isStopped, isSessionAndGenerationValid() else {
                break
            }

            // O3 仅处理闪卡离线记录；预留的拼写模式暂不出队。
            guard record.mode == .flashcard else {
                continue
            }

            if !manual {
                if record.attemptCount >= maxAutoAttempts {
                    isAutoRetryPaused = true
                    needsManualRetry = true
                    lastSyncError = "连续同步失败已达上限，请检查网络后手动重试。"
                    break
                }
                if let nextRetryAt = record.nextRetryAt, now() < nextRetryAt {
                    // 队首仍处于指数退避冷却期：严格保持 FIFO 顺序，本轮暂不发送。
                    break
                }
            }

            do {
                let result = try await service.review(
                    record.reviewRequest,
                    idempotencyKey: record.idempotencyKey
                )
                try Task.checkCancellation()
                guard !isStopped, isSessionAndGenerationValid() else {
                    break
                }

                // 严格校验回执归属与版本递增，防止畸形 200 误删尚未落库的评分。
                guard result.wordId == record.wordId,
                      result.rating == record.rating,
                      result.version > record.expectedVersion else {
                    throw APIError.invalidResponse
                }

                try? await queueStore.remove(
                    idempotencyKey: record.idempotencyKey,
                    expectedGeneration: expectedCacheGeneration
                )
                await snapshotStore?.invalidateCard(wordId: record.wordId)
                savedCount += 1
            } catch {
                guard !isStopped, isSessionAndGenerationValid() else {
                    break
                }
                let disposition = OfflineReviewSyncErrorClassifier.classify(error)
                switch disposition {
                case .permanentConflictDequeue(let reason):
                    // 永久冲突或词条失效：以服务端为准立即出队并清本地旧预览，继续处理队列中的下一条记录。
                    try? await queueStore.remove(
                        idempotencyKey: record.idempotencyKey,
                        expectedGeneration: expectedCacheGeneration
                    )
                    await snapshotStore?.invalidateCard(wordId: record.wordId)
                    discardedConflictCount += 1
                    lastSyncSummary = reason

                case .retryableWithBackoff(let reason):
                    // 可重试错误：保留原记录与原 Idempotency-Key，计算下一次退避时间并立即中止本轮循环（遇阻即止）。
                    let nextAttemptCount = record.attemptCount + 1
                    let delay = backoffInterval(forAttempt: nextAttemptCount)
                    let nextRetryAt = now().addingTimeInterval(delay)
                    try? await queueStore.recordAttemptFailure(
                        idempotencyKey: record.idempotencyKey,
                        message: reason,
                        nextRetryAt: nextRetryAt,
                        expectedGeneration: expectedCacheGeneration
                    )
                    retryableFailureCount += 1
                    lastSyncError = reason
                    if nextAttemptCount >= maxAutoAttempts {
                        isAutoRetryPaused = true
                        needsManualRetry = true
                    } else {
                        needsManualRetry = true
                    }
                    // 遇阻即止，不拿队列剩余记录连续撞墙。
                    return finalizeRun(
                        savedCount: savedCount,
                        discardedConflictCount: discardedConflictCount,
                        retryableFailureCount: retryableFailureCount,
                        pausedForAuth: false
                    )

                case .unauthorizedPause:
                    // 401 登录过期：保留磁盘记录且不递增失败次数，暂停自动同步等待原账号重登。
                    pausedForAuth = true
                    isAutoRetryPaused = true
                    needsManualRetry = false
                    lastSyncError = "登录已过期，原账号重新登录后将自动恢复同步。"
                    return finalizeRun(
                        savedCount: savedCount,
                        discardedConflictCount: discardedConflictCount,
                        retryableFailureCount: retryableFailureCount,
                        pausedForAuth: pausedForAuth
                    )

                case .cancelledNoPenalty:
                    return finalizeRun(
                        savedCount: savedCount,
                        discardedConflictCount: discardedConflictCount,
                        retryableFailureCount: retryableFailureCount,
                        pausedForAuth: false
                    )
                }
            }
        }

        return finalizeRun(
            savedCount: savedCount,
            discardedConflictCount: discardedConflictCount,
            retryableFailureCount: retryableFailureCount,
            pausedForAuth: pausedForAuth
        )
    }

    // MARK: - 私有辅助

    private func scheduleAutoSync() {
        guard !isSyncing else { return }
        activeAutoSyncTask?.cancel()
        activeAutoSyncTask = Task { [weak self] in
            guard let self else { return }
            _ = await self.syncNow(manual: false)
        }
    }

    private func isSessionAndGenerationValid() -> Bool {
        sessionContext.identifier == expectedSessionIdentifier
            && queueStore.offlineCache.isBound
            && queueStore.offlineCache.generation == expectedCacheGeneration
    }

    private func finalizeRun(
        savedCount: Int,
        discardedConflictCount: Int,
        retryableFailureCount: Int,
        pausedForAuth: Bool
    ) -> OfflineReviewSyncRunResult {
        let runResult = OfflineReviewSyncRunResult(
            savedCount: savedCount,
            discardedConflictCount: discardedConflictCount,
            retryableFailureCount: retryableFailureCount,
            pausedForAuth: pausedForAuth,
            skippedBecauseBusyOrOffline: false
        )

        lastDiscardedConflictCount = discardedConflictCount

        if savedCount > 0 && discardedConflictCount > 0 {
            lastSyncSummary = "已同步 \(savedCount) 条评分，\(discardedConflictCount) 条冲突已按服务端为准移除。"
        } else if savedCount > 0 {
            lastSyncSummary = "已同步 \(savedCount) 条评分。"
        } else if discardedConflictCount > 0 {
            lastSyncSummary = "\(discardedConflictCount) 条过期或冲突评分已按服务端为准移除。"
        }

        if queueStore.items.isEmpty {
            isAutoRetryPaused = false
            needsManualRetry = false
            if retryableFailureCount == 0 && !pausedForAuth {
                lastSyncError = nil
            }
        }

        if runResult.didConvergeAnyRecord {
            lastSyncedAt = now()
            syncCompletedVersion += 1
            onSyncConverged?(runResult)
        }

        return runResult
    }
}
