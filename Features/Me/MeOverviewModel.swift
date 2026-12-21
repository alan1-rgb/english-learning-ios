import Foundation
import Combine

/// “我的”页面顶部“学习概览”卡片的纯只读数据模型。
/// 仅并发读取已有的统计概览接口与生词本计数接口，不修改任何业务状态，也不新增后端端点。
@MainActor
final class MeOverviewModel: ObservableObject {
    @Published private(set) var overview: StatisticsOverview?
    @Published private(set) var counts: NotebookCounts?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    private let statisticsService: StatisticsService
    private let notebookService: NotebookService

    /// 内部任务组结果枚举：让两个不同返回类型的只读接口可以安全地在同一个任务组里并发执行。
    private enum FetchResult {
        case overview(Result<StatisticsOverview, Error>)
        case counts(Result<NotebookCounts, Error>)
    }

    init(client: APIClient) {
        // 两个服务内部都会调用 scopedToCurrentSession()，确保换账号后旧模型无法借用新凭据。
        self.statisticsService = StatisticsService(client: client)
        self.notebookService = NotebookService(client: client)
    }

    /// 连续学习天数胶囊文案；未读取到服务端概览时不编造 0 天。
    var streakDaysBadgeText: String? {
        overview.map { "连续 \($0.streakDays) 天" }
    }

    /// 今日新词进度展示文案（已用 / 上限）；尚未加载时用占位破折号，避免把未加载误显示为 0。
    var newWordsText: String {
        overview.map { "\($0.newWordsUsed) / \($0.dailyNewLimit)" } ?? "—"
    }

    /// 当前待复习词数文案；尚未加载时显示占位破折号。
    var dueWordsText: String {
        overview.map { "\($0.dueWords)" } ?? "—"
    }

    /// 已收藏生词数文案（来自 GET /api/v1/me/words/counts 的 favorite 字段）。
    var favoriteWordsText: String {
        counts.map { "\($0.favorite)" } ?? "—"
    }

    /// 并发拉取两份只读数据且互相容错：
    /// 任一接口失败不会覆盖另一接口已经读到的真实数值，也不会伪造 0；
    /// 离页或切换账号导致的 CancellationError 静默结束，不弹出错误提示。
    func refresh() async {
        guard !isLoading, !Task.isCancelled else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        let statisticsService = statisticsService
        let notebookService = notebookService

        let results: [FetchResult] = await withTaskGroup(of: FetchResult.self) { group in
            group.addTask {
                do {
                    return .overview(.success(try await statisticsService.overview()))
                } catch {
                    return .overview(.failure(error))
                }
            }
            group.addTask {
                do {
                    return .counts(.success(try await notebookService.counts()))
                } catch {
                    return .counts(.failure(error))
                }
            }

            var collected: [FetchResult] = []
            for await result in group {
                collected.append(result)
            }
            return collected
        }

        // 任务在等待过程中被取消（例如离开页面或已退出登录），直接放弃本次结果。
        guard !Task.isCancelled else { return }

        var nonCancellationFailures: [Error] = []
        var sawCancellationOnly = false

        for result in results {
            switch result {
            case .overview(.success(let value)):
                overview = value
            case .overview(.failure(let error)):
                if error is CancellationError {
                    sawCancellationOnly = true
                } else {
                    nonCancellationFailures.append(error)
                }
            case .counts(.success(let value)):
                counts = value
            case .counts(.failure(let error)):
                if error is CancellationError {
                    sawCancellationOnly = true
                } else {
                    nonCancellationFailures.append(error)
                }
            }
        }

        if !nonCancellationFailures.isEmpty {
            let hasAnyData = overview != nil || counts != nil
            errorMessage = hasAnyData
                ? "部分概览数据加载失败，可下拉或点击重试。"
                : "学习概览加载失败，请重试。"
        } else if sawCancellationOnly {
            // 会话失效或主动取消时，保持静默，不向用户误报网络错误。
            errorMessage = nil
        }
    }
}
