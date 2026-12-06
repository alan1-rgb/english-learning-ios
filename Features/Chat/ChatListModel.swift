import Combine
import Foundation

/// 同一聊天 Tab 持有列表与创建草稿。关闭场景选择器不会丢失失败请求的幂等键。
/// 各接口有独立状态：能力检查失败只关闭新建入口，不清空已经读取的历史列表。
@MainActor
final class ChatListModel: ObservableObject {
    @Published private(set) var conversations: [ChatConversationSummary] = []
    @Published private(set) var hasLoaded = false
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var capabilities: ChatCapabilities?
    @Published private(set) var isCheckingCapabilities = false
    @Published private(set) var capabilityMessage: String? = "正在检查 AI 聊天服务…"
    @Published private(set) var scenarios: [ChatScenario] = []
    @Published private(set) var hasLoadedScenarios = false
    @Published private(set) var isLoadingScenarios = false
    @Published private(set) var scenarioMessage: String?
    @Published private(set) var selectedScenarioId: String?
    @Published private(set) var isCreating = false
    @Published private(set) var creationMessage: String?

    static let unavailableMessage = "尚未配置 AI 对话，请联系部署者配置现有 AI 通道；历史仍可回看。"
    private let service: ChatService
    private var creationKeys: [String: UUID] = [:]
    private var listGeneration = UUID()
    // 导航返回后保留未发送草稿和失败回合的幂等键；整个列表模型随退出登录一起释放。
    private var histories: [String: ChatHistoryModel] = [:]

    func history(id: String) -> ChatHistoryModel {
        if let model = histories[id] { return model }
        let model = ChatHistoryModel(conversationId: id, service: service)
        histories[id] = model
        return model
    }

    init(service: ChatService) { self.service = service }

    var canOpenCreation: Bool { capabilities?.configured == true && !isCheckingCapabilities && !isCreating }
    var canCreate: Bool {
        canOpenCreation && hasLoadedScenarios && !isLoadingScenarios && scenarioMessage == nil
            && scenarios.contains { $0.id == selectedScenarioId }
    }

    func refresh() async {
        // 两个独立请求并发执行，能力接口的失败不会阻塞或取消会话列表。
        async let list: Void = refreshConversations()
        async let capability: Void = refreshCapabilities()
        _ = await (list, capability)
    }

    func refreshConversations() async {
        // 创建后刷新可取代仍在途中、尚不包含新会话的旧 GET；只有最新请求可以更新列表。
        let generation = UUID()
        listGeneration = generation
        isLoading = true
        errorMessage = nil
        defer { if listGeneration == generation { isLoading = false } }
        do {
            let values = try await service.conversations()
            try Task.checkCancellation()
            guard listGeneration == generation else { return }
            // 不按标题、创建时间或本地格式化时间重排，也不把服务器的 100 条上限伪装成分页。
            conversations = values
            hasLoaded = true
        } catch is CancellationError {
            // 系统取消任务不等于空列表；保留旧内容，让下次出现或手动刷新重新尝试。
        } catch {
            guard listGeneration == generation else { return }
            errorMessage = "对话列表加载失败，请重试。"
        }
    }

    func refreshCapabilities() async {
        guard !isCheckingCapabilities else { return }
        isCheckingCapabilities = true
        capabilities = nil
        capabilityMessage = "正在检查 AI 聊天服务…"
        defer { isCheckingCapabilities = false }
        do {
            let value = try await service.capabilities()
            try Task.checkCancellation()
            capabilities = value
            capabilityMessage = value.configured ? nil : Self.unavailableMessage
        } catch is CancellationError {
            capabilityMessage = "AI 聊天服务检查已取消，请重试。"
        } catch {
            capabilityMessage = "无法检查 AI 聊天服务，请重试；历史仍可回看。"
        }
    }

    func prepareCreation() async {
        creationMessage = nil
        // 打开选择器时重新检查能力，不能只信任上一次进入列表时缓存的 configured。
        async let options: Void = refreshScenarios()
        async let capability: Void = refreshCapabilities()
        _ = await (options, capability)
    }

    func refreshScenarios() async {
        guard !isLoadingScenarios else { return }
        isLoadingScenarios = true
        scenarioMessage = nil
        defer { isLoadingScenarios = false }
        do {
            let values = try await service.scenarios()
            try Task.checkCancellation()
            scenarios = values
            hasLoadedScenarios = true
            // 使用服务端首项作为默认选项；刷新时保留仍存在的选择，不硬编码场景 ID。
            if !values.contains(where: { $0.id == selectedScenarioId }) {
                selectedScenarioId = values.first?.id
            }
        } catch is CancellationError {
            // 已知场景不会消失，但本轮没有完成时仍可由重试按钮重新读取。
            scenarioMessage = "场景加载已取消，请重试。"
        } catch {
            scenarioMessage = "场景加载失败，请重试。"
        }
    }

    func selectScenario(_ id: String) {
        guard !isCreating, scenarios.contains(where: { $0.id == id }) else { return }
        selectedScenarioId = id
        creationMessage = nil
    }

    func createSelectedConversation() async -> ChatConversationDetail? {
        guard canCreate, let scenarioId = selectedScenarioId else { return nil }
        isCreating = true
        creationMessage = nil
        defer { isCreating = false }
        // 只有收到成功响应才删除键。超时后服务器可能已经创建，复用键可找回原会话。
        let key = creationKeys[scenarioId] ?? UUID()
        creationKeys[scenarioId] = key
        do {
            let detail = try await service.createConversation(scenarioId: scenarioId, idempotencyKey: key)
            try Task.checkCancellation()
            guard detail.scenarioId == scenarioId else { throw APIError.invalidResponse }
            creationKeys.removeValue(forKey: scenarioId)
            return detail
        } catch is CancellationError {
            return nil
        } catch {
            creationMessage = Self.creationError(error)
            if case APIError.http(_, let code, _) = error, code == "AI_NOT_CONFIGURED" {
                // 能力可能在 GET 和 POST 之间变化；服务端拒绝后立即关闭入口，允许重新检查。
                capabilities = nil
                capabilityMessage = Self.unavailableMessage
            }
            return nil
        }
    }

    private static func creationError(_ error: Error) -> String {
        if case APIError.http(_, _, let message) = error,
           let message = message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // 包括达到会话上限等可操作原因；不把所有业务错误都盖成普通断网。
            return message
        }
        return "创建对话失败，请重试。"
    }
}
