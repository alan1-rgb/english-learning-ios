import SwiftUI

/// 两个页面使用同一组绑定和同一个账号偏好对象；这里不保存页面自己的开关副本。
/// 统一复用 Phase 1.2b 的 English Tree 开关外观，VoiceOver 语义仍由 AppToggleStyle 提供。
@MainActor
struct LessonReadingPreferenceControls: View {
    @ObservedObject var preferences: TTSReadingPreferences

    var body: some View {
        Group {
            Toggle("大字号", isOn: $preferences.largeText)
                .accessibilityIdentifier("reading.largeText")
            Toggle("显示译文", isOn: $preferences.showTranslation)
                .accessibilityIdentifier("reading.showTranslation")
            Toggle("自动下一句", isOn: $preferences.autoNext)
                .accessibilityIdentifier("reading.autoNext")
            Toggle("盲听模式", isOn: $preferences.blindMode)
                .accessibilityIdentifier("reading.blindMode")
        }
        .toggleStyle(AppToggleStyle())
    }
}

/// 大字号只提高课文的 Dynamic Type 下限，不压低用户在系统中选择的辅助功能字号。
/// designFont 内部的 ScaledMetric 会读取此环境；因此无需给正文写另一套固定字号。
struct LessonReadingTextSize: ViewModifier {
    @Environment(\.dynamicTypeSize) private var systemSize
    let largeText: Bool

    func body(content: Content) -> some View {
        content.dynamicTypeSize(largeText ? max(systemSize, .xxxLarge) : systemSize)
    }
}
