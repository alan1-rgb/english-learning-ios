import Combine
import Foundation

/// 搜索任务由视图的 .task(id:) 管理；输入改变会取消旧任务，300 毫秒内连续输入只请求最后一次。
/// 测试可注入手动时钟，验证“尚未到期不请求”，不依赖 CI 机器是否恰好足够快。
@MainActor
final class DictionarySearchModel: ObservableObject {
    enum Phase: Equatable {
        case idle, waiting, loading, results, empty, failed
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var results: [DictionaryWord] = []
    private let fetch: (String) async throws -> [DictionaryWord]
    private let debounce: () async throws -> Void
    private var generation = UUID()

    init(fetch: @escaping (String) async throws -> [DictionaryWord],
         debounce: @escaping () async throws -> Void = { try await Task.sleep(nanoseconds: 300_000_000) }) {
        self.fetch = fetch
        self.debounce = debounce
    }

    func search(_ input: String) async {
        generation = UUID()
        let request = generation
        // 只裁掉首尾空白；词形还原、大小写匹配、有道兜底全部由服务端决定。
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        results = []
        guard !query.isEmpty else { phase = .idle; return }
        phase = .waiting
        do {
            try await debounce()
            try Task.checkCancellation()
            guard generation == request else { return }
            phase = .loading
            let words = try await fetch(query)
            try Task.checkCancellation()
            // 即使底层忽略取消且旧请求较晚返回，也不能覆盖新搜索的结果。
            guard generation == request else { return }
            results = words
            phase = words.isEmpty ? .empty : .results
        } catch {
            guard generation == request else { return }
            if error is CancellationError || Task.isCancelled {
                phase = .idle
            } else {
                phase = .failed
            }
        }
    }

    func cancel() {
        // 失效代次与 Task.cancel 配合使用；页面离开后迟到的响应不再改变状态。
        generation = UUID()
        if phase == .loading || phase == .waiting { phase = .idle }
    }
}
