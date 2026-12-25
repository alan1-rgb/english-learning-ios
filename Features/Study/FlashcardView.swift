import SwiftUI

/// 自由练习只接收展示数据和翻面闭包，不依赖 StudyModel 或正式学习的评分服务。
/// 保留笔记本原有入口，避免为了复用卡片而把本地练习接入 FSRS 排期。
@MainActor
struct FlashcardView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let card: StudyCard
    let word: StudyWord?
    let isFlipped: Bool
    let width: CGFloat
    let flip: () -> Void
    // 笔记本两面使用同一背景令牌，浅色是白卡、深色自动适配；不硬编码 Color.white。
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
        .appAnimation(Tokens.Motion.flashcard, value: isFlipped, reduceMotion: reduceMotion)
        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.card, style: Tokens.Radius.cornerStyle))
        .onTapGesture {
            AppHaptics.light()
            flip()
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text(isFlipped ? "查看单词" : "翻面看释义"), flip)
        .accessibilityIdentifier("study.flashcard")
    }

    private func face(isBack: Bool) -> some View {
        // 共用文字布局，背景和边框仍由入口决定，保留笔记本的大白卡外观。
        FlashcardFace(card: card, word: word, width: width, isBack: isBack)
            .foregroundStyle(isBack && !usesPlainSurface ? palette.onPrimary.color : palette.textPrimary.color)
            .background(usesPlainSurface ? palette.background.color : (isBack ? palette.accentText.color : palette.card.color),
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
            .overlay {
                RoundedRectangle(cornerRadius: Tokens.Radius.card)
                    .strokeBorder(palette.accentText.color.opacity(0.15), lineWidth: 1)
            }
    }
}

/// 生词本保留原有纵横比和长释义布局；正式学习的固定高度卡片在 StudyFlashcardView 中实现。
private struct FlashcardFace: View {
    let card: StudyCard
    let word: StudyWord?
    let width: CGFloat
    let isBack: Bool

    var body: some View {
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
    }

    private func nonempty(_ text: String?) -> String? {
        // 与拼写题面共用展示清理：ECDICT 的字面 \\n 应呈现为真正换行，不改动服务端原始数据。
        StudyText.readable(text)
    }
}

/// 正式学习与自由练习共用同一逐帧翻面算法，转过 90° 后隐藏背向用户的一面，防止镜像文字。
struct CardFaceRotation: AnimatableModifier {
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
