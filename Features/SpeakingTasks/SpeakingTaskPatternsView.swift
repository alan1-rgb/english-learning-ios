import SwiftUI

/// 句型只负责点读，复用已有 TTS 的能力检查、流式播放和停止逻辑。
/// 每次仅传入被点击的一条句型；不把多条句型拼起来，也不提前播放下一条。
@MainActor
struct SpeakingTaskPatternsView: View {
    let patterns: [String]
    @StateObject private var reading: TTSReadingModel
    @Environment(\.scenePhase) private var scenePhase

    init(patterns: [String], service: TTSService) {
        self.patterns = patterns
        _reading = StateObject(wrappedValue: TTSReadingModel(service: service))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            Text("参考句型").fontWeight(.semibold)
            if patterns.isEmpty {
                Text("暂无参考句型").foregroundStyle(Tokens.Colors.textSecondary)
            }
            // 使用数组索引作为身份，两个内容相同的句型也能分别显示和高亮。
            ForEach(patterns.indices, id: \.self) { index in
                HStack(alignment: .top, spacing: Tokens.Spacing.sm) {
                    Text(patterns[index])
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                    Button {
                        reading.read(sentences: [(index: index, text: patterns[index])], lookAhead: false)
                    } label: {
                        Image(systemName: reading.currentSentenceIndex == index ? "speaker.wave.2.fill" : "speaker.wave.2")
                            .frame(minWidth: Tokens.TabBar.minimumTouchSize, minHeight: Tokens.TabBar.minimumTouchSize)
                    }
                    .disabled(!reading.configured || patterns[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("朗读句型 \(index + 1)")
                    .accessibilityHint(patterns[index])
                }
            }
            if reading.isChecking { ProgressView("检查朗读服务…") }
            if reading.isReading {
                Button("停止朗读") { reading.stop() }
            }
            if let notice = reading.notice {
                Text(notice).foregroundStyle(Tokens.Colors.textSecondary)
                Button("重试朗读服务") { Task { await reading.refreshCapability() } }
                    .disabled(reading.isChecking)
            }
        }
        .task { await reading.refreshCapability() }
        // 离页使能力请求和音频回调同时失效；后台只停止播放，回到前台仍需主动点读。
        .onDisappear { reading.deactivate() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { reading.stop() }
        }
        .onChange(of: patterns) { _ in reading.stop() }
    }
}
