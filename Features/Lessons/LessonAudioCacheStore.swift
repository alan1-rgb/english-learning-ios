import Foundation
import UniformTypeIdentifiers

/// 账号级本地隔离命名空间（由 API origin 摘要 + 登录用户名摘要组成，不含明文用户名或凭据）。
/// 与 `TTSReadingPreferences`、`LessonHistoryStore` 采用完全同源的 SHA-256 摘要口径，
/// 确保不同账号、不同服务器环境的音频缓存目录物理隔离。
struct LessonAccountNamespace: Equatable, Hashable, Sendable {
    let originDigest: String
    let accountDigest: String
}

/// 课文音频本地缓存协议（为后续离线缓存 O1/O2 预留的稳定接口边界）：
/// - 严格遵循 O1/O2 口径：账号隔离、只缓存打开过的音频、清空时只清当前账号；
/// - 未来 O1/O2 若升级到 Application Support + LRU 容量配额与离线管理面板，
///   只需替换此协议实现，播放器、流式加载器、`LessonModel` 与 `DictationPlaybackModel` 无需改动。
protocol LessonAudioCacheStoring: Sendable {
    /// 查询当前账号下已完整落盘的本地只读音频文件。
    /// - 命中且通过完整性校验（文件非空、若提供 `expectedSize` 则精确匹配字节数）时返回本地 URL；
    /// - 若发现损坏或截断文件，自动清理并返回 `nil`，回退重新流式下载。
    func cachedFileURL(mediaId: String, expectedSize: Int64?, contentType: String?) -> URL?

    /// 将完整下载的临时 staging 文件原子提交到当前账号缓存目录。
    /// - 返回可供播放器只读使用的最终缓存 URL；
    /// - 返回 `nil` 表示当前存储为无持久化实现（如未建立账号映射时的 `NoOpLessonAudioCacheStore`），
    ///   文件所有权仍保留在临时文件侧，由播放器在 `reset()` / `deinit` 时清理。
    func commitCompletedFile(
        from stagingURL: URL,
        mediaId: String,
        expectedSize: Int64?,
        contentType: String?
    ) throws -> URL?

    /// 仅清空当前账号（`<originDigest>/<accountDigest>/`）的音频缓存，绝不影响其他账号或服务器环境。
    func clearCurrentAccount() throws
}

/// 空缓存实现：用于未登录、旧会话尚未建立账号映射，以及无需磁盘持久化的单元测试场景。
/// 所有查询恒返回 `nil`，不向磁盘写入任何长期缓存。
struct NoOpLessonAudioCacheStore: LessonAudioCacheStoring {
    func cachedFileURL(mediaId: String, expectedSize: Int64?, contentType: String?) -> URL? {
        nil
    }

    func commitCompletedFile(
        from stagingURL: URL,
        mediaId: String,
        expectedSize: Int64?,
        contentType: String?
    ) throws -> URL? {
        nil
    }

    func clearCurrentAccount() throws {}
}

/// 基于磁盘的账号隔离课文音频缓存实现：
/// 目录布局：`Library/Caches/LessonAudio/<originDigest>/<accountDigest>/<mediaId>.<ext>`，
/// 并在目录与文件上统一标记 `isExcludedFromBackup = true`（不进入 iCloud 备份）。
final class DiskLessonAudioCacheStore: LessonAudioCacheStoring, @unchecked Sendable {
    let namespace: LessonAccountNamespace
    /// 当前账号专属缓存目录（测试可基于此验证文件落盘、隔离与清空行为）。
    let accountDirectory: URL
    private let lock = NSLock()

    /// 创建指定账号命名空间的磁盘缓存；生产默认落在 `Library/Caches/LessonAudio/`，
    /// 单元测试可注入独立临时目录 `baseDirectory` 以完全隔离测试间状态。
    init(namespace: LessonAccountNamespace, baseDirectory: URL? = nil) {
        self.namespace = namespace
        let root = baseDirectory
            ?? (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory)
                .appendingPathComponent("LessonAudio", isDirectory: true)
        self.accountDirectory = root
            .appendingPathComponent(namespace.originDigest, isDirectory: true)
            .appendingPathComponent(namespace.accountDigest, isDirectory: true)
    }

