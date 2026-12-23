import Foundation

/// 命中本机受控音频缓存时的匹配结果。
/// `fileURL` 始终指向 O1 `OfflineCacheStore` 管理的 `Application Support/OfflineCache/.../blobs/` 只读文件，
/// 所有权归 `OfflineCacheStore`，播放器只能以 `.borrowedCached` 模式只读使用，绝不可删除。
struct CachedLessonAudioMatch: Equatable, Sendable {
    let fileURL: URL
    let entry: OfflineCacheEntry
}

/// 课文音频缓存收敛适配器（O2）：
///
/// 职责：
/// 1. **收敛双目录**：将 PR #76（`fix/lesson-audio-streaming`）原本落在 `Library/Caches/LessonAudio/<origin>/<account>/`
///    的音频缓存与 O1 `OfflineCacheStore`（`Application Support/OfflineCache/v1/<origin>/<account>/`）收敛到单一真相源；
/// 2. **只往 O1 写**：所有新下载完成的课文音频一律通过 `OfflineCacheStore.storeAudio` 落盘并登记进 `manifest.json`，
///    同时纳入「我的 → 离线内容」真实统计、LRU 容量裁剪与单账号清空；
/// 3. **读时单向迁移**：当 O1 未命中但旧 `Library/Caches/LessonAudio` 存在同账号同 `mediaId` 的健康文件时，
///    原子迁移写入 O1 并删除旧文件，避免重复下载也避免长期残留双份文件；
/// 4. **坏文件自愈**：0 字节文件、截断文件（与 `expectedSize` 不符）或被播放器判定无法解码的坏文件会被自动清理；
/// 5. **清空双目录归零**：通过 `OfflineCacheStore.clearCurrentAccount()` 同时清空 O1 与旧目录中的当前账号空间，
///    绝不影响同设备其他账号或其他 API origin。
@MainActor
final class OfflineAudioCacheAdapter {
    private let store: OfflineCacheStore

    init(store: OfflineCacheStore) {
        self.store = store
    }

    /// 捕获发起网络请求前的双代次写穿令牌，供后续写穿时防止“清空后在途写回”与“切账号串写”。
    func captureWriteToken() -> OfflineCacheWriteToken? {
        store.captureWriteToken()
    }

    /// 为正在播放某课缓存音频的播放器申请运行期活跃 pin 租约，保护该课文正文与音频不被 LRU 淘汰。
    func acquirePlaybackPin(lessonId: String) -> OfflineCachePinLease {
        store.acquirePlaybackPin(lessonId: lessonId)
    }

