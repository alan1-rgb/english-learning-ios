import SwiftUI

/// 句型只负责点读，复用已有 TTS 的能力检查、流式播放和停止逻辑。
/// 每次仅传入被点击的一条句型；不把多条句型拼起来，也不提前播放下一条。
@MainActor
struct SpeakingTaskPatternsView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let patterns: [String]
    @StateObject private var reading: TTSReadingModel
    @Environment(\.scenePhase) private var scenePhase

    init(patterns: [String], service: TTSService) {
        self.patterns = patterns
        _reading = StateObject(wrappedValue: TTSReadingModel(service: service))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            Text("参考句型")
                .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                .foregroundStyle(palette.textPrimary.color)

            if patterns.isEmpty {
                Text("暂无参考句型")
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                    .foregroundStyle(palette.textSecondary.color)
            }

            // 使用数组索引作为身份，两个内容相同的句型也能分别显示和高亮。
            ForEach(patterns.indices, id: \.self) { index in
                let isDisabled = !reading.configured ||
                    patterns[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    HStack(alignment: .center, spacing: Tokens.Spacing.sm) {
                        Text(patterns[index])
                            .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
                            .foregroundStyle(palette.textPrimary.color)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)

                        Button {
                            reading.read(sentences: [(index: index, text: patterns[index])], lookAhead: false)
                        } label: {
                            Image(systemName: reading.currentSentenceIndex == index ? "speaker.wave.2.fill" : "speaker.wave.2")
                                .foregroundStyle(isDisabled ? palette.textSecondary.color : palette.accentText.color)
                                .frame(minWidth: Tokens.TabBar.minimumTouchSize, minHeight: Tokens.TabBar.minimumTouchSize)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isDisabled)
                        .accessibilityLabel("朗读句型 \(index + 1)")
                        .accessibilityHint(patterns[index])
                    }

                    // 除最后一条外使用 1pt Speaker 分隔线，帮助逐句区分长短表达。
                    if index < patterns.count - 1 {
                        Rectangle()
                            .fill(palette.border.color)
                            .frame(height: 1)
                    }
                }
            }

            if reading.isChecking {
                ProgressView("检查朗读服务…")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(palette.textSecondary.color)
            }

            if reading.isReading {
                Button("停止朗读") { reading.stop() }
                    .designFont(Tokens.Typography.labelSize, relativeTo: .subheadline, weight: .medium)
                    .foregroundStyle(palette.accentText.color)
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            }

            if let notice = reading.notice {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    Text(notice)
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                        .foregroundStyle(palette.textSecondary.color)
                    Button("重试朗读服务") { Task { await reading.refreshCapability() } }
                        .buttonStyle(.appSecondary)
                        .disabled(reading.isChecking)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
        .task { await reading.refreshCapability() }
        // 离页使能力请求和音频回调同时失效；后台只停止播放，回到前台仍需主动点读。
        .onDisappear { reading.deactivate() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { reading.stop() }
        }
        .onChange(of: patterns) { _ in reading.stop() }
    }
}
