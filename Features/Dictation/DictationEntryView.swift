import SwiftUI

/// 入口保留同一个听写模型，返回课文时可以立即显示提交后刷新的全局统计。
@MainActor
struct DictationEntryView: View {
    @StateObject private var model: DictationModel
    private let service: LessonsService

    init(lesson: LessonDetail, service: LessonsService) {
        self.service = service
        _model = StateObject(wrappedValue: DictationModel(lesson: lesson, service: service.dictationService))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            NavigationLink {
                DictationView(model: model, service: service)
            } label: {
                Label("逐句听写", systemImage: "headphones")
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            }
            .disabled(model.lesson.sentences.isEmpty || !(1...100).contains(model.lesson.version))
            .accessibilityIdentifier("lesson.dictation.open")
            DictationSummaryView(model: model)
        }
        .task { await model.loadSummary() }
    }
}

/// 用普通文字交代统计范围，避免把全账号汇总误认为本课或当前内容版本的成绩。
@MainActor
struct DictationSummaryView: View {
    @ObservedObject var model: DictationModel

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            if let summary = model.summary {
                // 使用 textTertiary（浅色 #68736A / 深色 #94A598）替代过淡的 textSecondary，
                // 保证全账号听写统计说明在浅色和深色外观下都清晰可读。
                Text("全部课文：首答 \(summary.firstAttempts) 次，首答正确 \(summary.firstCorrect) 次，重试 \(summary.retries) 次。")
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .accessibilityIdentifier("dictation.summary")
            }
            if model.isLoadingSummary { ProgressView("正在读取听写统计…") }
            if let error = model.summaryError {
                Text(error)
                Button("重试统计") { Task { await model.loadSummary() } }
                    .disabled(model.isLoadingSummary)
            }
        }
    }
}
