import SwiftUI

/// @ScaledMetric 会读取 SwiftUI 环境中的文字大小；在系统字体上应用缩放后的设计字号。
/// 例如正文以 16pt 为基准，仍能随 Dynamic Type 增大，不依赖私有字体名称。
private struct DesignFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight

    init(size: CGFloat, relativeTo textStyle: Font.TextStyle, weight: Font.Weight) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: textStyle)
        self.weight = weight
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight))
    }
}

extension View {
    /// 调用方传入 Tokens 中的基准值，以及对应的系统文字样式；默认使用常规字重。
    func designFont(
        _ size: CGFloat,
        relativeTo textStyle: Font.TextStyle,
        weight: Font.Weight = .regular
    ) -> some View {
        modifier(DesignFont(size: size, relativeTo: textStyle, weight: weight))
    }
}
