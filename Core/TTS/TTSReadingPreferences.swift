import Combine
import CryptoKit
import Foundation

/// 三档课文语言使用稳定的存储值；界面文案变化不会导致已保存的选择失效。
/// 这里只决定英文和译文的显示范围，Phase 2.3 的盲听模式不属于语言偏好。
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
    // 课文页直接观察这一份账号偏好，不在 SettingsModel 或页面内再保存第二份语言选择。
    @Published var lessonLanguage: LessonReadingLanguage = .bilingual { didSet { persist() } }
    private struct Preference: Codable {
        let lookAhead: Bool
        // 使用可选字符串兼容旧版只有 lookAhead 的 JSON；未知口音回退默认值，不丢失原开关。
        let pronunciationAccent: String?
        // 可选字段兼容旧 JSON；未知档位单独回退双语，不影响朗读前瞻和口音。
        let lessonLanguage: String?
    }

    private func persist() {
        guard !restoring, let accountKey = accountKey else { return }
        // 用 Codable 读写真正的 Bool，损坏数据或字符串 "false" 不会被转换为 true。
        let value = Preference(lookAhead: lookAhead, pronunciationAccent: pronunciationAccent.rawValue,
                               lessonLanguage: lessonLanguage.rawValue)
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
        // 兼容本分支早期保存的 hidden：按三档语义，“隐藏译文”就是仅英文。
        // 枚举和菜单不再保留第四档；下一次保存任一本机偏好时写回规范的 english 值。
        lessonLanguage = value?.lessonLanguage == "hidden" ? .english
            : value?.lessonLanguage.flatMap(LessonReadingLanguage.init(rawValue:)) ?? .bilingual
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
