import Foundation
import Combine

@MainActor
final class GrammarListModel: ObservableObject {
    @Published private(set) var points: [GrammarPointSummary] = []
    @Published private(set) var summaries: [GrammarSummary] = []
    @Published private(set) var isLoading = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var summaryError: String?
    let service: GrammarService
    private var needsRefresh = false

    init(service: GrammarService) { self.service = service }

    var categories: [GrammarCategory] { GrammarCategory.group(points: points, summaries: summaries) }

    /// 详情提交可能发生在列表 GET 期间，记下额外刷新需求，防止旧响应覆盖新成绩。
    func refresh() async {
        needsRefresh = true
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        var isQueuedRead = false
        repeat {
            needsRefresh = false
            errorMessage = nil
            summaryError = nil
            do {
                points = try await service.points()
                hasLoaded = true
            } catch is CancellationError {
                // 已经开始的排队刷新仍可能被离页取消；恢复其需求，交给未取消的新任务完成。
                if isQueuedRead { needsRefresh = true }
                break
            } catch {
                errorMessage = "语法点加载失败：\(error.localizedDescription)"
            }
            do {
                summaries = try await service.summary()
            } catch is CancellationError {
                // 已经开始的排队刷新仍可能被离页取消；恢复其需求，交给未取消的新任务完成。
                if isQueuedRead { needsRefresh = true }
                break
            } catch {
                // 汇总失败仍允许浏览语法点；旧数据若存在，明确提醒其可能尚未更新。
                summaryError = "个人汇总加载失败，已有统计可能尚未更新：\(error.localizedDescription)"
            }
            isQueuedRead = true
        } while needsRefresh && !Task.isCancelled
        if needsRefresh {
            // 取消的页面任务不能承担后续刷新，交给新任务处理已经收到的成绩更新通知。
            Task { await refresh() }
        }
    }
}
