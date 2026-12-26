import Combine
import CryptoKit
import Foundation

/// 本机历史只保存打开时的服务端快照；不保存正文，也不把本机状态上传为学习进度。
struct LessonHistoryEntry: Codable, Equatable, Identifiable {
    enum Status: String, Codable { case completed, learning }
    let id: String
    let courseId: String
    let title: String
    let version: Int
    let status: Status?

    private enum CodingKeys: String, CodingKey { case id, courseId, title, version, status }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(courseId, forKey: .courseId)
        try container.encode(title, forKey: .title)
        try container.encode(version, forKey: .version)
        // 可选属性默认会省略 nil；这里显式编码 null，保持 Web 历史条目的五字段口径。
        try container.encode(status, forKey: .status)
    }

    init(lesson: LessonDetail) {
        id = lesson.id
        courseId = lesson.courseId
        title = lesson.title
        version = lesson.version
        // 不能使用 restoredProgress：没有进度时它会生成默认值，导致误标为学习中。
        if let progress = lesson.progress, progress.contentVersion == lesson.version {
            status = progress.completed ? .completed : .learning
        } else {
            status = nil
        }
    }
}

/// 与已有朗读偏好使用相同的账号口径：API origin + 用户名，而不是每次登录变化的 token。
@MainActor
final class LessonHistoryStore: ObservableObject {
    @Published private(set) var entries: [LessonHistoryEntry] = []
    private(set) var generation = UUID()
    private struct Identity: Codable { let tokenDigest: String; let accountKey: String }
    private let defaults: UserDefaults
    private let namespace: String
    // 可注入会失败的写入器，用测试证明磁盘错误不会阻断课文阅读。
    private let write: (Data, String) throws -> Void
    private var accountKey: String?
    private var prefix: String { "english-learning:lesson-history:\(namespace):" }
    private var identityKey: String { "english-learning:lesson-history-identity:\(namespace)" }

    init(defaults: UserDefaults = .standard, origin: String = Config.apiBaseURL?.absoluteString ?? "",
         write: ((Data, String) throws -> Void)? = nil) {
        self.defaults = defaults
        namespace = Self.digest(origin)
        self.write = write ?? { defaults.set($0, forKey: $1) }
    }

    func activate(username: String, token: String) {
        let key = prefix + Self.digest(username.trimmingCharacters(in: .whitespacesAndNewlines))
        // 先删除旧映射；本次写入失败时，重启也不能误恢复另一个账号。
        defaults.removeObject(forKey: identityKey)
        let identity = Identity(tokenDigest: Self.digest(token), accountKey: key)
        if let data = try? JSONEncoder().encode(identity) { try? write(data, identityKey) }
        select(key)
    }

    func restore(token: String) {
        if let data = defaults.data(forKey: identityKey),
           let identity = try? JSONDecoder().decode(Identity.self, from: data),
           identity.tokenDigest == Self.digest(token), identity.accountKey.hasPrefix(prefix) {
            select(identity.accountKey)
            return
        }
        // 从 2.2 升级时，Keychain 中已有 token，但还没有课文历史身份映射。
        // 复用已验证的朗读偏好身份摘要即可开始记录，不必要求用户为了新功能退出重登。
        // 两种身份使用相同 Codable 字段；这里只迁移用户名摘要，不复制任何偏好或凭据原文。
        let readingPrefix = "english-learning:reading-preferences:\(namespace):"
        if let data = defaults.data(forKey: "english-learning:reading-identity:\(namespace)"),
           let identity = try? JSONDecoder().decode(Identity.self, from: data),
           identity.tokenDigest == Self.digest(token), identity.accountKey.hasPrefix(readingPrefix) {
            let key = prefix + identity.accountKey.dropFirst(readingPrefix.count)
            let migrated = Identity(tokenDigest: identity.tokenDigest, accountKey: key)
            if let data = try? JSONEncoder().encode(migrated) { try? write(data, identityKey) }
            select(key)
            return
        }
        // 无任何可验证映射时不猜测账号归属；下次成功登录再建立账号空间。
        select(nil)
    }

    func reset() {
        defaults.removeObject(forKey: identityKey)
        select(nil)
    }

    /// 在创建课文服务时固定账号命名空间。即使以后切换账号，旧请求也只能写回原来的键。
    /// 完成时间与“最近打开”分开保存，不能因为又打开了一次课文就改写完成时间。
    var completionDates: LessonCompletionDates? {
        guard let accountKey = accountKey else { return nil }
        return LessonCompletionDates(defaults: defaults, accountKey: accountKey)
    }

    func record(_ lesson: LessonDetail, generation expectedGeneration: UUID) {
        // 服务在创建时捕获代次；旧课文请求迟到或旧页面重新出现时，不能写入新账号。
        guard generation == expectedGeneration, let key = accountKey else { return }
        let entry = LessonHistoryEntry(lesson: lesson)
        entries = Array(([entry] + entries.filter { $0.id != entry.id }).prefix(100))
        // 先更新内存，让首页立即刷新；持久化失败被吞掉，阅读及导航仍可继续。
        if let data = try? JSONEncoder().encode(entries) { try? write(data, key) }
    }

    private func select(_ key: String?) {
        generation = UUID()
        accountKey = key
        let stored = key.flatMap { defaults.data(forKey: $0) }
            .flatMap { try? JSONDecoder().decode([LessonHistoryEntry].self, from: $0) } ?? []
        var seen = Set<String>()
        entries = Array(stored.filter { seen.insert($0.id).inserted }.prefix(100))
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// 只记录本机得到服务器确认的完成事件，不存账号明文、课文内容或播放位置。
struct LessonCompletionDates {
    let defaults: UserDefaults
    let accountKey: String

    subscript(lessonId: String, version: Int) -> Date? {
        get { defaults.object(forKey: "\(accountKey):completed:\(lessonId):\(version)") as? Date }
        nonmutating set {
            let key = "\(accountKey):completed:\(lessonId):\(version)"
            if let date = newValue { defaults.set(date, forKey: key) }
            else { defaults.removeObject(forKey: key) }
        }
    }
}
