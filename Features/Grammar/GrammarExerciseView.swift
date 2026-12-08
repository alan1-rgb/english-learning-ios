import SwiftUI

/// 输入控件不比较标准答案；选择、排序、填空和改错最终都交给同一服务端提交入口。
@MainActor
struct GrammarExerciseView: View {
    @ObservedObject var model: GrammarDetailModel
    let exercise: GrammarExercise
    let onAttemptSaved: () async -> Void

    private var answer: Binding<String> {
        Binding(get: { model.answers[exercise.id] ?? "" },
                set: { model.updateAnswer($0, exerciseId: exercise.id) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            Text("\(exercise.typeTitle) · 版本 \(exercise.version)")
                .foregroundStyle(Tokens.Colors.textSecondary)
            Text(exercise.prompt).fontWeight(.semibold).textSelection(.enabled)
            options
            if exercise.type != "CHOICE" {
                TextField(exercise.type == "FILL" ? "填写答案" : "输入完整句子", text: answer, axis: .vertical)
                    .lineLimit(2...6)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(!model.canEdit)
                    .accessibilityIdentifier("grammar.answer.\(exercise.id)")
                Text("请输入简短答案。大小写和标点会影响判分；答案过长时请适当缩短。")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.textSecondary)
            }
            Button("提交答案") {
                Task {
                    if await model.submit(exerciseId: exercise.id) { await onAttemptSaved() }
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!model.canSubmit(exercise.id))
            .accessibilityIdentifier("grammar.submit.\(exercise.id)")
            if model.submittingId == exercise.id { ProgressView("正在提交答案…") }
            if let result = model.results[exercise.id] {
                VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                    Text("上次提交结果").fontWeight(.semibold)
                    GrammarAttemptView(attempt: result, currentVersion: exercise.version)
                }
                .accessibilityIdentifier("grammar.result.\(exercise.id)")
            }
            DisclosureGroup("答题历史（最近 \(exercise.history.count) 次）") {
                VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                    if exercise.history.isEmpty { Text("未作答") }
                    ForEach(exercise.history) { attempt in
                        Divider()
                        GrammarAttemptView(attempt: attempt, currentVersion: exercise.version)
                    }
                }
                .padding(.top, Tokens.Spacing.sm)
            }
            .accessibilityIdentifier("grammar.history.\(exercise.id)")
            Text("每个版本分别记录首答，历史中的旧版成绩不占新版首答。")
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(Tokens.Colors.textSecondary)
        }
        .padding(Tokens.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
    }

    @ViewBuilder
    private var options: some View {
        if exercise.type == "ORDER" {
            Text("按顺序点选词块，或直接编辑下方完整句子。")
        }
        ForEach(Array(exercise.options.enumerated()), id: \.offset) { index, option in
            if exercise.type == "CHOICE" {
                Button {
                    model.updateAnswer(option, exerciseId: exercise.id)
                } label: {
                    HStack(alignment: .top) {
                        Image(systemName: answer.wrappedValue == option ? "largecircle.fill.circle" : "circle")
                        Text(option).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!model.canEdit)
                .accessibilityAddTraits(answer.wrappedValue == option ? .isSelected : [])
            } else if exercise.type == "ORDER" {
                Button {
                    model.appendToken(at: index, exerciseId: exercise.id)
                } label: {
                    HStack {
                        Text(option).frame(maxWidth: .infinity, alignment: .leading)
                        if (model.selectedTokens[exercise.id] ?? []).contains(index) {
                            Image(systemName: "checkmark")
                        }
                    }
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .buttonStyle(.bordered)
                .disabled(!model.canEdit || (model.selectedTokens[exercise.id] ?? []).contains(index))
            } else {
                // 即使填空或改错将来带有提示选项，也完整显示，不能因为题型不同而丢字段。
                Text(option).textSelection(.enabled)
            }
        }
        if exercise.type == "ORDER" {
            // 清空是独立操作；用户在文本框中删字不会顺带取消已有的词块选择。
            Button("清空词块与答案") { model.resetOrder(exerciseId: exercise.id) }
                .disabled(!model.canEdit)
        }
    }
}

/// 回执和历史复用同一展示，答案、解析、正确与首答标记均来自这一条服务端记录。
struct GrammarAttemptView: View {
    let attempt: GrammarAttempt
    let currentVersion: Int

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Label("\(attempt.resultText) · \(attempt.attemptText)",
                  systemImage: attempt.correct ? "checkmark.circle" : "xmark.circle")
                .fontWeight(.semibold)
            Text("版本 \(attempt.exerciseVersion)\(attempt.exerciseVersion == currentVersion ? "（当前版本）" : "（旧版本）")")
            if let date = attempt.date {
                Text(date.formatted(date: .abbreviated, time: .standard))
                    .foregroundStyle(Tokens.Colors.textSecondary)
            } else {
                // 不可解析的时间仍保留原值，不能悄悄显示为当前时间或隐藏整条历史。
                Text(attempt.createdAt).foregroundStyle(Tokens.Colors.textSecondary)
            }
            Text("你的答案：\(attempt.answer)")
            Text("参考答案：\(attempt.expectedAnswer ?? "未提供")")
            Text("解析：\(attempt.explanation ?? "未提供")")
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
