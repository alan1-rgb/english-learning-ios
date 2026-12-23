import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// 离线缓存支持的业务资源分类。
/// O1 阶段只建立存储基座与分类模型，不从生产业务路径写入任何内容；
/// 后续 O2 将负责课文正文、课程目录、词书/词典、学习快照及课文音频（lessonMedia）写入，
/// 单词发音（pronunciation）预留给后续媒体扩展阶段。
enum OfflineCacheResourceKind: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    /// 课程目录快照（O2 写入）。
    case courseCatalog
    /// 课文正文与时间轴快照（O2 写入）。
    case lessonText
    /// 词书、词表与词典词条快照（O2 写入）。
    case vocabulary
    /// 今日学习队列与卡片预览快照（O2 写入）。
    case studySnapshot
    /// 课文音频文件（O2 写入，落盘在受控 blobs 目录）。
    case lessonMedia
    /// 单词发音音频文件（后续扩展阶段写入）。
    case pronunciation

    /// 面向用户的中文分类名称，供「离线内容」页按分类汇总与逐条展示。
    var displayTitle: String {
        switch self {
        case .courseCatalog:
            return "课程目录"
        case .lessonText:
            return "课文正文"
        case .vocabulary:
            return "词书与词典"
        case .studySnapshot:
            return "学习快照"
        case .lessonMedia:
            return "课文音频"
        case .pronunciation:
            return "单词发音"
        }
    }

    /// 对应的 SF Symbol 图标名，用于离线内容清单展示。
    var symbol: String {
        switch self {
        case .courseCatalog:
            return "books.vertical"
        case .lessonText:
            return "doc.text"
        case .vocabulary:
            return "character.book.closed"
        case .studySnapshot:
            return "rectangle.stack"
        case .lessonMedia:
            return "waveform"
        case .pronunciation:
            return "speaker.wave.2"
        }
    }
}

/// 单条离线缓存记录的元数据（登记在当前账号的 `manifest.json` 中）。
/// 注意：绝对不存放登录 token、密码、Cookie 或任何敏感凭据。
struct OfflineCacheEntry: Codable, Equatable, Identifiable, Sendable {
    /// 逻辑键，例如 `lesson:<lessonId>` 或 `lesson-media:<lessonId>`。
    let key: String
    /// 资源分类（课文正文、课文音频等）。
    let kind: OfflineCacheResourceKind
    /// 相对于当前账号目录的安全相对路径，始终形如 `blobs/<64位摘要>.<扩展名>`。
    let relativePath: String
    /// 写入时记录的文件字节数；磁盘扫描时会以真实文件大小交叉核对。
    let byteSize: Int64
    /// 可选内容版本号（如课文正文的 `version`），供后续按版本判旧。
    let contentVersion: Int?
    /// 可选展示标题（如课文标题），供「离线内容」页向用户呈现。
    let title: String?
    /// 是否由用户手动固定（pin），供后续 O2 淘汰策略优先保留固定内容。
    let pinned: Bool
    /// 可选的服务端媒体 ID（仅 `.lessonMedia` 条目填写），用于在线核对服务端是否更换了新音频，
    /// 以及断网回落时还原只读 `LessonMedia` 元数据；旧清单缺少该键时安全解为 `nil`。
    let mediaId: String?
    /// 可选的音频 MIME 类型（如 `audio/mpeg`、`audio/wav`），供断网回落时还原音频类型。
    let mimeType: String?
    /// 最近一次写入或更新该条目的时间。
    let updatedAt: Date
    /// 最近一次命中读取该条目的时间。
    let lastAccessedAt: Date

    var id: String { key }

    init(
        key: String,
        kind: OfflineCacheResourceKind,
        relativePath: String,
        byteSize: Int64,
        contentVersion: Int? = nil,
        title: String? = nil,
        pinned: Bool = false,
        updatedAt: Date,
        lastAccessedAt: Date,
        mediaId: String? = nil,
        mimeType: String? = nil
    ) {
        self.key = key
        self.kind = kind
        self.relativePath = relativePath
        self.byteSize = byteSize
        self.contentVersion = contentVersion
        self.title = title
        self.pinned = pinned
        self.mediaId = mediaId
        self.mimeType = mimeType
        self.updatedAt = updatedAt
        self.lastAccessedAt = lastAccessedAt
    }

