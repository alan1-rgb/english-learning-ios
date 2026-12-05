import SwiftUI

/// 课文模块占位；当前不加载课文列表，也不引入阅读器。
struct LessonsView: View {
    var body: some View {
        PlaceholderPage(title: "课文", message: "暂无课文内容。")
    }
}
