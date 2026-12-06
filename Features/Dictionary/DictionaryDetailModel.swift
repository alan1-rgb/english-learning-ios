import Combine
import Foundation

/// 详情始终读取 /words/{id}，不能把搜索摘要当成完整词条。
@MainActor
final class DictionaryDetailModel: ObservableObject {
    @Published private(set) var word: DictionaryWord?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    private let fetch: (String) async throws -> DictionaryWord
    private var generation = UUID()

    init(fetch: @escaping (String) async throws -> DictionaryWord) {
        self.fetch = fetch
    }

    func load(id: String) async {
        generation = UUID()
        let request = generation
        word = nil
        errorMessage = nil
        isLoading = true
        defer { if generation == request { isLoading = false } }
        do {
            let value = try await fetch(id)
            try Task.checkCancellation()
            guard generation == request else { return }
            word = value
        } catch {
            guard generation == request, !(error is CancellationError), !Task.isCancelled else { return }
            if case APIError.http(let status, _, _) = error, status == 404 {
                errorMessage = "该词条已不存在，请返回重新搜索。"
            } else {
                errorMessage = "词条加载失败，请检查网络后重试。"
            }
        }
    }

    func cancel() {
        generation = UUID()
        isLoading = false
    }
}