    /// 查询当前账号是否已有健康的本机缓存音频：
    /// 1. 优先查询 O1 `OfflineCacheStore` 中的 `lesson-media:<lessonId>`；
    /// 2. 核对 `mediaId`（防止服务端更换音频后误播旧文件）与 `expectedSize`（防止截断文件）；
    /// 3. 若 O1 未命中但旧 PR #76 `Library/Caches/LessonAudio` 目录存在健康文件，则单向迁移进 O1 并清理旧文件。
    func cachedAudio(
        lessonId: String,
        mediaId: String? = nil,
        expectedSize: Int64? = nil,
        contentType: String? = nil,
        title: String? = nil,
        contentVersion: Int? = nil,
        generation expectedGeneration: UUID? = nil
    ) async -> CachedLessonAudioMatch? {
        let trimmedLessonId = lessonId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLessonId.isEmpty, store.isBound else {
            return nil
        }

        let targetGeneration = expectedGeneration ?? store.generation
        guard store.generation == targetGeneration else {
            return nil
        }

        let key = OfflineCacheStore.lessonMediaKey(lessonId: trimmedLessonId)

        // 第一步：优先在 O1 受控目录中查找（开启自愈，0 字节或缺失文件会被自动清理）。
        if let hit = await store.readEntry(
            forKey: key,
            generation: targetGeneration,
            selfHealCorrupted: true
        ) {
            // 若已知服务端最新 mediaId 且与缓存登记的 mediaId 不一致，说明服务端替换了新音频；
            // 不直接复用旧音频，交由调用方拉取新音频后覆盖写穿。
            if let mediaId,
               !mediaId.isEmpty,
               let cachedMediaId = hit.entry.mediaId,
               !cachedMediaId.isEmpty,
               cachedMediaId != mediaId {
                return nil
            }

            // 若服务端提供了精确字节数 expectedSize，核对磁盘真实大小；不符视为截断坏文件，立即自愈清理。
            if let expectedSize, expectedSize > 0, hit.entry.byteSize != expectedSize {
                await store.invalidateEntry(forKey: key, generation: targetGeneration)
                return nil
            }

            return CachedLessonAudioMatch(fileURL: hit.fileURL, entry: hit.entry)
        }

        // 第二步：O1 未命中时，按需检查 PR #76 遗留的 Library/Caches/LessonAudio 目录并单向迁移收敛。
        guard let mediaId,
              Self.isValidNumericMediaID(mediaId),
              let legacyDirectory = store.currentLegacyAudioDirectoryURL(),
              let legacyFileURL = Self.locateLegacyAudioFile(
                in: legacyDirectory,
                mediaId: mediaId,
                contentType: contentType
              ) else {
            return nil
        }

        // 核对旧文件完整性：0 字节或与 expectedSize 不符直接删除旧坏文件，避免污染 O1。
        guard let actualSize = Self.regularFileSize(at: legacyFileURL),
              actualSize > 0,
              expectedSize == nil || expectedSize == 0 || actualSize == expectedSize else {
            if !OfflineCachePathPolicy.isSymbolicLink(at: legacyFileURL) {
                try? FileManager.default.removeItem(at: legacyFileURL)
            }
            return nil
        }

        // 捕获当前双代次令牌，将健康旧文件迁移进 O1；若迁移期间发生清空或切账号会被代次拦截。
        guard let token = store.captureWriteToken(), token.generation == targetGeneration else {
            return nil
        }

        let resolvedExtension = OfflineCachePathPolicy.audioFileExtension(
            forContentType: contentType,
            fallbackURL: legacyFileURL
        )
        let resolvedMIME = OfflineCachePathPolicy.normalizedMIME(contentType)
            ?? OfflineCachePathPolicy.inferredAudioMIMEType(forFileExtension: resolvedExtension)

        do {
            _ = try await store.storeAudio(
                from: legacyFileURL,
                lessonId: trimmedLessonId,
                fileExtension: resolvedExtension,
                title: title,
                contentVersion: contentVersion,
                mediaId: mediaId,
                mimeType: resolvedMIME,
                generation: token.generation,
                clearGeneration: token.clearGeneration
            )
            // 仅在确认安全落盘到 O1 之后再删除旧目录文件，防止中途失败造成缓存丢失。
            if !OfflineCachePathPolicy.isSymbolicLink(at: legacyFileURL) {
                try? FileManager.default.removeItem(at: legacyFileURL)
            }
            if let migrated = await store.readEntry(
                forKey: key,
                generation: token.generation,
                selfHealCorrupted: true
            ) {
                return CachedLessonAudioMatch(fileURL: migrated.fileURL, entry: migrated.entry)
            }
        } catch {
            return nil
        }

        return nil
    }

    /// 将下载完成的临时音频文件原子写穿到 O1 `OfflineCacheStore`（严禁写回旧 `Library/Caches/LessonAudio`）：
    /// - 受调用前捕获的 `token`（`generation` + `clearGeneration`）双重守卫；
    /// - 写入成功返回 O1 受控只读 `URL`（同时顺带清理旧目录同 `mediaId` 遗留文件）；
    /// - 若被清空/切账号拒绝、文件为空/截断或磁盘写入失败，返回 `nil`，调用方保留原临时文件按 `.ownedTemporary` 播放。
    func storeAudio(
        from sourceURL: URL,
        lessonId: String,
        mediaId: String?,
        expectedSize: Int64?,
        contentType: String?,
        title: String?,
        contentVersion: Int?,
        token: OfflineCacheWriteToken
    ) async -> URL? {
        let trimmedLessonId = lessonId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLessonId.isEmpty,
              store.isBound,
              store.generation == token.generation,
              store.clearGeneration == token.clearGeneration else {
            return nil
        }

        // 写穿前校验临时文件非空且符合服务端声明大小（如有），不把半截损坏文件写入长期缓存。
        guard let actualSize = Self.regularFileSize(at: sourceURL),
              actualSize > 0,
              expectedSize == nil || expectedSize == 0 || actualSize == expectedSize else {
            return nil
        }

        let resolvedExtension = OfflineCachePathPolicy.audioFileExtension(
            forContentType: contentType,
            fallbackURL: sourceURL
        )
        let resolvedMIME = OfflineCachePathPolicy.normalizedMIME(contentType)
            ?? OfflineCachePathPolicy.inferredAudioMIMEType(forFileExtension: resolvedExtension)

        do {
            _ = try await store.storeAudio(
                from: sourceURL,
                lessonId: trimmedLessonId,
                fileExtension: resolvedExtension,
                title: title,
                contentVersion: contentVersion,
                mediaId: mediaId,
                mimeType: resolvedMIME,
                generation: token.generation,
                clearGeneration: token.clearGeneration
            )
            // 若旧 PR #76 目录仍残留同 mediaId 文件，写穿成功后顺带清理，完成单目录收敛。
            if let mediaId,
               Self.isValidNumericMediaID(mediaId),
               let legacyDirectory = store.currentLegacyAudioDirectoryURL() {
                Self.removeLegacyFiles(in: legacyDirectory, mediaId: mediaId)
            }
            return await store.audioFileURL(lessonId: trimmedLessonId, generation: token.generation)
        } catch {
            // 包括 `OfflineCacheError.staleGeneration`（清空后在途写回被拒）与磁盘写入失败：
            // 绝不抛出打断当前播放，返回 nil 让调用方退回 `.ownedTemporary` 播放即可。
            return nil
        }
    }

