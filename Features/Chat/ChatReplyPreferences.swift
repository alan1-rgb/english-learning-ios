import Combine
import Foundation

/// 发送接口只接受这两个值；界面文案与请求值分开，避免把中文标签发给服务器。
enum ChatReplyLanguage: String, CaseIterable, Identifiable {
    case english
    case bilingual

    var id: String { rawValue }
    var title: String { self == .english ? "仅英文" : "双语" }
}

/// 回复语言属于本机偏好，所有会话共享；初始化和测试均可注入独立的 UserDefaults。
/// 每轮发送另存语言快照，因此修改这里不会改变已发轮次及其失败重试的正文。
@MainActor
final class ChatReplyPreferences: ObservableObject {
    static let shared = ChatReplyPreferences()
    static let storageKey = "english-learning:chat:reply-language"

    @Published var language: ChatReplyLanguage {
        didSet { defaults.set(language.rawValue, forKey: Self.storageKey) }
    }
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // 首次使用、旧值或损坏数据均回到 english，不把未知值透传给后端。
        language = defaults.string(forKey: Self.storageKey)
            .flatMap(ChatReplyLanguage.init(rawValue:)) ?? .english
    }
}
