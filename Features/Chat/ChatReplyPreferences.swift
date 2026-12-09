import Combine
import Foundation

/// 发送接口只接受这两个值；界面文案与请求值分开，避免把中文标签发给服务器。
enum ChatReplyLanguage: String, CaseIterable, Identifiable {
    case english
    case bilingual

    var id: String { rawValue }
    var title: String { self == .english ? "仅英文" : "双语" }
}

/// 回复语言与自动播放属于本机偏好，所有会话共享；初始化和测试均可注入独立的 UserDefaults。
/// 每轮发送另存语言快照，因此修改这里不会改变已发轮次及其失败重试的正文。
/// 自动播放只表达用户偏好，是否启动由页面模型按本端发送生命周期决定。
@MainActor
final class ChatReplyPreferences: ObservableObject {
    static let shared = ChatReplyPreferences()
    static let storageKey = "english-learning:chat:reply-language"
    // 自动播放是所有会话共享的本机设置；使用独立键，避免覆盖原有的回复语言。
    static let autoPlayStorageKey = "english-learning:chat:auto-play"

    @Published var autoPlay: Bool {
        didSet { defaults.set(autoPlay, forKey: Self.autoPlayStorageKey) }
    }

    @Published var language: ChatReplyLanguage {
        didSet { defaults.set(language.rawValue, forKey: Self.storageKey) }
    }
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // 首次进入聊天必须保持安静；不存在此键时 bool(forKey:) 返回 false。
        autoPlay = defaults.bool(forKey: Self.autoPlayStorageKey)
        // 首次使用、旧值或损坏数据均回到 english，不把未知值透传给后端。
        language = defaults.string(forKey: Self.storageKey)
            .flatMap(ChatReplyLanguage.init(rawValue:)) ?? .english
    }
}