    private enum CodingKeys: String, CodingKey {
        case key
        case kind
        case relativePath
        case byteSize
        case contentVersion
        case title
        case pinned
        case mediaId
        case mimeType
        case updatedAt
        case lastAccessedAt
    }

    /// 自定义解码以兼容缺省 `pinned` / `mediaId` / `mimeType` 字段的旧格式或测试 JSON。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(String.self, forKey: .key)
        kind = try container.decode(OfflineCacheResourceKind.self, forKey: .kind)
        relativePath = try container.decode(String.self, forKey: .relativePath)
        byteSize = try container.decode(Int64.self, forKey: .byteSize)
        contentVersion = try container.decodeIfPresent(Int.self, forKey: .contentVersion)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        pinned = try container.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        mediaId = try container.decodeIfPresent(String.self, forKey: .mediaId)
        mimeType = try container.decodeIfPresent(String.self, forKey: .mimeType)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        lastAccessedAt = try container.decode(Date.self, forKey: .lastAccessedAt)
    }
}

/// 当前账号的离线缓存版本化清单（持久化在 `<accountDir>/manifest.json`）。
/// 通过 `schemaVersion` 明确声明格式版本，便于未来演进与防旧/坏数据误读。
struct OfflineCacheManifest: Codable, Equatable, Sendable {
    /// 当前支持的清单结构版本号；不匹配时视为损坏/不兼容，安全降级不崩溃。
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let updatedAt: Date?
    let lastClearedAt: Date?
    let entries: [String: OfflineCacheEntry]

    /// 空清单模板，用于未绑定态或当前账号尚未缓存任何内容时。
    static let empty = OfflineCacheManifest(
        schemaVersion: currentSchemaVersion,
        updatedAt: nil,
        lastClearedAt: nil,
        entries: [:]
    )

    /// 稳定排序的条目列表：最近更新的排在前面，更新时间相同时按 `key` 升序兜底，确保界面与单测顺序确定。
    var sortedEntries: [OfflineCacheEntry] {
        entries.values.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.key < rhs.key
        }
    }

    /// 已固定（pinned）的条目数。
    var pinnedEntryCount: Int {
        entries.values.reduce(0) { partial, entry in
            partial + (entry.pinned ? 1 : 0)
        }
    }

    /// 统一 JSON 编码器：带小数秒的 ISO-8601 时间 + 排序键名，
    /// 保证同秒内多次访问/写入的 `lastAccessedAt` 顺序不丢失，落盘内容可读且确定。
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            try container.encode(formatter.string(from: date))
        }
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    /// 统一 JSON 解码器：与 `makeEncoder()` 成对使用，同时向后兼容 O1 整秒级 ISO-8601 时间字符串。
    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: string) {
                return date
            }
            let wholeSecond = ISO8601DateFormatter()
            wholeSecond.formatOptions = [.withInternetDateTime]
            if let date = wholeSecond.date(from: string) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "无法解析 ISO-8601 日期：\(string)"
            )
        }
        return decoder
    }
}

/// 当前账号离线目录的真实磁盘容量与健康度统计。
/// 所有字节数均来源于文件系统真实扫描结果，绝不虚报，也不漏算未登记的孤儿文件。
struct OfflineStorageStats: Equatable, Sendable {
    /// 当前账号目录内全部真实常规文件的总字节数（包含 `blobs/`、`manifest.json` 与受保护的 `pending-reviews.json`）。
    let totalBytes: Int64
    /// `blobs/` 目录下全部真实常规文件的字节总和。
    let payloadBytes: Int64
    /// `manifest.json` 文件本身的真实字节数。
    let manifestBytes: Int64
    /// `pending-reviews.json` 待同步评分队列文件的真实字节数（受控元数据，不计为孤儿，不参与 LRU）。
    let pendingReviewsBytes: Int64
    /// 清单中路径合法且对应磁盘文件真实存在的有效条目数。
    let entryCount: Int
    /// 有效条目中已固定（pinned）的条目数。
    let pinnedCount: Int
    /// 按资源分类汇总的有效条目数。
    let countsByKind: [OfflineCacheResourceKind: Int]
    /// 按资源分类汇总的真实磁盘字节数（以磁盘文件大小为准）。
    let bytesByKind: [OfflineCacheResourceKind: Int64]
    /// 磁盘上存在但未被当前清单合法条目引用、且非已知受控元数据的孤儿文件数量（不含 `manifest.json` 与 `pending-reviews.json`）。
    let orphanFileCount: Int
    /// 清单中登记但路径非法或磁盘文件已缺失的条目数量。
    let missingPayloadCount: Int
    /// 最近一次清单更新时间。
    let lastUpdatedAt: Date?
    /// 最近一次清空当前账号缓存的时间。
    let lastClearedAt: Date?

