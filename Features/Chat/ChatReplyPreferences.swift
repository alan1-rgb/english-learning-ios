import Combine
import Foundation

/// 发送接口只接受这两个值；界面文案与请求值分开，避免把中文标签发给服务器。
enum ChatReplyLanguage: String, CaseIterable, Identifiable {
    case english
    case bilingual

    var id: String { rawValue }
    var title: String { self == .english ? "仅英文" : "双语" }
}

/// 回复语言与自动朗读属于本机偏好，所有会话共享；初始化和测试均可注入独立的 UserDefaults。
/// 每轮发送另存语言快照，因此修改这里不会改变已发轮次及其失败重试的正文。
/// 自动朗读开关只影响新发送的回合，不会让已加载的历史回复突然开始播放。
@MainActor
final class ChatReplyPreferences: ObservableObject {
    static let shared = ChatReplyPreferences()
    static let storageKey = "english-learning:chat:reply-language"
    @Published var language: ChatReplyLanguage {
        didSet { defaults.set(language.rawValue, forKey: Self.storageKey) }
    }
    // 自动朗读与回复语言使用不同的键；升级旧版本时不会改动用户已有的语言选择。
    static let autoReadStorageKey = "english-learning:chat:auto-read-replies"
    @Published var autoReadReplies: Bool {
        didSet { defaults.set(autoReadReplies, forKey: Self.autoReadStorageKey) }
    }
    // 「显示回复翻译」开关的本机占位偏好：当前后端 ChatTurn 尚未提供独立译文字段，
    // 这里只保存用户在「对话选项」里的开关状态，不改动发往服务器的 replyLanguage 请求参数。
    static let showReplyTranslationStorageKey = "english-learning:chat:show-reply-translation"
    @Published var showReplyTranslation: Bool {
        didSet { defaults.set(showReplyTranslation, forKey: Self.showReplyTranslationStorageKey) }
    }
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // 首次使用、旧值或损坏数据均回到 english，不把未知值透传给后端。
        language = defaults.string(forKey: Self.storageKey)
            .flatMap(ChatReplyLanguage.init(rawValue:)) ?? .english
        // 未存过开关代表首次使用，应默认有声；不能直接 bool(forKey:)，因为缺少键也会返回 false。
        autoReadReplies = defaults.object(forKey: Self.autoReadStorageKey) as? Bool ?? true
        // 回复翻译开关首次默认关闭，避免在后端未提供独立译文时干扰正文阅读。
        showReplyTranslation = defaults.object(forKey: Self.showReplyTranslationStorageKey) as? Bool ?? false
    }
}
