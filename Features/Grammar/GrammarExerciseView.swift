import SwiftUI

/// 单道语法练习卡片：严格遵循原型单题布局与 Speaker 设计系统，全面替换系统默认按钮和边框样式。
/// 本视图不持有标准答案、不在客户端判分，所有题型（选择、填空、排序、改错）均交由 GrammarDetailModel 统一提交。
@MainActor
struct GrammarExerciseView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var model: GrammarDetailModel
    let exercise: GrammarExercise
    /// 当前题在练习列表中的下标（0-based），用于首行显示“题型 · i / N”。
    var exerciseIndex: Int = 0
    /// 本语法点下的练习总题数。
    var totalExercises: Int = 1
    /// 当前是否允许切换题目（存在待确认提交或提交中时为 false）。
    var canSwitchExercise: Bool = false
    /// 切换到指定题号下标的回调；单题场景可为 nil。
    var onSelectExercise: ((Int) -> Void)? = nil
    let onAttemptSaved: () async -> Void

    private var answer: Binding<String> {
        Binding(
            get: { model.answers[exercise.id] ?? "" },
            set: { model.updateAnswer($0, exerciseId: exercise.id) }
        )
    }

    private var safeTotal: Int { max(totalExercises, 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            cardHeader

            // 题干升级为 18pt 粗体，与原型 h2 视觉层级一致，支持长按复制。
            Text(exercise.prompt)
                .designFont(Tokens.Typography.titleSmall.size, relativeTo: .title3, weight: .bold)
                .foregroundStyle(palette.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.bottom, Tokens.Spacing.xxs)

            options

            if exercise.type != "CHOICE" {
                textAnswerField
            }

            // 满宽 Speaker 主按钮，彻底替代旧的系统 .borderedProminent 样式。
            Button {
                Task {
                    if await model.submit(exerciseId: exercise.id) { await onAttemptSaved() }
                }
            } label: {
                Text("提交答案").frame(maxWidth: .infinity)
            }
            .buttonStyle(.appPrimary)
            .disabled(!model.canSubmit(exercise.id))
            .accessibilityIdentifier("grammar.submit.\(exercise.id)")

            if model.submittingId == exercise.id {
                ProgressView("正在提交答案…")
                    .progressViewStyle(AppProgressViewStyle())
            }

            if let result = model.results[exercise.id] {
                resultSection(result)
            }

            historySection

            Text("每个版本分别记录首答，历史中的旧版成绩不占新版首答。")
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                .foregroundStyle(palette.textSecondary.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
    }

    /// 卡片首行：左侧显示“题型 · 当前题号 / 总题数”，右侧显示版本标签；多题时附紧凑前/后切换按钮。
    private var cardHeader: some View {
        HStack(alignment: .center, spacing: Tokens.Spacing.xs) {
            Text("\(exercise.typeTitle) · \(exerciseIndex + 1) / \(safeTotal)")
                .designFont(Tokens.Typography.labelSmall.size, relativeTo: .caption, weight: .medium)
                .foregroundStyle(palette.textSecondary.color)
                .monospacedDigit()

            Spacer(minLength: Tokens.Spacing.xs)

            Text("v\(exercise.version)")
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                .foregroundStyle(palette.textSecondary.color)

            if safeTotal > 1, let onSelectExercise {
                HStack(spacing: Tokens.Spacing.xxs) {
                    Button {
                        onSelectExercise(GrammarExercisePager.previousIndex(before: exerciseIndex, total: safeTotal))
                    } label: {
                        Image(systemName: "chevron.left")
                            .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .semibold)
                            .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                            .foregroundStyle(canSwitchExercise ? palette.accentText.color : palette.textSecondary.color)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSwitchExercise)
                    .accessibilityLabel("上一题")
                    .accessibilityIdentifier("grammar.previous")

                    Button {
                        onSelectExercise(GrammarExercisePager.nextIndex(after: exerciseIndex, total: safeTotal))
                    } label: {
                        Image(systemName: "chevron.right")
                            .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .semibold)
                            .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                            .foregroundStyle(canSwitchExercise ? palette.accentText.color : palette.textSecondary.color)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSwitchExercise)
                    .accessibilityLabel("下一题")
                    .accessibilityIdentifier("grammar.switchNext")
                }
            }
        }
    }

    /// 非选择题的统一 Speaker 文本输入框（替换旧的 .roundedBorder）。
    private var textAnswerField: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            TextField(exercise.type == "FILL" ? "填写答案" : "输入完整句子", text: answer, axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.plain)
                .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
                .foregroundStyle(palette.textPrimary.color)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(!model.canEdit)
                .padding(.horizontal, Tokens.Spacing.md)
                .padding(.vertical, Tokens.Spacing.sm)
                .frame(minHeight: 48, alignment: .topLeading)
                .background(palette.background.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                .overlay {
                    RoundedRectangle(cornerRadius: Tokens.Radius.button)
                        .stroke(palette.border.color, lineWidth: 1)
                }
                .accessibilityIdentifier("grammar.answer.\(exercise.id)")

            Text("请输入简短答案。大小写和标点会影响判分；答案过长时请适当缩短。")
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                .foregroundStyle(palette.textSecondary.color)
        }
    }

    /// 提交反馈区：分隔线 + 带红绿语义色的结论与解析 + 多题时的原型同款满宽“下一题”按钮。
    private func resultSection(_ result: GrammarAttempt) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            Rectangle()
                .fill(palette.border.color)
                .frame(height: 1)
                .padding(.vertical, Tokens.Spacing.xxs)

            GrammarAttemptView(attempt: result, currentVersion: exercise.version)

            if safeTotal > 1, let onSelectExercise {
                let isLast = exerciseIndex + 1 >= safeTotal
                Button {
                    onSelectExercise(GrammarExercisePager.nextIndex(after: exerciseIndex, total: safeTotal))
                } label: {
                    Text(isLast ? "重新浏览第 1 题" : "下一题").frame(maxWidth: .infinity)
                }
                .buttonStyle(.appPrimary)
                .disabled(!canSwitchExercise)
                .accessibilityIdentifier("grammar.next")
            }
        }
        .accessibilityIdentifier("grammar.result.\(exercise.id)")
    }

    /// 折叠的本题答题历史：默认收起，保持主练习卡片简洁清爽。
    private var historySection: some View {
        DisclosureGroup("答题历史（最近 \(exercise.history.count) 次）") {
            VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                if exercise.history.isEmpty {
                    Text("未作答")
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                        .foregroundStyle(palette.textSecondary.color)
                }
                ForEach(exercise.history) { attempt in
                    AppHairline()
                    GrammarAttemptView(attempt: attempt, currentVersion: exercise.version)
                }
            }
            .padding(.top, Tokens.Spacing.xs)
        }
        .accessibilityIdentifier("grammar.history.\(exercise.id)")
    }

    @ViewBuilder
    private var options: some View {
        if exercise.type == "ORDER" {
            Text("按顺序点选词块，或直接编辑下方完整句子。")
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                .foregroundStyle(palette.textSecondary.color)
        }

        ForEach(Array(exercise.options.enumerated()), id: \.offset) { index, option in
            if exercise.type == "CHOICE" {
                choiceOptionButton(option)
            } else if exercise.type == "ORDER" {
                orderTokenButton(option, index: index)
            } else {
                // 即使填空或改错将来带有提示选项，也完整展示，避免因题型不同丢失字段。
                Text(option)
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                    .foregroundStyle(palette.textSecondary.color)
                    .textSelection(.enabled)
            }
        }

        if exercise.type == "ORDER" {
            // 清空是独立操作；在文本框中手工删字不会顺带取消已点选的词块索引。
            Button("清空词块与答案") { model.resetOrder(exerciseId: exercise.id) }
                .designFont(Tokens.Typography.labelSmall.size, relativeTo: .subheadline, weight: .medium)
                .foregroundStyle(model.canEdit ? palette.accentText.color : palette.textSecondary.color)
                .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                .disabled(!model.canEdit)
        }
    }

    /// 原型风格的选择题全宽圆角按钮：
    /// 未选为浅蓝底（surfaceBlue）+ 主色字；已选为主色底（primary）+ 白字；
    /// 已提交且正好是当前选项时，右侧附加带白色底衬的绿勾（success）或红叉（error）。
    private func choiceOptionButton(_ option: String) -> some View {
        let state = GrammarExercisePager.choiceState(
            option: option,
            currentAnswer: answer.wrappedValue,
            latestResult: model.results[exercise.id]
        )
        let backgroundColor = state.isHighlighted ? palette.accentText.color : palette.surfaceBlue.color
        let foregroundColor = state.isHighlighted ? palette.onPrimary.color : palette.accentText.color

        return Button {
            model.updateAnswer(option, exerciseId: exercise.id)
        } label: {
            HStack(alignment: .center, spacing: Tokens.Spacing.sm) {
                Text(option)
                    .designFont(
                        Tokens.Typography.bodyTextMedium.size,
                        relativeTo: .body,
                        weight: state.isHighlighted ? .semibold : .medium
                    )
                    .foregroundStyle(foregroundColor)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                // 已提交且恰好对应本次选中的选项时，在右侧叠加清晰的对错徽章。
                if state == .submittedCorrect {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(palette.success.color)
                        .background(Circle().fill(palette.onPrimary.color))
                        .accessibilityLabel("回答正确")
                } else if state == .submittedWrong {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(palette.error.color)
                        .background(Circle().fill(palette.onPrimary.color))
                        .accessibilityLabel("回答错误")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, Tokens.Spacing.sm)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.button))
        }
        .buttonStyle(.plain)
        .disabled(!model.canEdit)
        .accessibilityAddTraits(state.isHighlighted ? .isSelected : [])
    }

    /// 排序题（ORDER）词块按钮：统一使用 Speaker 浅蓝/描边圆角按钮替代系统 .bordered。
    private func orderTokenButton(_ option: String, index: Int) -> some View {
        let isUsed = (model.selectedTokens[exercise.id] ?? []).contains(index)
        return Button {
            model.appendToken(at: index, exerciseId: exercise.id)
        } label: {
            HStack(spacing: Tokens.Spacing.sm) {
                Text(option)
                    .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body, weight: .medium)
                    .foregroundStyle(isUsed ? palette.textSecondary.color : palette.accentText.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if isUsed {
                    Image(systemName: "checkmark")
                        .foregroundStyle(palette.success.color)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, Tokens.Spacing.sm)
            .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize, alignment: .leading)
            .background(
                isUsed ? palette.background.color : palette.surfaceBlue.color,
                in: RoundedRectangle(cornerRadius: Tokens.Radius.button)
            )
            .overlay {
                if isUsed {
                    RoundedRectangle(cornerRadius: Tokens.Radius.button)
                        .stroke(palette.border.color, lineWidth: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.button))
        }
        .buttonStyle(.plain)
        .disabled(!model.canEdit || isUsed)
    }
}