    func cachedFileURL(mediaId: String, expectedSize: Int64?, contentType: String?) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        guard Self.isValidMediaID(mediaId),
              let candidate = locateExistingFileLocked(mediaId: mediaId, contentType: contentType) else {
            return nil
        }
        guard let actualSize = Self.fileSize(at: candidate), actualSize > 0 else {
            // 空文件或无法读取大小视为损坏缓存，自动清理以免下次误命中。
            try? FileManager.default.removeItem(at: candidate)
            return nil
        }
        if let expectedSize = expectedSize, expectedSize > 0, actualSize != expectedSize {
            // 与服务端声明的 sizeBytes 不符说明文件被截断或损坏，立即删除并回退重新下载。
            try? FileManager.default.removeItem(at: candidate)
            return nil
        }
        return candidate
    }

    func commitCompletedFile(
        from stagingURL: URL,
        mediaId: String,
        expectedSize: Int64?,
        contentType: String?
    ) throws -> URL? {
        lock.lock()
        defer { lock.unlock() }
        guard Self.isValidMediaID(mediaId) else {
            throw APIError.invalidRequest("媒体 ID 无效，无法写入音频缓存。")
        }
        guard let stagingSize = Self.fileSize(at: stagingURL), stagingSize > 0 else {
            throw APIError.invalidResponse
        }
        if let expectedSize = expectedSize, expectedSize > 0, stagingSize != expectedSize {
            // 严格守卫完整性：未下完的截断 staging 文件绝不能提交到永久缓存目录。
            throw APIError.invalidResponse
        }

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: accountDirectory, withIntermediateDirectories: true)
        Self.excludeFromBackup(accountDirectory)

        let ext = Self.fileExtension(for: contentType)
        let destination = accountDirectory.appendingPathComponent("\(mediaId).\(ext)")

        if fileManager.fileExists(atPath: destination.path) {
            // 若同账号并发下载（如课文页与听写页同时打开）已落好完整目标文件，
            // 直接复用已有完整文件并清理重复 staging，避免覆盖正在被另一个播放器读取的句柄。
            if let existingSize = Self.fileSize(at: destination), existingSize > 0,
               expectedSize == nil || expectedSize == 0 || existingSize == expectedSize {
                try? fileManager.removeItem(at: stagingURL)
                Self.excludeFromBackup(destination)
                return destination
            }
            // 目标文件已损坏时，原子替换为完整新文件。
            try replaceAtomicallyLocked(destination: destination, with: stagingURL)
        } else {
            try moveAtomicallyLocked(from: stagingURL, to: destination)
        }

        Self.excludeFromBackup(destination)
        return destination
    }

    func clearCurrentAccount() throws {
        lock.lock()
        defer { lock.unlock() }
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: accountDirectory.path) else { return }
        // 只删除当前 `<originDigest>/<accountDigest>` 目录，绝不触碰其他账号或服务器目录。
        try fileManager.removeItem(at: accountDirectory)
    }

    /// 按 MIME 类型推断标准音频文件扩展名，确保 AVFoundation 与本地缓存命名一致。
    static func fileExtension(for contentType: String?) -> String {
        let normalized = normalizedMIME(contentType)
        if let mime = normalized, let preferred = UTType(mimeType: mime)?.preferredFilenameExtension {
            return preferred
        }
        switch normalized {
        case "audio/mp3", "audio/mpeg":
            return "mp3"
        case "audio/m4a", "audio/x-m4a", "audio/mp4":
            return "m4a"
        case "audio/wav", "audio/x-wav", "audio/wave":
            return "wav"
        case "audio/aac":
            return "aac"
        default:
            return "audio"
        }
    }

    /// 去除 MIME 中的参数（如 `; charset=binary`）并统一转为小写。
    static func normalizedMIME(_ contentType: String?) -> String? {
        guard let raw = contentType else { return nil }
        let main = raw.split(separator: ";").first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let main = main, !main.isEmpty else { return nil }
        return main
    }

    private func locateExistingFileLocked(mediaId: String, contentType: String?) -> URL? {
        let fileManager = FileManager.default
        if contentType != nil {
            let exact = accountDirectory.appendingPathComponent("\(mediaId).\(Self.fileExtension(for: contentType))")
            if fileManager.fileExists(atPath: exact.path) {
                return exact
            }
        }
        // 当调用方未传 contentType 或扩展名存在别名差异时，按 `<mediaId>.` 前缀兜底匹配同账号目录内文件。
        guard let entries = try? fileManager.contentsOfDirectory(
            at: accountDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        let prefix = "\(mediaId)."
        return entries.first { $0.lastPathComponent.hasPrefix(prefix) }
    }

    /// 原子移动到目标路径；若临时目录与缓存目录跨卷导致直接 move 失败，则先拷贝到同目录隐藏临时文件再原子改名。
    private func moveAtomicallyLocked(from stagingURL: URL, to destination: URL) throws {
        let fileManager = FileManager.default
        do {
            try fileManager.moveItem(at: stagingURL, to: destination)
        } catch {
            let siblingTemp = accountDirectory.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
            defer { try? fileManager.removeItem(at: siblingTemp) }
            try fileManager.copyItem(at: stagingURL, to: siblingTemp)
            try fileManager.moveItem(at: siblingTemp, to: destination)
            try? fileManager.removeItem(at: stagingURL)
        }
    }

    /// 原子替换目标路径：同样兼容跨卷场景，保证目标路径在任意时刻要么是旧文件要么是完整新文件。
    private func replaceAtomicallyLocked(destination: URL, with stagingURL: URL) throws {
        let fileManager = FileManager.default
        let siblingTemp = accountDirectory.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? fileManager.removeItem(at: siblingTemp) }
        do {
            try fileManager.moveItem(at: stagingURL, to: siblingTemp)
        } catch {
            try fileManager.copyItem(at: stagingURL, to: siblingTemp)
            try? fileManager.removeItem(at: stagingURL)
        }
        _ = try fileManager.replaceItemAt(destination, withItemAt: siblingTemp)
    }

    private static func isValidMediaID(_ mediaId: String) -> Bool {
        !mediaId.isEmpty && mediaId.allSatisfy({ $0.isASCII && $0.isNumber }) && (Int64(mediaId) ?? 0) > 0
    }

    private static func fileSize(at url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let number = attributes[.size] as? NSNumber else {
            return nil
        }
        return number.int64Value
    }

    private static func excludeFromBackup(_ url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }
}
