import SwiftUI

/// 拼写卡按内容自然撑高，不沿用闪卡的固定纵横比；键盘和大字体由外层 ScrollView 承接。
/// 判定前只创建释义和输入框，英文答案既不在视觉树中，也不会被 VoiceOver 提前读出。
@MainActor
struct SpellingCardView: View {
    @ObservedObject var model: StudyModel
    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case answer, correction }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.lg) {
            Text("根据释义拼写单词")
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(Tokens.Colors.textSecondary)
            Text(model.spellingPrompt ?? (model.word == nil ? "正在读取释义…" : "该词暂无释义，请切换闪卡学习。"))
                .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("study.spelling.prompt")

            answerForm
            if let check = model.spellingCheck {
                feedback(correct: check.correct,
                         title: check.correct ? "首次拼写正确" : "首次拼写错误")
                if let word = model.word {
                    // 正确拼写只在服务端首次判定成功返回后揭晓；网络失败不提前公布答案。
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                        Text("正确拼写")
                            .foregroundStyle(Tokens.Colors.textSecondary)
                        Text(word.word)
                            .designFont(Tokens.Typography.titleSize, relativeTo: .largeTitle, weight: .bold)
                            .textSelection(.enabled)
                    }
                    .accessibilityIdentifier("study.spelling.solution")
                }
                if check.correct {
                    ratingChoices
                } else {
                    Text("首次错误将按 Again 保存。纠错仅供练习，不改变首次成绩。")
                        .foregroundStyle(Tokens.Colors.textSecondary)
                    correctionForm
                }
                Text("预计下次复习：\(model.spellingIntervalText)")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.textSecondary)
                // “下一词”是正式计分入口；纠错按钮为次级，避免用户误把纠错当作提交成绩。
                Button {
                    focusedField = nil
                    Task { await model.submitSpelling() }
                } label: {
                    Label(model.isSubmitting ? "正在保存…" : "下一词", systemImage: "arrow.right")
                        .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .buttonStyle(.borderedProminent)
                .tint(Tokens.Colors.primary)
                .foregroundStyle(Tokens.Colors.onPrimary)
                .disabled(!model.canSubmitSpelling)
                .accessibilityHint("保存首次答案与评级，成功后进入下一词")
                .accessibilityIdentifier("study.spelling.next")
            }
        }
        .padding(Tokens.Spacing.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: Tokens.Radius.card)
                .strokeBorder(Tokens.Colors.primary.opacity(0.15), lineWidth: 1)
        }
        .accessibilityIdentifier("study.spelling.card")
    }

    private var answerForm: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            Text("输入英文单词")
            TextField("英文单词", text: Binding(get: { model.answer }, set: model.updateAnswer))
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.done)
                .focused($focusedField, equals: .answer)
                .disabled(!model.canEditAnswer)
                .onSubmit(checkAnswer)
                .accessibilityLabel("首次拼写答案")
                .accessibilityIdentifier("study.spelling.answer")
            if model.answer.utf16.count > 255 {
                Text("答案过长，请缩短后检查。")
                    // 输入错误与判定错误共用 Speaker 错误色，避免系统红色绕过主题令牌。
                    .foregroundStyle(Tokens.Colors.error)
            }
            if model.spellingCheck == nil {
                Button(action: checkAnswer) {
                    Text(model.isCheckingSpelling ? "正在判定…" : (model.firstAnswer == nil ? "检查拼写" : "重试首次拼写判定"))
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .buttonStyle(.borderedProminent)
                .tint(Tokens.Colors.primary)
                .foregroundStyle(Tokens.Colors.onPrimary)
                .disabled(!model.canCheckSpelling)
                .accessibilityIdentifier("study.spelling.check")
            }
        }
    }

    private var correctionForm: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            Text("再拼一次（仅纠错）")
            TextField("重新输入英文单词", text: Binding(get: { model.correction }, set: model.updateCorrection))
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.done)
                .focused($focusedField, equals: .correction)
                // 超长输入只禁用检查，仍允许编辑以便删减；网络期间才锁定输入。
                .disabled(!model.canSubmitSpelling)
                .onSubmit(checkCorrection)
                .accessibilityLabel("纠错答案，不改变首次成绩")
                .accessibilityIdentifier("study.spelling.correction")
            if model.correction.utf16.count > 255 {
                Text("纠错答案过长，请缩短后检查。")
                    // 输入错误与判定错误共用 Speaker 错误色，避免系统红色绕过主题令牌。
                    .foregroundStyle(Tokens.Colors.error)
            }
            Button(model.isCheckingSpelling ? "正在判定…" : "检查纠错", action: checkCorrection)
                .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                .buttonStyle(.bordered)
                .tint(Tokens.Colors.primary)
                .disabled(!model.canCorrectSpelling)
                .accessibilityIdentifier("study.spelling.correct")
            if let check = model.correctionCheck {
                feedback(correct: check.correct,
                         title: check.correct ? "纠错正确，首次成绩保持不变" : "还不正确，请对照正确拼写再试一次")
            }
        }
    }

    private var ratingChoices: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            Text("选择回忆难度")
            // 纵向三档适配窄屏和辅助功能字号，全部仅作选择；主按钮统一负责正式提交。
            ForEach(model.shownSpellingRatings) { rating in
                Button {
                    model.selectSpellingRating(rating)
                } label: {
                    HStack(spacing: Tokens.Spacing.sm) {
                        Image(systemName: model.spellingRating == rating ? "checkmark.circle.fill" : "circle")
                        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                            Text("\(rating.rawValue) · \(rating.title)")
                            Text(model.preview?.intervalText(for: rating) ?? "正在读取…")
                                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .buttonStyle(.bordered)
                .tint(Tokens.Colors.primary)
                .disabled(!model.canSubmitSpelling)
                .accessibilityAddTraits(model.spellingRating == rating ? .isSelected : [])
                .accessibilityIdentifier("study.spelling.rating.\(rating.rawValue)")
            }
        }
    }

    private func feedback(correct: Bool, title: String) -> some View {
        // 图标和文字共同表达结果，避免只靠颜色区分；成功/错误色来自 Speaker 令牌。
        // 保留既有反馈组件，没有 Figma 实测依据时不添加或声称来自其他文件的反馈形态。
        Label(title, systemImage: correct ? "checkmark.circle.fill" : "xmark.circle.fill")
            .fontWeight(.semibold)
            .foregroundStyle(correct ? Tokens.Colors.success : Tokens.Colors.error)
            .padding(Tokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background((correct ? Tokens.Colors.success : Tokens.Colors.error).opacity(0.10),
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
            .accessibilityElement(children: .combine)
    }

    private func checkAnswer() {
        focusedField = nil
        Task { await model.checkSpelling() }
    }

    private func checkCorrection() {
        focusedField = nil
        Task { await model.checkCorrection() }
    }
}
