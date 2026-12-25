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
    // 删除提示与列表加载错误独立，关闭删除提示不会清除 GET 的错误信息。
    @Published var deletionMessage: String?
    // 每个 ID 单独锁定：同一会话只能发一次 DELETE，不妨碍删除其他会话。
    @Published private(set) var deletingIDs: Set<String> = []
    /// 处于 5 秒 Undo 撤销窗口内的待删除会话 ID：
    /// 视图层先隐藏这些行并暂停其活跃订阅，撤销时立刻原位恢复，到期才发出真实 `DELETE`。
    @Published private(set) var pendingDeletionIDs: Set<String> = []

    /// 供聊天列表视图展示的可见会话（自动过滤正在 5 秒撤销窗口中暂藏的会话，不破坏原始顺序）。
    var visibleConversations: [ChatConversationSummary] {
        guard !pendingDeletionIDs.isEmpty else { return conversations }
        return conversations.filter { !pendingDeletionIDs.contains($0.id) }
    }

    static let unavailableMessage = "尚未配置 AI 对话，请联系部署者配置现有 AI 通道；历史仍可回看。"
    let service: ChatService
    // 记录本次登录实际打开过的对话。仅浏览列表时不替用户选择第一条，退出账号后随模型释放。
    private(set) var currentConversationID: String?

    func didOpenConversation(_ id: String) {
        guard !deletedIDs.contains(id) else { return }
        currentConversationID = id
    }
    private var creationKeys: [String: UUID] = [:]
    private var listGeneration = UUID()
    // tombstone（删除标记）只记录服务器确认成功的 ID，避免旧 GET 把已删除会话带回来。
    // 它随当前账号的列表模型一起释放；会话 ID 不复用，所以本模型存活期间不清除。
    private var deletedIDs: Set<String> = []
    // 保存与最新 GET 重叠的删除行。即使 DELETE 先失败、deletingIDs 已清空，
    // 这次 GET 仍需保留这些行；否则一次缺少该行的旧快照会让失败操作看起来像成功。
    private var rowsProtectedDuringRefresh: [ChatConversationSummary] = []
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
        // GET 发起时已经在删除的行，同样属于本轮需要保护的内容。
        rowsProtectedDuringRefresh = conversations.filter { deletingIDs.contains($0.id) }
        isLoading = true
        errorMessage = nil
        defer {
            // 被新 GET 取代的旧任务不能清掉新任务的保护行或加载状态。
            if listGeneration == generation {
                isLoading = false
                rowsProtectedDuringRefresh = []
            }
        }
        do {
            let values = try await service.conversations()
            try Task.checkCancellation()
            guard listGeneration == generation else { return }
            // 保留服务端的相对顺序；仅把本轮删除中缺失的行补回末尾，不伪装成分页。
            var refreshed = values.filter { !deletedIDs.contains($0.id) }
            var visibleIDs = Set(refreshed.map(\.id))
            for row in rowsProtectedDuringRefresh where !deletedIDs.contains(row.id) {
                if visibleIDs.insert(row.id).inserted { refreshed.append(row) }
            }
            conversations = refreshed
            hasLoaded = true
        } catch is CancellationError {
            // 系统取消任务不等于空列表；保留旧内容，让下次出现或手动刷新重新尝试。
        } catch {
            guard listGeneration == generation else { return }
            errorMessage = "对话列表加载失败，请重试。"
        }
    }

    /// 乐观暂藏一条待删除会话（进入 5 秒 Undo 撤销窗口）：
    /// - 暂停该会话的历史订阅与朗读任务，防止后台继续推流；
    /// - 保持原数组顺序与 `deletedIDs` tombstone 不变，撤销时可零闪烁原位恢复。
    @discardableResult
    func stageDeletion(id: String) -> ChatConversationSummary? {
        guard !pendingDeletionIDs.contains(id),
              !deletingIDs.contains(id),
              !deletedIDs.contains(id),
              let row = conversations.first(where: { $0.id == id }) else {
            return nil
        }
        pendingDeletionIDs.insert(id)
        histories[id]?.deactivate()
        return row
    }

    /// 撤销 5 秒窗口内的待删除会话，使其立刻回到列表原位。
    func undoStagedDeletion(id: String) {
        pendingDeletionIDs.remove(id)
    }

    /// 5 秒撤销窗口到期（或划走/退后台/顶替）后提交真实网络删除：
    /// - 完整复用 `deleteConversation(id:)` 的 `deletedIDs` tombstone 与 `rowsProtectedDuringRefresh` 竞态防线；
    /// - 若网络失败，会解除 `pendingDeletionIDs` 让行自动恢复，并返回 `false` 供视图弹出 3s 错误提示。
    @discardableResult
    func commitStagedDeletion(id: String) async -> Bool {
        guard pendingDeletionIDs.contains(id) else { return true }
        await deleteConversation(id: id)
        pendingDeletionIDs.remove(id)
        return deletedIDs.contains(id)
    }

    func deleteConversation(id: String) async {
        guard !deletingIDs.contains(id), !deletedIDs.contains(id) else { return }
        deletingIDs.insert(id)
        deletionMessage = nil
        // GET 可能比 DELETE 更早发出；在挂起网络请求前就登记保护行，覆盖两种先后顺序。
        if isLoading, let row = conversations.first(where: { $0.id == id }),
           !rowsProtectedDuringRefresh.contains(where: { $0.id == id }) {
            rowsProtectedDuringRefresh.append(row)
        }
        defer { deletingIDs.remove(id) }
        do {
            try await service.deleteConversation(id: id)
            // 服务已确认删除成功后必须应用结果，不再用 Task.checkCancellation 丢弃确认。
            // 先记删除标记，再清列表和历史缓存，后续 GET 都不能重新显示这个 ID。
            deletedIDs.insert(id)
            if currentConversationID == id { currentConversationID = nil }
            conversations.removeAll { $0.id == id }
            // 停止历史中的订阅、语音和播放任务，然后释放草稿与回合缓存。
            histories.removeValue(forKey: id)?.deactivate()
        } catch is CancellationError {
            // 取消不代表服务器已确认成功；保留本地行和缓存，并允许之后重试。
        } catch {
            // 只改变删除提示：列表加载错误、能力检查和新建状态都不受影响。
            if case APIError.http(_, _, let message) = error,
               let message = message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                deletionMessage = message
            } else {
                deletionMessage = "删除对话失败，请重试。"
            }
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
