import Combine
import Foundation

/// 全课共用一个展开状态和一条流。目标切换、重试和收起都会更换代次，旧流即使晚到也不能落地。
@MainActor
final class LessonExplanationModel: ObservableObject {
    @Published private(set) var target: LessonExplanationTarget?
    @Published private(set) var isGenerating = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var content: LessonExplanationContent?
    @Published private(set) var preview = ""
    private let connect: (LessonExplanationTarget) throws -> SSEConnection
    private var generation = UUID()
    private var task: Task<Void, Never>?
    private var cancelConnection: (@Sendable () -> Void)?

    init(service: LessonExplanationService) {
        connect = service.connect
    }

    /// 测试可注入由 continuation 控制的流，精确模拟首段迟到、切句和连接取消，无需等待真实 AI。
    init(connect: @escaping (LessonExplanationTarget) throws -> SSEConnection) {
        self.connect = connect
    }

    func open(_ target: LessonExplanationTarget) {
        guard self.target != target else { return }
        close()
        self.target = target
        generate()
    }

    func retry() {
        guard target != nil, !isGenerating else { return }
        generate()
    }

    private func generate() {
        guard let target = target else { return }
        let request = UUID()
        generation = request
        // 在启动 Task 前设好状态，点击入口的同一帧就出现加载提示，快速重复点击也不会重复 POST。
        isGenerating = true
        errorMessage = nil
        content = nil
        preview = ""
        do {
            let connection = try connect(target)
            cancelConnection = connection.cancel
            task = Task { [weak self] in
                defer { connection.cancel() }
                var raw = ""
                var hasDelta = false
                var parser = LessonExplanationPreview()
                do {
                    for await result in connection.events {
                        guard let self = self, self.generation == request, !Task.isCancelled else { return }
                        let event = try LessonExplanationEvent.parse(result.get())
                        switch event {
                        case .delta(let text):
                            // 累计上限防止异常服务无限发送；最终结构以 result 为准，预览不作为完成凭据。
                            guard raw.utf16.count + text.utf16.count <= 128_000 else {
                                throw APIError.invalidResponse
                            }
                            raw += text
                            hasDelta = true
                            self.preview = parser.append(text)
                        case .reset:
                            raw = ""
                            hasDelta = false
                            parser = LessonExplanationPreview()
                            self.preview = ""
                            self.content = nil
                        case .result(let content):
                            try content.validate(raw: raw, hasDelta: hasDelta)
                            self.content = content
                            self.preview = ""
                            self.finish(request: request)
                            return
                        case .failure(let error):
                            throw error
                        }
                    }
                    guard let self = self, self.generation == request, !Task.isCancelled else { return }
                    // 仅收到部分正文就断线不算成功；保留预览和可见重试入口。
                    throw APIError.business(code: nil, message: "讲解连接提前结束，请重试。")
                } catch {
                    guard let self = self, self.generation == request, !Task.isCancelled else { return }
                    self.errorMessage = "生成讲解失败：\(error.localizedDescription)"
                    self.finish(request: request)
                }
            }
        } catch {
            errorMessage = "生成讲解失败：\(error.localizedDescription)"
            finish(request: request)
        }
    }

    private func finish(request: UUID) {
        guard generation == request else { return }
        isGenerating = false
        cancelConnection = nil
        task = nil
    }

    func close() {
        generation = UUID()
        // 主动关闭连接，不仅取消消费 Task；首字未返回时也必须释放实际网络请求。
        cancelConnection?()
        cancelConnection = nil
        task?.cancel()
        task = nil
        target = nil
        content = nil
        preview = ""
        errorMessage = nil
        isGenerating = false
    }

    deinit {
        task?.cancel()
        cancelConnection?()
    }
}