/// 回执和历史复用同一展示，答案、解析、正确与首答标记均来自服务端返回的这一条记录。
struct GrammarAttemptView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let attempt: GrammarAttempt
    let currentVersion: Int

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            // 结论行使用 Speaker 成功绿 / 错误红，并配合图标与文字同时传达结果。
            Label(
                "\(attempt.correct ? "回答正确" : "再想一想") · \(attempt.attemptText)",
                systemImage: attempt.correct ? "checkmark.circle.fill" : "xmark.circle.fill"
            )
            .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
            .foregroundStyle(attempt.correct ? palette.success.color : palette.error.color)

            Text("版本 \(attempt.exerciseVersion)\(attempt.exerciseVersion == currentVersion ? "（当前版本）" : "（旧版本）")")
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                .foregroundStyle(palette.textSecondary.color)

            if let date = attempt.date {
                Text(date.formatted(date: .abbreviated, time: .standard))
                    .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                    .foregroundStyle(palette.textSecondary.color)
            } else {
                // 不可解析的时间仍保留原值，不能悄悄显示为当前时间或隐藏整条历史。
                Text(attempt.createdAt)
                    .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                    .foregroundStyle(palette.textSecondary.color)
            }

            Text("你的答案：\(attempt.answer)")
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
            Text("参考答案：\(attempt.expectedAnswer ?? "未提供")")
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
            Text("解析：\(attempt.explanation ?? "未提供")")
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                .foregroundStyle(palette.textSecondary.color)
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
