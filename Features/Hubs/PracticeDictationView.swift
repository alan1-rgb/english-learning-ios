import SwiftUI

/// 由首页栈持有，返回练习中心时不销毁本次作答。相同课文、版本和句子才能复用草稿。
@MainActor
final class PracticeDictationSession: ObservableObject {
    private var current: DictationModel?

    func resetDraftForReading() {
        // 与原型 readLesson 一致，重新阅读时清除旧草稿，但须保留正在提交或等待确认的请求。
        if current?.canSelect == true { current = nil }
    }

    func prepare(_ lesson: LessonDetail, service: LessonsService) throws -> DictationModel {
        let index = lesson.restoredProgress.sentenceIndex
        // selectSentence 对越界请求会直接返回。先检查范围，避免错误地打开默认的第 1 句。
        guard lesson.sentences.indices.contains(index), index < 200, (1...100).contains(lesson.version) else {
            throw APIError.invalidResponse
        }
        if let current {
            if current.lesson.id == lesson.id && current.lesson.version == lesson.version {
                if current.sentenceIndex == index || !current.canSelect { return current }
            }
            // 不能用其他课文覆盖尚未确认的答案和幂等键。
            guard current.canSelect else { throw APIError.invalidResponse }
        }
        let model = DictationModel(lesson: lesson, service: service.dictationService)
        model.selectSentence(index)
        current = model
        return model
    }
}

/// 直接加载当前句，不必先创建阅读器。只读正文不会触发自动播放或写入新的浏览记录。
@MainActor
struct PracticeDictationView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let id: String
    let service: LessonsService
    let session: PracticeDictationSession
    @State private var model: DictationModel?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        Group {
            if let model {
                DictationView(model: model, service: service)
                    .task { await model.loadSummary() }
            } else if failed {
                VStack {
                    Text("当前课文或句子暂时无法听写。")
                        .foregroundStyle(palette.error.color)
                    Button("重试加载") { failed = false; retry += 1 }
                }
            } else {
                ProgressView("正在读取课文…")
            }
        }
        .navigationTitle("逐句听写")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task(id: retry) {
            guard model == nil else { return }
            do {
                // 等阅读页退出时的保存完成，否则刚切换的句子还没有写入服务器。
                await service.progressSaver(lessonId: id).flush()
                try Task.checkCancellation()
                let detail = try await service.lesson(id: id)
                try Task.checkCancellation()
                guard detail.id == id else { throw APIError.invalidResponse }
                model = try session.prepare(detail, service: service)
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