    /// 显式构造器：为新增的 `pendingReviewsBytes` 提供默认值 0，保持所有既有调用点与测试完全向后兼容。
    init(
        totalBytes: Int64,
        payloadBytes: Int64,
        manifestBytes: Int64,
        entryCount: Int,
        pinnedCount: Int,
        countsByKind: [OfflineCacheResourceKind: Int],
        bytesByKind: [OfflineCacheResourceKind: Int64],
        orphanFileCount: Int,
        missingPayloadCount: Int,
        lastUpdatedAt: Date?,
        lastClearedAt: Date?,
        pendingReviewsBytes: Int64 = 0
    ) {
        self.totalBytes = totalBytes
        self.payloadBytes = payloadBytes
        self.manifestBytes = manifestBytes
        self.pendingReviewsBytes = pendingReviewsBytes
        self.entryCount = entryCount
        self.pinnedCount = pinnedCount
        self.countsByKind = countsByKind
        self.bytesByKind = bytesByKind
        self.orphanFileCount = orphanFileCount
        self.missingPayloadCount = missingPayloadCount
        self.lastUpdatedAt = lastUpdatedAt
        self.lastClearedAt = lastClearedAt
    }

    /// 只有真实字节为 0、有效条目为 0 且无孤儿文件时，才认为当前账号磁盘空间为空。
    var isEmpty: Bool {
        totalBytes == 0 && entryCount == 0 && orphanFileCount == 0
    }

    /// 是否存在可被「清空当前账号缓存」删除的只读缓存、清单或孤儿文件。
    /// 待同步评分队列 `pending-reviews.json` 受清空保护，不计入可清理缓存，避免只剩待同步数据时按钮一直显示可清空却清不掉。
    var hasClearableCache: Bool {
        payloadBytes > 0 || manifestBytes > 0 || entryCount > 0 || orphanFileCount > 0 || missingPayloadCount > 0
    }

    static let empty = OfflineStorageStats(
        totalBytes: 0,
        payloadBytes: 0,
        manifestBytes: 0,
        entryCount: 0,
        pinnedCount: 0,
        countsByKind: [:],
        bytesByKind: [:],
        orphanFileCount: 0,
        missingPayloadCount: 0,
        lastUpdatedAt: nil,
        lastClearedAt: nil,
        pendingReviewsBytes: 0
    )
}

/// 离线缓存操作可能抛出的结构化错误。
enum OfflineCacheError: Error, Equatable, Sendable {
    /// 当前尚未绑定经过验证的账号身份，禁止写入磁盘。
    case unbound
    /// 账号会话代次（generation）或清空代次（clearGeneration）已过期，拒绝迟到写入。
    case staleGeneration
    /// 逻辑键为空白，无法生成唯一缓存条目。
    case invalidKey
    /// 相对路径非法或触发路径穿越防护。
    case invalidPath
    /// 底层文件系统读写失败。
    case ioFailure(String)
}

/// 离线缓存目录布局、哈希摘要与路径安全策略。
/// 所有路径拼接和校验集中在这里，防止明文用户名/origin 落盘或目录穿越漏洞。
enum OfflineCachePathPolicy {
    /// 磁盘目录布局版本号，落盘结构为 `<root>/v1/<originDigest>/<accountDigest>/`。
    static let layoutVersion = "v1"
    /// 清单文件名。
    static let manifestFileName = "manifest.json"
    /// O3 待同步闪卡评分队列文件名（与 `manifest.json` 同级，受控元数据，不计为孤儿，永不参与 LRU）。
    static let pendingReviewsFileName = "pending-reviews.json"
    /// 账号目录下所有受控已知元数据文件名集合：磁盘扫描时计入 `totalBytes`，但排除在 `orphanFileCount` 之外。
    static let knownAccountMetadataFileNames: Set<String> = [
        manifestFileName,
        pendingReviewsFileName
    ]
    /// 载荷文件子目录名。
    static let blobsDirectoryName = "blobs"

