import SwiftUI

/// 用枚举统一管理五个固定入口；声明顺序同时决定页面顺序与底部胶囊栏顺序。
/// 聊天固定在第三格，“我的”固定在最右；词典改从首页进入，不再占用 Tab。
enum AppTab: String, CaseIterable, Identifiable, Hashable {
    case home
    case study
    case chat
    case lessons
    case me

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "首页"
        // 仅更新用户看到的名称，保留 study 路由值，首页跳转和已有状态无需迁移。
        case .study: return "单词"
        case .lessons: return "课文"
        case .chat: return "聊天"
        case .me: return "我的"
        }
    }

    /// 图标使用 iOS 16 可用的 SF Symbols outline/fill 变体；各名称均在 SF Symbols 1.0 目录内：
    /// TabView 的辅助功能标签也根据实际选中状态报告对应名称，不加载外部图片。
    func symbol(isSelected: Bool) -> String {
        switch self {
        case .home: return isSelected ? "house.fill" : "house"
        case .study: return isSelected ? "rectangle.stack.fill" : "rectangle.stack"
        case .chat: return isSelected ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right"
        case .lessons: return isSelected ? "book.fill" : "book"
        case .me: return isSelected ? "person.crop.circle.fill" : "person.crop.circle"
        }
    }

    /// 供隐藏的系统 TabView 标签使用；可见底栏直接按 selection 调用 `symbol(isSelected:)`。
    var symbol: String { symbol(isSelected: false) }

    // 页面实例由 RootTabView 注入业务模型；枚举仅描述导航，不自行创建网络依赖。
}
