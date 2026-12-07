import Foundation
import Combine

/// 首页摘要与学习队列分别保存，返回首页刷新时不会覆盖正在翻看的卡片。
@MainActor
final class TodayModel: ObservableObject {
    @Published private(set) var queue: StudyQueue?
    @Published private(set) var dueCount = 0
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    private let service: StudyService

    init(service: StudyService) {
        self.service = service
    }

    /// 设置页复用首页的客户端配置和凭据；进入时创建服务并绑定当前会话，不另建 Keychain。
    var settingsService: SettingsService { SettingsService(client: service.client) }

    var dueCountText: String {
        dueCount >= StudyService.pageLimit ? "\(StudyService.pageLimit)+" : String(dueCount)
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            // 两个只读接口可同时请求；都成功后一次性更新，避免把新额度和旧到期数拼在一起。
            async let queueRequest = service.queue()
            async let dueRequest = service.due()
            let (queue, due) = try await (queueRequest, dueRequest)
            try Task.checkCancellation()
            self.queue = queue
            dueCount = due.items.count
        } catch is CancellationError {
            // Tab 切换可取消首页读取；保留已有摘要，下一次进入会重新读取。
        } catch {
            errorMessage = "今日学习加载失败，请重试。"
        }
    }
}
