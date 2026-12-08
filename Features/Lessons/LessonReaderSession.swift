import Foundation

/// 首页和课文 Tab 各自保留导航栈；开始阅读时先停用旧模型，再读取新页面的服务端快照。
/// 弱引用不会把已关闭的页面永远留在内存中，且整个协调器只属于本次登录。
@MainActor
final class LessonReaderSession {
    private weak var active: LessonModel?

    func activate(_ model: LessonModel) {
        guard active !== model else { return }
        // deactivate 同步安排最后进度，新页面 load 的 flush 会等这次保存结束。
        // 旧页面稍后收到 onDisappear 时已处于非活动状态，不会再次写入旧快照。
        active?.deactivate()
        active = model
    }
}
