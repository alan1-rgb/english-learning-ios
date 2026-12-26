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

    // 只使用 iOS 16 已提供的系统符号，避免引入外部图标资源或更高版本 API。
    // 单词入口全站统一使用闪卡叠层图标（rectangle.on.rectangle），避免首页与其他 Tab 切换时图标跳变。
    var symbol: String {
        switch self {
        case .home: return "house"
        case .study: return "rectangle.on.rectangle"
        case .lessons: return "book"
        case .chat: return "bubble.left.and.bubble.right"
        case .me: return "person.crop.circle"
        }
    }

    // 页面实例由 RootTabView 注入业务模型；枚举仅描述导航，不自行创建网络依赖。
}
