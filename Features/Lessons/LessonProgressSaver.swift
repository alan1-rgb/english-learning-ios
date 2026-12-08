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

    /// 手动完成只等待 completed=true 被确认，不追赶播放期间不断产生的新位置。
    /// 后续 tick 仍由原来的节流窗口保存；否则慢网络下 flush 的排空循环可能永远追不上播放器。
    func flushCompletion() async -> Bool {
        guard let target = latest, target.completed, !isInvalidated else { return false }
        cancelTimer()
        if let worker = worker { _ = await worker.value }
        guard !isInvalidated else { return false }
        // 在途请求可能已经保存了同版本的完成标记；之后的位置请求失败不应否定这次完成。
        if saved?.contentVersion == target.contentVersion, saved?.completed == true {
            // 完成已被自动重试保存，但当前位置可能还没保存；恢复刚才取消的节流窗口。
            if let latest = latest, latest != saved { schedule(latest) }
            return true
        }
        guard latest?.contentVersion == target.contentVersion, latest?.completed == true else { return false }
        cancelTimer()
        // persistLatest 仍使用同一个 worker 串行提交，并为请求期间新增的位置安排正常节流。
        return await persistLatest()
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
