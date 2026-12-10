import SwiftUI

/// 字母格是完整输入的可滚动预览；下方保留系统 TextField，支持光标、选区、粘贴和硬件键盘。
/// 不使用隐藏输入框或按答案长度截取文本，避免长词、空格和用户粘贴的原始内容被悄悄改写。
struct SpellingLetterInput<Field: Hashable>: View {
    @Binding var text: String
    let expectedCount: Int
    // 焦点由父卡片持有；外部收键盘信号可以同时关闭首次输入与纠错输入。
    let focus: FocusState<Field?>.Binding
    let field: Field
    let isEnabled: Bool
    let onSubmit: () -> Void
    @ScaledMetric(relativeTo: .body) private var cellWidth: CGFloat = 32
    @ScaledMetric(relativeTo: .body) private var cellHeight: CGFloat = 44

    var body: some View {
        VStack(spacing: Tokens.Spacing.xxs) {
            GeometryReader { geometry in
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: true) {
                        // 长粘贴内容按需创建可见格子，不一次构造整排离屏视图。
                        LazyHStack(spacing: Tokens.Spacing.xxs) {
                            // 显示全部已输入字符；答案长度只决定空格数量，不作为输入长度上限。
                            // 至少保留一个空格提示可输入，超长词由横向滚动承接，不压缩成难以辨认的小字。
                            let letters = Array(text)
                            ForEach(0..<max(1, max(expectedCount, letters.count)), id: \.self) { index in
                                Text(index < letters.count ? display(letters[index]) : " ")
                                    .designFont(Tokens.Typography.titleMedium.size, relativeTo: .body, weight: .semibold)
                                    .frame(width: cellWidth, height: cellHeight)
                                    .background(Tokens.Colors.background, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: Tokens.Radius.button)
                                            .strokeBorder(focus.wrappedValue == field ? Tokens.Colors.primary : Tokens.Colors.border, lineWidth: 1)
                                    }
                                    .id(index)
                            }
                        }
                        .frame(minWidth: geometry.size.width)
                    }
                    // 这里只展示用户输入和空格，不把正确单词传给辅助功能；真实输入框负责读出当前内容。
                    .accessibilityHidden(true)
                    .onChange(of: text) { value in
                        proxy.scrollTo(max(0, value.count - 1), anchor: .trailing)
                    }
                }
            }
            .frame(height: cellHeight + Tokens.Spacing.xxs)
            .contentShape(Rectangle())
            .onTapGesture { if isEnabled { focus.wrappedValue = field } }
            .studyMeasured("study.spelling.letters")

            TextField("输入或编辑拼写", text: $text)
                .textFieldStyle(.plain)
                .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.done)
                .focused(focus, equals: field)
                .disabled(!isEnabled)
                .onSubmit(onSubmit)
                .padding(.horizontal, Tokens.Spacing.sm)
                .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                .background(Tokens.Colors.background, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                .accessibilityLabel("首次拼写答案")
                .accessibilityHint("可移动光标、选择文字或粘贴；上方字母格同步显示输入")
                .accessibilityIdentifier("study.spelling.answer")
        }
    }

    private func display(_ character: Character) -> String {
        // 空白用可见符号预览，实际 Binding 完整保留原字符；服务端仍收到用户的原始首次答案。
        character.isWhitespace ? "·" : String(character)
    }
}
