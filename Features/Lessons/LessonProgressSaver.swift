import Foundation

/// 注册表由当前登录的 LessonsService 持有；退出登录后随根页面释放，不跨账号复用。
@MainActor
final class LessonProgressStore {
    private var savers: [String: LessonProgressSaver] = [:]

    func saver(lessonId: String, save: @escaping (LessonProgress) async throws -> Void) -> LessonProgressSaver {
        if let saver = savers[lessonId] { return saver }
        let saver = LessonProgressSaver(save: save)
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

    init(delayNanoseconds: UInt64 = 3_000_000_000,
         save: @escaping (LessonProgress) async throws -> Void) {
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
    func flush() async {
        cancelTimer()
        if let worker = worker { _ = await worker.value }
        // 在途写入可能安排了下一窗口；退出时再次取消窗口，直接排空最新快照。
        while !isInvalidated, let latest = latest, latest != saved {
            cancelTimer()
            guard await persistLatest() else { return }
        }
        cancelTimer()
    }

    /// 读取新正文前先 flush，随后才调用本方法。版本改变时解除 409 停写状态并丢弃旧快照。
    func prepare(contentVersion: Int) {
        guard latest?.contentVersion != contentVersion else { return }
        cancelTimer()
        latest = nil
        saved = nil
        isInvalidated = false
    }

    private func persistLatest() async -> Bool {
        if let worker = worker { return await worker.value }
        guard !isInvalidated, let snapshot = latest, snapshot != saved else { return true }
        let task = Task { [self] in
            defer {
                worker = nil
                // 慢网络期间出现的新位置仍等下个窗口；不会退化成每个 tick 完成后立刻再发 PUT。
                if let latest = latest, latest != snapshot { schedule(latest) }
            }
            do {
                try await save(snapshot)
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
