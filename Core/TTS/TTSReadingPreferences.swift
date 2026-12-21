import Combine
import CryptoKit
import Foundation

/// 与 Phase 2.2 共用同一组稳定存储值；语言选择界面由 2.2 维护，本节只提供布尔绑定映射。
/// 合入时保留这一份枚举和 lessonLanguage 字段，不能同时持久化另一份 showTranslation。
enum LessonReadingLanguage: String, CaseIterable, Identifiable {
    case bilingual
    case english
    case translation

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bilingual: return "双语"
        case .english: return "仅英文"
        case .translation: return "仅译文"
        }
    }
}

/// 偏好跟随成功登录的账号，不能跟随每次都会变化的会话 UUID 或随机 Bearer token。
/// 现有 token-login 没有账号 ID，因此使用 API origin + 登录用户名作为本地账号命名空间。
@MainActor
final class TTSReadingPreferences: ObservableObject {
    @Published var lookAhead = false { didSet { persist() } }
    // 查词页与设置页观察同一个账号偏好；默认美音，切换账号时与朗读开关一起恢复。
    @Published var pronunciationAccent: DictionaryAccent = .us { didSet { persist() } }
    // 课文页和设置页共同观察这些属性；didSet 立即保存，因此离页、重启或重新登录都能恢复。
    // lessonLanguage 与 Phase 2.2 完全同名同值；showTranslation 只是计算属性，不单独保存。
    @Published var largeText = false { didSet { persist() } }
    @Published var lessonLanguage: LessonReadingLanguage = .bilingual { didSet { persist() } }
    var showTranslation: Bool {
        get { lessonLanguage == .bilingual || lessonLanguage == .translation }
        set {
            // 未改变布尔值时保留三档选择；主动开关则切换双语/仅英文，不留互相矛盾的两份值。
            guard newValue != showTranslation else { return }
            lessonLanguage = newValue ? .bilingual : .english
        }
    }
    @Published var autoNext = true { didSet { persist() } }
    @Published var blindMode = false { didSet { persist() } }
    // 舒适排版：加大英文正文和句块间距；与课文顶栏、阅读偏好面板及设置页三处共享同一份账号本机偏好。
    @Published var comfortableReading = false { didSet { persist() } }
    // 单句循环默认偏好：进入课文时初始化播放器循环模式，不限制课文内自由切换三态循环。
    @Published var repeatSentence = false { didSet { persist() } }
    // 默认朗读倍速：仅接受原型与课文面板支持的 5 档倍速；非法值在 didSet 中自动归一为 1×。
    static let supportedReadingSpeeds: [Float] = [0.75, 1, 1.25, 1.5, 2]
    @Published var readingSpeed: Float = 1 {
        didSet {
            let normalized = Self.normalizedReadingSpeed(readingSpeed)
            if normalized != readingSpeed {
                readingSpeed = normalized
                return
            }
            persist()
        }
    }

    /// 校验并归一化朗读倍速：仅保留受支持的 5 档数值，遇到 nil、NaN 或不支持的档位统一回退到 1×。
    static func normalizedReadingSpeed(_ value: Float?) -> Float {
        guard let value, value.isFinite, supportedReadingSpeeds.contains(value) else { return 1 }
        return value
    }

    private struct Preference: Codable {
        let lookAhead: Bool
        // 新字段使用可选值，让已有账号的旧 JSON 仍能解码；缺少字段时在 select 中采用默认值。
        let pronunciationAccent: String?
        let largeText: Bool?
        let lessonLanguage: String?
        let autoNext: Bool?
        let blindMode: Bool?
        let comfortableReading: Bool?
        let repeatSentence: Bool?
        let readingSpeed: Float?
    }

    private func persist() {
        guard !restoring, let accountKey = accountKey else { return }
        // 用 Codable 读写真正的 Bool，损坏数据或字符串 "false" 不会被转换为 true。
        let value = Preference(lookAhead: lookAhead, pronunciationAccent: pronunciationAccent.rawValue,
                               largeText: largeText, lessonLanguage: lessonLanguage.rawValue,
                               autoNext: autoNext, blindMode: blindMode,
                               comfortableReading: comfortableReading, repeatSentence: repeatSentence,
                               readingSpeed: Self.normalizedReadingSpeed(readingSpeed))
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: accountKey) }
    }
    private struct Identity: Codable { let tokenDigest: String; let accountKey: String }
    private let defaults: UserDefaults
    private let namespace: String
    private var accountKey: String?
    private var restoring = false
    private var identityKey: String { "english-learning:reading-identity:\(namespace)" }

    init(defaults: UserDefaults = .standard, origin: String = Config.apiBaseURL?.absoluteString ?? "") {
        self.defaults = defaults
        namespace = Self.digest(origin)
    }

    func activate(username: String, token: String) {
        let key = "english-learning:reading-preferences:\(namespace):\(Self.digest(username))"
        let identity = Identity(tokenDigest: Self.digest(token), accountKey: key)
        if let data = try? JSONEncoder().encode(identity) { defaults.set(data, forKey: identityKey) }
        select(key)
    }

    func restore(token: String) {
        // 摘要只用于判断本地记录属于当前 Keychain 凭据，不是服务器鉴权凭据。
        // 首次升级且没有身份记录时保持默认关闭，直到下一次成功登录建立账号映射。
        guard let data = defaults.data(forKey: identityKey),
              let identity = try? JSONDecoder().decode(Identity.self, from: data),
              identity.tokenDigest == Self.digest(token),
              identity.accountKey.hasPrefix("english-learning:reading-preferences:\(namespace):") else {
            select(nil)
            return
        }
        select(identity.accountKey)
    }

    func reset() {
        // 退出只清除当前身份，不删除账号偏好；下次相同用户名登录仍能恢复。
        defaults.removeObject(forKey: identityKey)
        select(nil)
    }

    private func select(_ key: String?) {
        restoring = true
        defer { restoring = false }
        accountKey = key
        let value = key.flatMap { defaults.data(forKey: $0) }
            .flatMap { try? JSONDecoder().decode(Preference.self, from: $0) }
        lookAhead = value?.lookAhead ?? false
        pronunciationAccent = value?.pronunciationAccent.flatMap(DictionaryAccent.init(rawValue:)) ?? .us
        // 译文和连续播放默认开启，保持首次阅读的完整体验；盲听不会改写 showTranslation。
        largeText = value?.largeText ?? false
        // 兼容早期保存的 hidden：按三档语义，“隐藏译文”就是仅英文，下次保存写回 english。
        lessonLanguage = value?.lessonLanguage == "hidden" ? .english
            : value?.lessonLanguage.flatMap(LessonReadingLanguage.init(rawValue:)) ?? .bilingual
        autoNext = value?.autoNext ?? true
        blindMode = value?.blindMode ?? false
        // 舒适排版、单句循环默认关闭，默认朗读倍速为 1×；遇到旧 JSON 缺失或未知倍速均安全回退默认值。
        comfortableReading = value?.comfortableReading ?? false
        repeatSentence = value?.repeatSentence ?? false
        readingSpeed = Self.normalizedReadingSpeed(value?.readingSpeed)
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