    /// 计算字符串的 SHA-256 小写十六进制摘要（64 位），与 `LessonHistoryStore` 算法完全一致。
    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 校验摘要是否严格为 64 位小写十六进制字符，防止被篡改的 `UserDefaults` 注入 `..` 或 `/`。
    static func isValidDigest(_ value: String) -> Bool {
        guard value.count == 64 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar >= "0" && scalar <= "9") || (scalar >= "a" && scalar <= "f")
        }
    }

    /// 清洗文件扩展名：只保留 ASCII 字母与数字并转为小写，杜绝扩展名中携带路径分隔符或控制字符。
    static func sanitizedFileExtension(_ raw: String, defaultExtension: String = "bin") -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        let allowed = String(trimmed.unicodeScalars.filter { scalar in
            (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9")
        }.prefix(12))
        return allowed.isEmpty ? defaultExtension : allowed
    }

    /// 为逻辑键生成安全的相对载荷路径：`blobs/<SHA256(key)>.<ext>`，绝不暴露明文标题或路径分隔符。
    static func makeBlobRelativePath(forKey key: String, fileExtension: String) -> String {
        let safeExt = sanitizedFileExtension(fileExtension)
        return "\(blobsDirectoryName)/\(digest(key)).\(safeExt)"
    }

    /// 校验并规范化相对路径：
    /// 1. 不能为空、不能是绝对路径、不能包含反斜杠、波浪号前缀或空字符；
    /// 2. 必须位于 `blobs/` 子目录下，且任何路径段不能为 `.`、`..` 或空字符串。
    static func validatedRelativePath(_ relativePath: String) -> String? {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.hasPrefix("~"),
              !relativePath.contains("\\"),
              !relativePath.contains("\0") else {
            return nil
        }

        let segments = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard segments.count >= 2, segments[0] == blobsDirectoryName else {
            return nil
        }
        for segment in segments {
            if segment.isEmpty || segment == "." || segment == ".." {
                return nil
            }
        }
        return segments.joined(separator: "/")
    }

    /// 将相对路径解析为受控账号目录内的真实文件 URL，并执行双重路径穿越与符号链接防护。
    static func resolveSafeFileURL(relativePath: String, in accountDirectory: URL) -> URL? {
        guard let normalizedRelative = validatedRelativePath(relativePath) else {
            return nil
        }

        let canonicalAccount = accountDirectory.resolvingSymlinksInPath().standardizedFileURL
        let blobsDir = canonicalAccount.appendingPathComponent(blobsDirectoryName, isDirectory: true).standardizedFileURL
        let candidate = canonicalAccount.appendingPathComponent(normalizedRelative, isDirectory: false).standardizedFileURL

        // 第一层校验：词法规范化路径必须严格落在 blobs 目录内部。
        let blobsPrefix = blobsDir.path.hasSuffix("/") ? blobsDir.path : blobsDir.path + "/"
        guard candidate.path.hasPrefix(blobsPrefix) else {
            return nil
        }

        // 第二层校验：沿相对路径逐段检查，若任意已存在目录或文件为符号链接则拒绝，防止软链逃逸。
        let segments = normalizedRelative.split(separator: "/").map(String.init)
        var current = canonicalAccount
        for segment in segments {
            current = current.appendingPathComponent(segment)
            if isSymbolicLink(at: current) {
                return nil
            }
        }

        // 若目标文件已存在，解析真实符号链接后仍必须严格位于 blobs 目录内。
        if FileManager.default.fileExists(atPath: candidate.path) {
            let resolvedCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL
            let resolvedBlobsPrefix = blobsDir.resolvingSymlinksInPath().standardizedFileURL.path + "/"
            guard resolvedCandidate.path.hasPrefix(resolvedBlobsPrefix) else {
                return nil
            }
        }

        return candidate
    }

    /// 将账号目录根级元数据文件名（如 `pending-reviews.json`）解析为安全文件 URL。
    /// 仅允许单级文件名，执行词法边界、逐段软链和真实路径边界校验，防止目录穿越或软链逃逸。
    static func resolveSafeMetadataFileURL(fileName: String, in accountDirectory: URL) -> URL? {
        guard !fileName.isEmpty,
              fileName != ".",
              fileName != "..",
              !fileName.hasPrefix("~"),
              !fileName.contains("/"),
              !fileName.contains("\\"),
              !fileName.contains("\0") else {
            return nil
        }

        // 先校验账号目录本身不是符号链接，再解析系统前缀软链（例如 /var -> /private/var）。
        if isSymbolicLink(at: accountDirectory) {
            return nil
        }
        let canonicalAccount = accountDirectory.resolvingSymlinksInPath().standardizedFileURL
        let accountPrefix = canonicalAccount.path.hasSuffix("/") ? canonicalAccount.path : canonicalAccount.path + "/"
        let candidate = canonicalAccount.appendingPathComponent(fileName, isDirectory: false).standardizedFileURL

        guard candidate.path.hasPrefix(accountPrefix),
              !isSymbolicLink(at: candidate) else {
            return nil
        }

        if FileManager.default.fileExists(atPath: candidate.path) {
            let resolvedCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL
            guard resolvedCandidate.path.hasPrefix(accountPrefix) else {
                return nil
            }
        }

        return candidate
    }

    /// 检查路径是否为符号链接（使用 `lstat` 语义的 resourceValues，不跟随链接目标）。
    static func isSymbolicLink(at url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]) else {
            return false
        }
        return values.isSymbolicLink == true
    }

    /// 解析默认生产根目录：`Application Support/OfflineCache/`。
    /// 不放在 `Library/Caches` 中，避免系统随机局部驱逐导致清单与文件失配。
    static func defaultRootDirectory(fileManager: FileManager = .default) -> URL {
        let baseDirectory = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return baseDirectory.appendingPathComponent("OfflineCache", isDirectory: true)
    }

    /// 解析旧版/PR #76 音频缓存根目录：`Library/Caches/LessonAudio/`。
    /// O2 阶段严禁再向该目录写入新文件，仅由 `OfflineAudioCacheAdapter` 按需迁移读出并在清空当前账号时一并归零。
    static func defaultLegacyAudioCachesRootDirectory(fileManager: FileManager = .default) -> URL {
        let baseDirectory = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return baseDirectory.appendingPathComponent("LessonAudio", isDirectory: true)
    }

    /// 去除 MIME 类型参数（例如 `audio/mpeg; charset=binary` 中的参数）并统一转为小写。
    static func normalizedMIME(_ contentType: String?) -> String? {
        guard let raw = contentType else { return nil }
        let main = raw.split(separator: ";").first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let main, !main.isEmpty else { return nil }
        return main
    }

    /// 根据音频 MIME 类型或源文件扩展名推断安全的本地文件扩展名，确保 AVFoundation 能正确识别音频格式。
    static func audioFileExtension(forContentType contentType: String?, fallbackURL: URL? = nil) -> String {
        if let mime = normalizedMIME(contentType) {
            if let preferred = UTType(mimeType: mime)?.preferredFilenameExtension {
                return sanitizedFileExtension(preferred, defaultExtension: "mp3")
            }
            switch mime {
            case "audio/mp3", "audio/mpeg":
                return "mp3"
            case "audio/m4a", "audio/x-m4a", "audio/mp4":
                return "m4a"
            case "audio/wav", "audio/x-wav", "audio/wave":
                return "wav"
            case "audio/aac":
                return "aac"
            case "audio/caf", "audio/x-caf":
                return "caf"
            default:
                break
            }
        }
        if let ext = fallbackURL?.pathExtension, !ext.isEmpty {
            return sanitizedFileExtension(ext, defaultExtension: "mp3")
        }
        return "mp3"
    }

    /// 在断网回落且清单未记录 MIME 类型时，按缓存文件扩展名反推标准音频 MIME 类型。
    static func inferredAudioMIMEType(forFileExtension fileExtension: String) -> String {
        let normalized = sanitizedFileExtension(fileExtension, defaultExtension: "mp3")
        if let preferred = UTType(filenameExtension: normalized)?.preferredMIMEType {
            return preferred
        }
        switch normalized {
        case "wav":
            return "audio/wav"
        case "m4a":
            return "audio/mp4"
        case "aac":
            return "audio/aac"
        case "caf":
            return "audio/x-caf"
        default:
            return "audio/mpeg"
        }
    }
}