    /// 断网回落专用：当 `GET /api/v1/lessons/{id}/media` 遭遇网络错误时，
    /// 检查 O1 中是否存在本课已缓存的健康音频，并还原只读 `LessonMedia` 元数据与受控文件 URL。
    func offlineMedia(
        for lessonId: String,
        generation expectedGeneration: UUID? = nil
    ) async -> (media: LessonMedia, fileURL: URL)? {
        guard let match = await cachedAudio(
            lessonId: lessonId,
            generation: expectedGeneration
        ) else {
            return nil
        }

        let ext = match.fileURL.pathExtension.isEmpty ? "mp3" : match.fileURL.pathExtension
        let contentType = match.entry.mimeType
            ?? OfflineCachePathPolicy.inferredAudioMIMEType(forFileExtension: ext)
        let resolvedMediaId = match.entry.mediaId.flatMap { $0.isEmpty ? nil : $0 }
            ?? "offline-\(lessonId)"
        let resolvedName = match.entry.title ?? "lesson-\(lessonId).\(ext)"

        let media = LessonMedia(
            id: resolvedMediaId,
            lessonId: lessonId,
            originalName: resolvedName,
            contentType: contentType,
            sizeBytes: match.entry.byteSize
        )
        return (media, match.fileURL)
    }

    /// 坏文件自愈清理：当播放器解码 `.borrowedCached` 音频失败，或服务端明确确认本课已无音频时，
    /// 清理 O1 中的音频条目与旧目录残留文件。
    func invalidateAudio(
        lessonId: String,
        mediaId: String? = nil,
        generation expectedGeneration: UUID? = nil,
        clearGeneration expectedClearGeneration: UInt64? = nil
    ) async {
        let trimmedLessonId = lessonId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLessonId.isEmpty else { return }

        let key = OfflineCacheStore.lessonMediaKey(lessonId: trimmedLessonId)
        await store.invalidateEntry(
            forKey: key,
            generation: expectedGeneration,
            clearGeneration: expectedClearGeneration
        )

        if let mediaId,
           Self.isValidNumericMediaID(mediaId),
           let legacyDirectory = store.currentLegacyAudioDirectoryURL() {
            Self.removeLegacyFiles(in: legacyDirectory, mediaId: mediaId)
        }
    }

    /// 清空当前账号的离线缓存（通过 O1 仓库一次性双清 Application Support 与旧 Library/Caches/LessonAudio 目录）。
    @discardableResult
    func clearCurrentAccount() async -> Bool {
        await store.clearCurrentAccount()
    }

    // MARK: - 旧目录（PR #76 Library/Caches/LessonAudio）安全定位与清理辅助

    /// 仅接受纯正整数 mediaId，防止任何路径分隔符或 `..` 注入旧目录查找。
    private static func isValidNumericMediaID(_ mediaId: String) -> Bool {
        !mediaId.isEmpty && mediaId.allSatisfy({ $0.isASCII && $0.isNumber }) && (Int64(mediaId) ?? 0) > 0
    }

    private static func locateLegacyAudioFile(
        in legacyDirectory: URL,
        mediaId: String,
        contentType: String?
    ) -> URL? {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: legacyDirectory.path) else {
            return nil
        }

        if let contentType {
            let ext = OfflineCachePathPolicy.audioFileExtension(forContentType: contentType)
            let exact = legacyDirectory.appendingPathComponent("\(mediaId).\(ext)")
            if isRegularNonSymlinkFile(at: exact) {
                return exact
            }
        }

        guard let entries = try? fileManager.contentsOfDirectory(
            at: legacyDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        let prefix = "\(mediaId)."
        return entries
            .filter { $0.lastPathComponent.hasPrefix(prefix) && isRegularNonSymlinkFile(at: $0) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .first
    }

    private static func removeLegacyFiles(in legacyDirectory: URL, mediaId: String) {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: legacyDirectory,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let prefix = "\(mediaId)."
        for entry in entries where entry.lastPathComponent.hasPrefix(prefix) {
            if !OfflineCachePathPolicy.isSymbolicLink(at: entry) {
                try? fileManager.removeItem(at: entry)
            }
        }
    }

    private static func isRegularNonSymlinkFile(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              !OfflineCachePathPolicy.isSymbolicLink(at: url) else {
            return false
        }
        return true
    }

    private static func regularFileSize(at url: URL) -> Int64? {
        guard isRegularNonSymlinkFile(at: url),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let number = attributes[.size] as? NSNumber else {
            return nil
        }
        return number.int64Value
    }
}
