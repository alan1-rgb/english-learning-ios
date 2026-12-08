import Foundation
import Combine

/// 每个课文页各自持有关联列表；查询失败或返回空数组都不能显示可进入的旧关联。
/// 单独加载这块辅助内容，网络缓慢时不会拖住正文、阅读进度或音频。
@MainActor
final class LessonGrammarPointsModel: ObservableObject {
    @Published private(set) var points: [GrammarPointSummary] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    let lessonId: String
    private let service: LessonsService

    init(lessonId: String, service: LessonsService) {
        self.lessonId = lessonId
        self.service = service
    }

    // 视图和测试使用同一个显隐条件；空列表时连“关联语法点”标题也不创建。
    var showsEntry: Bool { !points.isEmpty }
    var grammarService: GrammarService { service.grammarService }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        points = []
        defer { isLoading = false }
        do {
            let points = try await service.grammarPoints(lessonId: lessonId)
            // 注销或取消后的结果不能重新点亮入口；下次出现时可以重新查询。
            try Task.checkCancellation()
            self.points = points
        } catch is CancellationError {
            // 取消不是“没有关联”，也不是网络故障，不向用户展示错误提示。
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = "关联语法点加载失败，请重试。"
        }
    }
}
