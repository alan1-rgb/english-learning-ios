import SwiftUI

/// 两面同时参与布局，翻面时高度保持稳定；只在旋转越过 90° 时隐藏背向用户的一面。
/// 不能简单在点击时切换 opacity，否则在动画前半程就会提前泄露答案或显示镜像文字。
struct FlashcardView: View {
    let card: StudyCard
    let word: StudyWord?
    let isFlipped: Bool
    let width: CGFloat
    let flip: () -> Void
    // 笔记本使用 Parlo 实测的大白卡形态，但颜色仍取 Speaker 令牌；默认保留正式学习的蓝色背面。
    // background 在浅色为白色，深色自动切换，不能硬编码 Color.white 破坏深色可读性。
    var usesPlainSurface = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            face(isBack: false)
                .modifier(CardFaceRotation(angle: isFlipped ? Tokens.Flashcard.flipAngle : 0,
                                           reduceMotion: reduceMotion))
                .accessibilityHidden(isFlipped)
            face(isBack: true)
                .modifier(CardFaceRotation(angle: isFlipped ? 0 : -Tokens.Flashcard.flipAngle,
                                           reduceMotion: reduceMotion))
                .accessibilityHidden(!isFlipped)
        }
        .animation(reduceMotion ? nil : Tokens.Motion.flashcard, value: isFlipped)
        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .onTapGesture(perform: flip)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text(isFlipped ? "查看单词" : "翻面看释义"), flip)
        .accessibilityIdentifier("study.flashcard")
    }

    private func face(isBack: Bool) -> some View {
        VStack(spacing: Tokens.Spacing.lg) {
            Spacer(minLength: Tokens.Spacing.lg)
            if isBack {
                Text(nonempty(word?.translation) ?? nonempty(card.translation) ?? "暂无中文释义")
                    .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                if let definition = nonempty(word?.definition) {
                    Text(definition)
                        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
                }
                if let pos = nonempty(word?.pos) {
                    Text("词性：\(pos)")
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                }
            } else {
                Text(word?.word ?? card.word)
                    .designFont(Tokens.Typography.titleSize, relativeTo: .largeTitle, weight: .bold)
                Text(word == nil ? "正在读取音标…" : (nonempty(word?.phonetic) ?? "暂无音标"))
                    .designFont(Tokens.Typography.subheadingSize, relativeTo: .body)
            }
            Spacer(minLength: Tokens.Spacing.lg)
            Text(isBack ? "点按查看单词" : "点按翻面看释义")
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
        }
        .multilineTextAlignment(.center)
        .padding(Tokens.Spacing.xl)
        .frame(maxWidth: .infinity, minHeight: width / Tokens.Flashcard.aspectRatio)
        // 文字可自然撑高卡片，外层 ScrollView 承接大字体和长释义，不裁掉答案。
        .foregroundStyle(isBack && !usesPlainSurface ? Tokens.Colors.onPrimary : Tokens.Colors.textPrimary)
        .background(usesPlainSurface ? Tokens.Colors.background : (isBack ? Tokens.Colors.primary : Tokens.Colors.card),
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: Tokens.Radius.card)
                .strokeBorder(Tokens.Colors.primary.opacity(0.15), lineWidth: 1)
        }
    }

    private func nonempty(_ text: String?) -> String? {
        // 与拼写题面共用展示清理：ECDICT 的字面 \\n 应呈现为真正换行，不改动服务端原始数据。
        StudyText.readable(text)
    }
}

private struct CardFaceRotation: AnimatableModifier {
    var angle: Double
    let reduceMotion: Bool

    // SwiftUI 在 0° 与 180° 之间逐帧插值；每帧按实际角度决定哪一面可见。
    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        content
            .opacity(abs(angle) < 90 ? 1 : 0)
            .rotation3DEffect(
                .degrees(reduceMotion ? 0 : angle), axis: (x: 0, y: 1, z: 0),
                perspective: Tokens.Flashcard.perspective
            )
    }
}

/// 评分成功后的旧卡向左下滑出，下一张从右侧滑入；手势不会直接代替四档评分。
struct StudyCardSlide: ViewModifier {
    let x: CGFloat
    let y: CGFloat
    let angle: Double

    func body(content: Content) -> some View {
        content.rotationEffect(.degrees(angle)).offset(x: x, y: y)
    }
}
