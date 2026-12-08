import SwiftUI

/// 拼写也使用剩余屏高：判定前显示题面和输入，判定后换成结果与评级/纠错，不纵向堆叠旧表单。
/// 首次答案仍由 StudyModel 冻结，收起输入框不会丢失它，也不会把纠错当作正式成绩。
@MainActor
struct SpellingCardView: View {
    @ObservedObject var model: StudyModel
    var onEditingChanged: (Bool) -> Void = { _ in }
    @FocusState private var focusedField: Field?
    @State private var showingPrompt = false

    private enum Field: Hashable { case answer, correction }

    var body: some View {
        VStack(spacing: Tokens.Spacing.xs) {
            if focusedField == nil {
                // 长释义只取可容纳的题面摘要；点题面可读全文，但不会输出英文答案。
                Button { showingPrompt = true } label: {
                    Text(model.spellingPrompt ?? (model.word == nil ? "正在读取释义…" : "该词暂无释义，请切换闪卡学习。"))
                        .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                        .lineLimit(2).minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("study.spelling.prompt")
            } else {
                // 键盘弹出后保留一行题面，用户输入时仍能对照释义；收起键盘可再次展开全文。
                Text(model.spellingPrompt ?? "正在读取释义…")
                    .font(.caption).lineLimit(1)
                    .accessibilityIdentifier("study.spelling.prompt")
            }
            if let check = model.spellingCheck {
                result(correct: check.correct)
                if check.correct { ratingChoices }
                else { correctionForm }
                Spacer(minLength: 0)
                Button {
                    focusedField = nil
                    Task { await model.submitSpelling() }
                } label: {
                    Text(model.isSubmitting ? "正在保存…" : "保存并下一词 · \(model.spellingIntervalText)")
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canSubmitSpelling)
                .accessibilityHint("只保存首次答案与评级，纠错不改变成绩")
                .accessibilityIdentifier("study.spelling.next")
            } else {
                Spacer(minLength: 0)
                answerForm
                Spacer(minLength: 0)
            }
        }
        .padding(Tokens.Spacing.xs)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .accessibilityIdentifier("study.spelling.card")
        .onChange(of: focusedField) { onEditingChanged($0 != nil) }
        .onDisappear { onEditingChanged(false) }
        .alert("拼写题面", isPresented: $showingPrompt) {
            Button("返回作答", role: .cancel) { }
        } message: {
            Text(model.spellingPrompt ?? "暂无释义")
        }
    }

    private var answerForm: some View {
        VStack(spacing: Tokens.Spacing.xs) {
            TextField("根据释义输入英文单词", text: Binding(get: { model.answer }, set: model.updateAnswer))
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.done)
                .focused($focusedField, equals: .answer)
                .disabled(!model.canEditAnswer)
                .onSubmit(checkAnswer)
                .frame(minHeight: 44)
                .accessibilityLabel("首次拼写答案")
                .accessibilityIdentifier("study.spelling.answer")
            if model.answer.utf16.count > 255 {
                Text("答案过长，请缩短后检查。")
                    .font(.caption).foregroundStyle(Tokens.Colors.error)
            }
            Button(action: checkAnswer) {
                Text(model.isCheckingSpelling ? "正在判定…" : (model.firstAnswer == nil ? "检查拼写" : "重试首次拼写判定"))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!model.canCheckSpelling)
            .accessibilityIdentifier("study.spelling.check")
        }
    }

    private func result(correct: Bool) -> some View {
        VStack(spacing: Tokens.Spacing.xxs) {
            if focusedField == nil {
                Label(correct ? "首次正确" : "首次错误 · 按忘记保存",
                      systemImage: correct ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(correct ? Tokens.Colors.success : Tokens.Colors.error)
                Text("首次答案：\(model.firstAnswer ?? "")")
                    .font(.caption).lineLimit(1)
            }
            if let word = model.word {
                // 只有 practice 成功后才创建答案文字，网络失败时不能提前揭晓。
                Text(word.word)
                    .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .bold)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .accessibilityIdentifier("study.spelling.solution")
            }
        }
    }

    private var correctionForm: some View {
        VStack(spacing: Tokens.Spacing.xxs) {
            HStack(spacing: Tokens.Spacing.xs) {
                TextField("再拼一次（仅纠错）", text: Binding(get: { model.correction }, set: model.updateCorrection))
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .submitLabel(.done)
                    .focused($focusedField, equals: .correction)
                    .disabled(!model.canSubmitSpelling)
                    .onSubmit(checkCorrection)
                    .frame(minHeight: 44)
                    .accessibilityLabel("纠错答案，不改变首次成绩")
                    .accessibilityIdentifier("study.spelling.correction")
                Button("检查", action: checkCorrection)
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(!model.canCorrectSpelling)
                    .accessibilityIdentifier("study.spelling.correct")
            }
            if model.correction.utf16.count > 255 {
                Text("纠错答案过长，请缩短后检查。")
                    .font(.caption).foregroundStyle(Tokens.Colors.error)
            } else if let check = model.correctionCheck {
                Text(check.correct ? "纠错正确，首次成绩不变" : "还不正确，请对照答案再试")
                    .font(.caption)
                    .foregroundStyle(check.correct ? Tokens.Colors.success : Tokens.Colors.error)
            }
        }
    }

    private var ratingChoices: some View {
        HStack(spacing: Tokens.Spacing.xxs) {
            ForEach(model.shownSpellingRatings) { rating in
                Button { model.selectSpellingRating(rating) } label: {
                    VStack(spacing: Tokens.Spacing.xxs) {
                        Text(rating.compactTitle).fontWeight(.semibold)
                        Text(model.preview?.intervalText(for: rating) ?? "读取中…").font(.caption)
                    }
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(Tokens.Spacing.xxs)
                    .background(model.spellingRating == rating ? Tokens.Colors.surfaceBlue : Tokens.Colors.background,
                                in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                    .overlay {
                        RoundedRectangle(cornerRadius: Tokens.Radius.button)
                            .strokeBorder(model.spellingRating == rating ? Tokens.Colors.primary : .clear, lineWidth: 2)
                    }
                }
                .buttonStyle(.plain)
                .disabled(!model.canSubmitSpelling)
                .accessibilityAddTraits(model.spellingRating == rating ? .isSelected : [])
                .accessibilityIdentifier("study.spelling.rating.\(rating.rawValue)")
            }
        }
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
