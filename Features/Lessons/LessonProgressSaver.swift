import Foundation

/// 注册表由当前登录的 LessonsService 持有；退出登录后随根页面释放，不跨账号复用。
@MainActor
final class LessonProgressStore {
    private var savers: [String: LessonProgressSaver] = [:]

    private let dates: LessonCompletionDates?

    init(dates: LessonCompletionDates? = nil) {
        self.dates = dates
    }

    func saver(lessonId: String, save: @escaping (LessonProgress) async throws -> Void) -> LessonProgressSaver {
        if let saver = savers[lessonId] { return saver }
        let saver = LessonProgressSaver(lessonId: lessonId, dates: dates, save: save)
        savers[lessonId] = saver
        return saver
    }
}

/// 合并播放 tick，并让 PUT 严格串行；服务器直接覆盖进度，不能让较慢的旧请求最后落地。
@MainActor
final class LessonProgressSaver {
    private let save: (LessonProgress) async throws -> Void
    private let delayNanoseconds: UInt64
    private var latest: LessonProgress?
    private var saved: LessonProgress?
    private var timer: Task<Void, Never>?
    private var worker: Task<Bool, Never>?
    private var isInvalidated = false

    // 由队列而不是页面记录时间：离页后的补存、自动重试也可能是第一次真正成功的写入。
    private let lessonId: String
    private let dates: LessonCompletionDates?
    private var confirmedCompleted = false
    private(set) var completedAt: Date?

    init(delayNanoseconds: UInt64 = 3_000_000_000, lessonId: String = "", dates: LessonCompletionDates? = nil,
         save: @escaping (LessonProgress) async throws -> Void) {
        self.lessonId = lessonId
        self.dates = dates
        self.delayNanoseconds = delayNanoseconds
        self.save = save
    }

    func schedule(_ progress: LessonProgress) {
        guard !isInvalidated else { return }
        latest = progress
        // 固定窗口从首次变化开始计时，后续变化只替换快照，不会像防抖那样拖延到暂停。
        guard timer == nil, worker == nil else { return }
        timer = Task { [weak self, delayNanoseconds] in
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch { return }
            guard let self = self else { return }
            self.timer = nil
            _ = await self.persistLatest()
        }
    }

    /// 离开页时取消等待窗口并补存最新快照；已有请求先完成，最终位置再发送，不阻塞播放器。
    // 返回值仅表示本次最新快照是否已保存；自动补存可忽略，手动“完成”需要据此显示失败。
    @discardableResult
    func flush() async -> Bool {
        cancelTimer()
        if let worker = worker { _ = await worker.value }
        // 在途写入可能安排了下一窗口；退出时再次取消窗口，直接排空最新快照。
        while !isInvalidated, let latest = latest, latest != saved {
            cancelTimer()
            guard await persistLatest() else { return false }
        }
        cancelTimer()
        return !isInvalidated && latest == saved
    }

    /// 标记和撤销都排在旧请求之后。先留住按下按钮时的快照，后续 tick 只更新 latest，
    /// 不让持续播放把这次操作拖成永远排不完的队列。
    func flushCompletion(_ completed: Bool = true) async -> Bool {
        guard let target = latest, target.completed == completed, !isInvalidated else { return false }
        cancelTimer()
        if let worker = worker { _ = await worker.value }
        guard !isInvalidated, latest?.confirms(target) == true else { return false }
        if saved != target {
            cancelTimer()
            guard await persistLatest(snapshot: target) else { return false }
        }
        // 另一条离页补存路径也可能刚好接管了 worker；完成操作必须写入按下按钮时的完整位置快照。
        if let latest = latest, latest != saved { schedule(latest) }
        return !isInvalidated && saved == target
    }

    /// GET 已经给出了初始状态，不能把“第一次见到 completed=true”当成刚刚完成。
    /// 只有在线读到未完成时才能清除旧时间；离线缓存可能早于本机最后一次 PUT。
    func restore(_ progress: LessonProgress, offline: Bool) {
        let sameVersion = latest?.contentVersion == progress.contentVersion
        prepare(contentVersion: progress.contentVersion)
        if !offline && !isInvalidated {
            // 同版本也可能已在别处取消。不能用上一次会话的 saved 跳过本次标记请求。
            latest = nil
            saved = nil
        }
        confirmedCompleted = progress.completed
        if !offline && !progress.completed { dates?[lessonId, progress.contentVersion] = nil }
        let local = dates?[lessonId, progress.contentVersion] ?? (sameVersion ? completedAt : nil)
        completedAt = progress.completed ? local : nil
    }

    /// 读取新正文前先 flush，随后才调用本方法。版本改变时解除 409 停写状态并丢弃旧快照。
    func prepare(contentVersion: Int) {
        guard latest?.contentVersion != contentVersion else { return }
        cancelTimer()
        latest = nil
        saved = nil
        isInvalidated = false
        confirmedCompleted = false
        completedAt = nil
    }

    private func persistLatest(snapshot requested: LessonProgress? = nil) async -> Bool {
        if let worker = worker { return await worker.value }
        guard !isInvalidated, let snapshot = requested ?? latest, snapshot != saved else { return true }
        let task = Task { [self] in
            defer {
                worker = nil
                // 慢网络期间出现的新位置仍等下个窗口；不会退化成每个 tick 完成后立刻再发 PUT。
                if let latest = latest, latest != snapshot { schedule(latest) }
            }
            do {
                try await save(snapshot)
                // 只在服务器确认状态翻转时记时。历史已完成但时间未知时，普通位置 PUT 不补时间。
                if confirmedCompleted != snapshot.completed {
                    confirmedCompleted = snapshot.completed
                    completedAt = snapshot.completed ? Date() : nil
                    dates?[lessonId, snapshot.contentVersion] = completedAt
                }
                saved = snapshot
                return true
            } catch APIError.http(let status, _, _) where status == 409 {
                // 正文已更新时旧索引不再有效；停止本页自动保存，重新进入会获取新版本。
                isInvalidated = true
                return false
            } catch {
                // 进度失败保持安静；保留最新快照，后续位置变化或退出时再尝试。
                return false
            }
        }
        worker = task
        return await task.value
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
    }

    deinit {
        timer?.cancel()
    }
}
