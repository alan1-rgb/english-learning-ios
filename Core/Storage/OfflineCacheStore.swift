import Combine
import Foundation

/// 线程安全的代次守卫盒：同时保存账号会话代次 `generation` 与清空代次 `clearGeneration`。
/// 主线程（`@MainActor`）在切换账号、退出登录或开始清空当前账号时同步更新该盒，
/// 后台磁盘执行器（`actor`）在写盘与提交 manifest 前实时核对，彻底阻止旧账号迟到写入或“清空后写回”。
private final class OfflineCacheGenerationGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var currentGeneration: UUID
    private var currentClearGeneration: UInt64

    init(generation: UUID, clearGeneration: UInt64) {
        self.currentGeneration = generation
        self.currentClearGeneration = clearGeneration
    }

    /// 同步更新最新代次（由主线程状态变更时立即调用）。
    func update(generation: UUID, clearGeneration: UInt64) {
        lock.lock()
        currentGeneration = generation
        currentClearGeneration = clearGeneration
        lock.unlock()
    }

    /// 校验给定的账号代次与清空代次是否仍与当前最新状态完全一致。
    func matches(generation: UUID, clearGeneration: UInt64) -> Bool {
        lock.lock()
        let isMatch = (currentGeneration == generation && currentClearGeneration == clearGeneration)
        lock.unlock()
        return isMatch
    }

    /// 仅校验账号会话代次是否仍有效（用于只读刷新任务）。
    func matches(generation: UUID) -> Bool {
        lock.lock()
        let isMatch = (currentGeneration == generation)
        lock.unlock()
        return isMatch
    }
}

/// 后台磁盘扫描的快照结果，跨 actor 传递回主线程更新界面。
private struct OfflineDiskScanResult: Sendable {
    let manifest: OfflineCacheManifest
    let stats: OfflineStorageStats
    let isManifestCorrupted: Bool
}

/// 专用串行后台磁盘执行器：
/// 所有目录创建、原子写盘、文件扫描、真实字节统计与目录清空都在这里串行执行，
/// 既保证同一账号目录无并发读写竞态，也避免阻塞主线程触发 `MainThreadWatchdog`。
private actor OfflineCacheDiskWorker {
    private let rootDirectory: URL
    private let generationGuard: OfflineCacheGenerationGuard
    /// 可选测试钩子：在写盘提交 manifest 之前触发，用于 100% 确定性地构造“清空期间迟到写回”竞态测试。
    private let beforeWriteCommitHook: (@Sendable () async -> Void)?

    init(
        rootDirectory: URL,
        generationGuard: OfflineCacheGenerationGuard,
        beforeWriteCommitHook: (@Sendable () async -> Void)? = nil
    ) {
        self.rootDirectory = rootDirectory
        self.generationGuard = generationGuard
        self.beforeWriteCommitHook = beforeWriteCommitHook
    }

    /// 扫描当前账号目录，读取并核对版本化 manifest 与真实磁盘字节数。
    /// 未创建目录时不会主动建目录，直接返回 0 字节空统计。
    func scan(
        accountDirectory: URL,
        fallbackLastClearedAt: Date?,
        expectedGeneration: UUID
    ) throws -> OfflineDiskScanResult {
        guard generationGuard.matches(generation: expectedGeneration) else {
            throw OfflineCacheError.staleGeneration
        }
        return try performScan(accountDirectory: accountDirectory, fallbackLastClearedAt: fallbackLastClearedAt)
    }

    /// 原子写入单条载荷并更新当前账号的 `manifest.json`。
    /// 写入前后与提交 manifest 前均严格核对 `generation` 与 `clearGeneration`。
    func storePayload(
        _ data: Data,
        key: String,
        kind: OfflineCacheResourceKind,
        fileExtension: String,
        contentVersion: Int?,
        title: String?,
        pinnedOverride: Bool?,
        accountDirectory: URL,
        expectedGeneration: UUID,
        expectedClearGeneration: UInt64,
        fallbackLastClearedAt: Date?
    ) async throws -> (OfflineCacheEntry, OfflineDiskScanResult) {
        guard generationGuard.matches(generation: expectedGeneration, clearGeneration: expectedClearGeneration) else {
            throw OfflineCacheError.staleGeneration
        }

        let relativePath = OfflineCachePathPolicy.makeBlobRelativePath(forKey: key, fileExtension: fileExtension)
        guard OfflineCachePathPolicy.validatedRelativePath(relativePath) != nil else {
            throw OfflineCacheError.invalidPath
        }

        let fileManager = FileManager.default
        let blobsDirectory = accountDirectory.appendingPathComponent(
            OfflineCachePathPolicy.blobsDirectoryName,
            isDirectory: true
        )

        // 先准备目录并标记排除 iCloud/iTunes 备份（符合 Apple 离线缓存规范）。
        try ensureExcludedDirectoryExists(rootDirectory, fileManager: fileManager)
        try ensureExcludedDirectoryExists(accountDirectory, fileManager: fileManager)
        try ensureExcludedDirectoryExists(blobsDirectory, fileManager: fileManager)

        guard let destinationURL = OfflineCachePathPolicy.resolveSafeFileURL(
            relativePath: relativePath,
            in: accountDirectory
        ) else {
            throw OfflineCacheError.invalidPath
        }

        // 若单测注入了提交前钩子，允许测试在此精确插入 clearCurrentAccount() 或账号切换。
        if let hook = beforeWriteCommitHook {
            await hook()
        }

        // 在真正落盘前再次核对代次与清空代次，杜绝清空或切账号后的迟到写回。
        guard generationGuard.matches(generation: expectedGeneration, clearGeneration: expectedClearGeneration) else {
            throw OfflineCacheError.staleGeneration
        }

        // 读取当前清单（若尚未存在或已损坏则以空清单重建，确保本次写入后清单恢复健康）。
        let existingManifest = readHealthyManifestIfPresent(in: accountDirectory) ?? OfflineCacheManifest(
            schemaVersion: OfflineCacheManifest.currentSchemaVersion,
            updatedAt: nil,
            lastClearedAt: fallbackLastClearedAt,
            entries: [:]
        )

        // 原子写入载荷文件（Foundation .atomic 先写临时文件再原子重命名，不产生半截文件）。
        do {
            try data.write(to: destinationURL, options: [.atomic])
        } catch {
            throw OfflineCacheError.ioFailure("写入离线文件失败：\(error.localizedDescription)")
        }

        let now = Date()
        let previousEntry = existingManifest.entries[key]
        let resolvedPinned = pinnedOverride ?? previousEntry?.pinned ?? false
        let newEntry = OfflineCacheEntry(
            key: key,
            kind: kind,
            relativePath: relativePath,
            byteSize: Int64(data.count),
            contentVersion: contentVersion,
            title: title,
            pinned: resolvedPinned,
            updatedAt: now,
            lastAccessedAt: now
        )

        var updatedEntries = existingManifest.entries
        updatedEntries[key] = newEntry

        let updatedManifest = OfflineCacheManifest(
            schemaVersion: OfflineCacheManifest.currentSchemaVersion,
            updatedAt: now,
            lastClearedAt: existingManifest.lastClearedAt ?? fallbackLastClearedAt,
            entries: updatedEntries
        )

        // 提交 manifest 前最后一次代次门禁；若刚刚发生清空则回滚刚写出的新文件。
        guard generationGuard.matches(generation: expectedGeneration, clearGeneration: expectedClearGeneration) else {
            try? fileManager.removeItem(at: destinationURL)
            throw OfflineCacheError.staleGeneration
        }

        try writeManifestAtomically(updatedManifest, in: accountDirectory)

        // 若同 key 覆盖写入更换了扩展名（路径变化），清理旧 blob 文件避免产生孤儿文件。
        if let oldPath = previousEntry?.relativePath,
           oldPath != relativePath,
           let oldURL = OfflineCachePathPolicy.resolveSafeFileURL(relativePath: oldPath, in: accountDirectory) {
            try? fileManager.removeItem(at: oldURL)
        }

        let scanResult = try performScan(accountDirectory: accountDirectory, fallbackLastClearedAt: updatedManifest.lastClearedAt)
        return (newEntry, scanResult)
    }

    /// 按逻辑键读取本地只读载荷 URL，并进行路径穿越和常规文件存在性校验。
    func readPayloadURL(
        forKey key: String,
        accountDirectory: URL,
        expectedGeneration: UUID
    ) -> URL? {
        guard generationGuard.matches(generation: expectedGeneration),
              let manifest = readHealthyManifestIfPresent(in: accountDirectory),
              let entry = manifest.entries[key],
              let fileURL = OfflineCachePathPolicy.resolveSafeFileURL(
                relativePath: entry.relativePath,
                in: accountDirectory
              ) else {
            return nil
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              !OfflineCachePathPolicy.isSymbolicLink(at: fileURL) else {
            return nil
        }
        return fileURL
    }

    /// 按逻辑键读取本地载荷字节数据。
    func readPayloadData(
        forKey key: String,
        accountDirectory: URL,
        expectedGeneration: UUID
    ) -> Data? {
        guard let url = readPayloadURL(
            forKey: key,
            accountDirectory: accountDirectory,
            expectedGeneration: expectedGeneration
        ) else {
            return nil
        }
        return try? Data(contentsOf: url)
    }

    /// 删除当前账号的单条缓存记录及对应磁盘载荷文件。
    func removeEntry(
        forKey key: String,
        accountDirectory: URL,
        expectedGeneration: UUID,
        expectedClearGeneration: UInt64,
        fallbackLastClearedAt: Date?
    ) throws -> OfflineDiskScanResult {
        guard generationGuard.matches(generation: expectedGeneration, clearGeneration: expectedClearGeneration) else {
            throw OfflineCacheError.staleGeneration
        }

        guard let manifest = readHealthyManifestIfPresent(in: accountDirectory),
              let existing = manifest.entries[key] else {
            return try performScan(accountDirectory: accountDirectory, fallbackLastClearedAt: fallbackLastClearedAt)
        }

        if let fileURL = OfflineCachePathPolicy.resolveSafeFileURL(
            relativePath: existing.relativePath,
            in: accountDirectory
        ) {
            try? FileManager.default.removeItem(at: fileURL)
        }

        var updatedEntries = manifest.entries
        updatedEntries.removeValue(forKey: key)

        let updatedManifest = OfflineCacheManifest(
            schemaVersion: OfflineCacheManifest.currentSchemaVersion,
            updatedAt: Date(),
            lastClearedAt: manifest.lastClearedAt ?? fallbackLastClearedAt,
            entries: updatedEntries
        )

        guard generationGuard.matches(generation: expectedGeneration, clearGeneration: expectedClearGeneration) else {
            throw OfflineCacheError.staleGeneration
        }

        try writeManifestAtomically(updatedManifest, in: accountDirectory)
        return try performScan(accountDirectory: accountDirectory, fallbackLastClearedAt: updatedManifest.lastClearedAt)
    }

    /// 更新指定条目（或一组条目）的固定标记（`pinned`）。
    /// 返回是否至少有一条真实存在的记录被更新。
    func setPinned(
        _ pinned: Bool,
        forKeys keys: [String],
        accountDirectory: URL,
        expectedGeneration: UUID,
        expectedClearGeneration: UInt64,
        fallbackLastClearedAt: Date?
    ) throws -> (Bool, OfflineDiskScanResult) {
        guard generationGuard.matches(generation: expectedGeneration, clearGeneration: expectedClearGeneration) else {
            throw OfflineCacheError.staleGeneration
        }

        guard let manifest = readHealthyManifestIfPresent(in: accountDirectory) else {
            let scanResult = try performScan(accountDirectory: accountDirectory, fallbackLastClearedAt: fallbackLastClearedAt)
            return (false, scanResult)
        }

        var updatedEntries = manifest.entries
        var matchedAny = false
        let now = Date()

        for key in keys {
            guard let existing = updatedEntries[key] else { continue }
            matchedAny = true
            updatedEntries[key] = OfflineCacheEntry(
                key: existing.key,
                kind: existing.kind,
                relativePath: existing.relativePath,
                byteSize: existing.byteSize,
                contentVersion: existing.contentVersion,
                title: existing.title,
                pinned: pinned,
                updatedAt: existing.updatedAt,
                lastAccessedAt: now
            )
        }

        guard matchedAny else {
            let scanResult = try performScan(accountDirectory: accountDirectory, fallbackLastClearedAt: manifest.lastClearedAt ?? fallbackLastClearedAt)
            return (false, scanResult)
        }

        let updatedManifest = OfflineCacheManifest(
            schemaVersion: OfflineCacheManifest.currentSchemaVersion,
            updatedAt: now,
            lastClearedAt: manifest.lastClearedAt ?? fallbackLastClearedAt,
            entries: updatedEntries
        )

        guard generationGuard.matches(generation: expectedGeneration, clearGeneration: expectedClearGeneration) else {
            throw OfflineCacheError.staleGeneration
        }

        try writeManifestAtomically(updatedManifest, in: accountDirectory)
        let scanResult = try performScan(accountDirectory: accountDirectory, fallbackLastClearedAt: updatedManifest.lastClearedAt)
        return (true, scanResult)
    }

    /// 彻底清空当前账号目录，使磁盘占用精确归零（0 B）。
    /// 绝不触碰父目录中的其他账号目录或其他 API origin 目录。
    func clearAccountDirectory(_ accountDirectory: URL) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: accountDirectory.path) else {
            return
        }
        do {
            try fileManager.removeItem(at: accountDirectory)
        } catch {
            throw OfflineCacheError.ioFailure("清空当前账号缓存失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 私有磁盘辅助方法

    /// 创建目录并设置 `isExcludedFromBackup = true`，避免离线缓存被 iCloud 备份。
    private func ensureExcludedDirectoryExists(_ directory: URL, fileManager: FileManager) throws {
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            var mutableURL = directory
            try? mutableURL.setResourceValues(resourceValues)
        } catch {
            throw OfflineCacheError.ioFailure("创建缓存目录失败：\(error.localizedDescription)")
        }
    }

    /// 读取并验证 `manifest.json`；若缺失、损坏或 schemaVersion 不兼容则返回 nil。
    private func readHealthyManifestIfPresent(in accountDirectory: URL) -> OfflineCacheManifest? {
        let manifestURL = accountDirectory.appendingPathComponent(OfflineCachePathPolicy.manifestFileName)
        guard FileManager.default.fileExists(atPath: manifestURL.path),
              !OfflineCachePathPolicy.isSymbolicLink(at: manifestURL),
              let data = try? Data(contentsOf: manifestURL),
              let decoded = try? OfflineCacheManifest.makeDecoder().decode(OfflineCacheManifest.self, from: data),
              decoded.schemaVersion == OfflineCacheManifest.currentSchemaVersion else {
            return nil
        }
        return decoded
    }

    /// 原子写入当前账号清单文件。
    private func writeManifestAtomically(_ manifest: OfflineCacheManifest, in accountDirectory: URL) throws {
        let manifestURL = accountDirectory.appendingPathComponent(OfflineCachePathPolicy.manifestFileName)
        do {
            let data = try OfflineCacheManifest.makeEncoder().encode(manifest)
            try data.write(to: manifestURL, options: [.atomic])
        } catch {
            throw OfflineCacheError.ioFailure("保存离线清单失败：\(error.localizedDescription)")
        }
    }

    /// 执行当前账号目录的完整扫描：
    /// 1. 递归枚举所有常规文件，跳过任何符号链接（防止越界统计）；
    /// 2. 解析 `manifest.json`，若非法或版本不兼容则标记 `isManifestCorrupted = true`；
    /// 3. 将清单条目与磁盘真实文件交叉核对，准确区分有效条目、缺失载荷与孤儿文件。
    private func performScan(
        accountDirectory: URL,
        fallbackLastClearedAt: Date?
    ) throws -> OfflineDiskScanResult {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: accountDirectory.path) else {
            let emptyManifest = OfflineCacheManifest(
                schemaVersion: OfflineCacheManifest.currentSchemaVersion,
                updatedAt: nil,
                lastClearedAt: fallbackLastClearedAt,
                entries: [:]
            )
            let emptyStats = OfflineStorageStats(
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
                lastClearedAt: fallbackLastClearedAt
            )
            return OfflineDiskScanResult(manifest: emptyManifest, stats: emptyStats, isManifestCorrupted: false)
        }

        // 先规范化并解析系统软链（例如 iOS/macOS 上 `/var` -> `/private/var`），确保后续相对路径截断稳定。
        let canonicalAccountDir = accountDirectory.resolvingSymlinksInPath().standardizedFileURL
        let accountPrefix = canonicalAccountDir.path.hasSuffix("/")
            ? canonicalAccountDir.path
            : canonicalAccountDir.path + "/"
        let rawAccountPrefix = accountDirectory.standardizedFileURL.path.hasSuffix("/")
            ? accountDirectory.standardizedFileURL.path
            : accountDirectory.standardizedFileURL.path + "/"

        var totalBytes: Int64 = 0
        var payloadBytes: Int64 = 0
        var manifestBytes: Int64 = 0
        var diskFiles: [String: Int64] = [:]

        let resourceKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        if let enumerator = fileManager.enumerator(
            at: canonicalAccountDir,
            includingPropertiesForKeys: Array(resourceKeys),
            options: []
        ) {
            for case let fileURL as URL in enumerator {
                let values = try? fileURL.resourceValues(forKeys: resourceKeys)
                // 发现符号链接立即跳过且不进入其子目录，杜绝软链逃逸统计。
                if values?.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                guard values?.isRegularFile == true else { continue }

                let filePath = fileURL.standardizedFileURL.path
                let relativePath: String
                if filePath.hasPrefix(accountPrefix) {
                    relativePath = String(filePath.dropFirst(accountPrefix.count))
                } else if filePath.hasPrefix(rawAccountPrefix) {
                    relativePath = String(filePath.dropFirst(rawAccountPrefix.count))
                } else {
                    continue
                }

                let size = Int64(values?.fileSize ?? 0)
                totalBytes += size
                diskFiles[relativePath] = size

                if relativePath == OfflineCachePathPolicy.manifestFileName {
                    manifestBytes = size
                } else if relativePath.hasPrefix(OfflineCachePathPolicy.blobsDirectoryName + "/") {
                    payloadBytes += size
                }
            }
        }

        // 读取并校验 manifest.json。
        var decodedManifest: OfflineCacheManifest?
        var isManifestCorrupted = false
        let manifestURL = canonicalAccountDir.appendingPathComponent(OfflineCachePathPolicy.manifestFileName)
        if diskFiles[OfflineCachePathPolicy.manifestFileName] != nil {
            if let data = try? Data(contentsOf: manifestURL),
               let parsed = try? OfflineCacheManifest.makeDecoder().decode(OfflineCacheManifest.self, from: data),
               parsed.schemaVersion == OfflineCacheManifest.currentSchemaVersion {
                decodedManifest = parsed
            } else {
                // 清单损坏或 schemaVersion 不兼容：记录标记，安全降级不崩溃。
                isManifestCorrupted = true
            }
        }

        var validEntries: [String: OfflineCacheEntry] = [:]
        var referencedPaths = Set<String>()
        var countsByKind: [OfflineCacheResourceKind: Int] = [:]
        var bytesByKind: [OfflineCacheResourceKind: Int64] = [:]
        var pinnedCount = 0
        var missingPayloadCount = 0

        if let manifest = decodedManifest {
            for (key, entry) in manifest.entries {
                guard let normalizedRelative = OfflineCachePathPolicy.validatedRelativePath(entry.relativePath),
                      OfflineCachePathPolicy.resolveSafeFileURL(
                        relativePath: normalizedRelative,
                        in: canonicalAccountDir
                      ) != nil,
                      let actualSize = diskFiles[normalizedRelative] else {
                    missingPayloadCount += 1
                    continue
                }

                // 以真实磁盘字节数校准展示数据，确保统计与界面列表一致。
                let verifiedEntry = OfflineCacheEntry(
                    key: entry.key,
                    kind: entry.kind,
                    relativePath: normalizedRelative,
                    byteSize: actualSize,
                    contentVersion: entry.contentVersion,
                    title: entry.title,
                    pinned: entry.pinned,
                    updatedAt: entry.updatedAt,
                    lastAccessedAt: entry.lastAccessedAt
                )
                validEntries[key] = verifiedEntry
                referencedPaths.insert(normalizedRelative)
                countsByKind[entry.kind, default: 0] += 1
                bytesByKind[entry.kind, default: 0] += actualSize
                if entry.pinned {
                    pinnedCount += 1
                }
            }
        }

        // 统计孤儿文件：磁盘上除 manifest.json 和合法引用之外的常规文件。
        let orphanFileCount = diskFiles.keys.reduce(0) { count, relativePath in
            if relativePath == OfflineCachePathPolicy.manifestFileName || referencedPaths.contains(relativePath) {
                return count
            }
            return count + 1
        }

        let resolvedLastClearedAt = decodedManifest?.lastClearedAt ?? fallbackLastClearedAt
        let publishedManifest = OfflineCacheManifest(
            schemaVersion: OfflineCacheManifest.currentSchemaVersion,
            updatedAt: decodedManifest?.updatedAt,
            lastClearedAt: resolvedLastClearedAt,
            entries: validEntries
        )
        let stats = OfflineStorageStats(
            totalBytes: totalBytes,
            payloadBytes: payloadBytes,
            manifestBytes: manifestBytes,
            entryCount: validEntries.count,
            pinnedCount: pinnedCount,
            countsByKind: countsByKind,
            bytesByKind: bytesByKind,
            orphanFileCount: orphanFileCount,
            missingPayloadCount: missingPayloadCount,
            lastUpdatedAt: decodedManifest?.updatedAt,
            lastClearedAt: resolvedLastClearedAt
        )

        return OfflineDiskScanResult(
            manifest: publishedManifest,
            stats: stats,
            isManifestCorrupted: isManifestCorrupted
        )
    }
}

/// iOS 离线缓存层核心仓库（O1 基座）。
///
/// 关键设计约束：
/// 1. 账号隔离严格沿用 `LessonHistoryStore`：`SHA256(origin)` + `SHA256(trimmedUsername)`，
///    物理落盘在 `Application Support/OfflineCache/v1/<originDigest>/<accountDigest>/`；
/// 2. 通过 `generation`（账号会话代次）+ `clearGeneration`（清空代次）双重校验，防止旧账号迟到写入与清空后写回；
/// 3. 所有磁盘 I/O 委托后台 `OfflineCacheDiskWorker` 串行执行，不阻塞主线程；
/// 4. O1 生产业务路径 0 处调用写入接口，同时完整预置兼容 O2 的稳定契约方法（`saveLesson` / `loadLesson` /
///    `storeAudio` / `audioFileURL` / `pin` / `unpin` / `clearCurrentAccount`）。
@MainActor
final class OfflineCacheStore: ObservableObject {
    /// 当前是否已绑定通过验证的账号空间；未绑定时禁止写入与清空。
    @Published private(set) var isBound = false
    /// 是否正在执行磁盘统计刷新或清空操作，用于界面防重入。
    @Published private(set) var isWorking = false
    /// 当前账号的已核验离线清单（O1 生产路径为空）。
    @Published private(set) var manifest = OfflineCacheManifest.empty
    /// 当前账号目录的真实磁盘容量与健康度统计。
    @Published private(set) var stats = OfflineStorageStats.empty
    /// 当前账号的 `manifest.json` 是否损坏或版本不兼容（提示用户可通过清空修复）。
    @Published private(set) var isManifestCorrupted = false
    /// 最近一次刷新或清空失败时的中文可恢复提示。
    @Published private(set) var errorMessage: String?

    /// 账号会话代次：每次 `activate` / `restore` / `reset` 立即更换，用于拒绝旧会话的迟到写入。
    private(set) var generation = UUID()
    /// 清空代次：每次调用 `clearCurrentAccount()` 或切换/解绑账号时单调递增，用于拒绝清空前发起的在途写入回写磁盘。
    private(set) var clearGeneration: UInt64 = 0

    /// 与 `LessonHistoryStore` / `TTSReadingPreferences` 保持完全一致的 Identity Codable 结构，
    /// 仅存储 `tokenDigest` 与带命名空间前缀的 `accountKey`，绝不保存明文 token 或用户名。
    private struct Identity: Codable {
        let tokenDigest: String
        let accountKey: String
    }

    private let defaults: UserDefaults
    private let namespace: String
    private let rootDirectory: URL
    private let writeDefaults: (Data, String) throws -> Void
    private let generationGuard: OfflineCacheGenerationGuard
    private let worker: OfflineCacheDiskWorker

    private var activeAccountDigest: String?
    private var lastClearedAtInSession: Date?
    private var activeRefreshTask: Task<Void, Never>?

    private var accountPrefix: String { "english-learning:offline-cache:\(namespace):" }
    private var identityKey: String { "english-learning:offline-cache-identity:\(namespace)" }

    /// 暴露根目录给内部测试，便于校验 `isExcludedFromBackup` 与目录隔离布局。
    var storageRootDirectoryURL: URL { rootDirectory }

    /// 初始化离线缓存仓库。
    /// - Parameters:
    ///   - defaults: 存储账号身份映射的 `UserDefaults`，测试可注入独立 suite。
    ///   - origin: 当前 API 服务器地址字符串，默认取 `Config.apiBaseURL`。
    ///   - rootDirectory: 离线缓存根目录，默认落在 `Application Support/OfflineCache/`，测试可注入临时目录。
    ///   - writeDefaults: 可注入会失败的 `UserDefaults` 写入闭包，用于异常容错测试。
    ///   - beforeWriteCommitHook: 可注入写盘提交前异步钩子，用于确定性测试 `clearGeneration` 防清空后写回。
    init(
        defaults: UserDefaults = .standard,
        origin: String = Config.apiBaseURL?.absoluteString ?? "",
        rootDirectory: URL? = nil,
        writeDefaults: ((Data, String) throws -> Void)? = nil,
        beforeWriteCommitHook: (@Sendable () async -> Void)? = nil
    ) {
        self.defaults = defaults
        self.namespace = OfflineCachePathPolicy.digest(origin)
        let resolvedRoot = rootDirectory ?? OfflineCachePathPolicy.defaultRootDirectory()
        self.rootDirectory = resolvedRoot
        self.writeDefaults = writeDefaults ?? { defaults.set($0, forKey: $1) }

        let initialGeneration = UUID()
        self.generation = initialGeneration
        self.clearGeneration = 0
        let guardBox = OfflineCacheGenerationGuard(generation: initialGeneration, clearGeneration: 0)
        self.generationGuard = guardBox
        self.worker = OfflineCacheDiskWorker(
            rootDirectory: resolvedRoot,
            generationGuard: guardBox,
            beforeWriteCommitHook: beforeWriteCommitHook
        )
    }

    // MARK: - 账号生命周期（与 LessonHistoryStore 严格对齐）

    /// 登录成功后绑定当前账号空间。
    /// 先移除旧映射再写新映射，避免新映射写入失败时重启误恢复上一账号。
    func activate(username: String, token: String) {
        defaults.removeObject(forKey: identityKey)
        let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUsername.isEmpty else {
            select(accountDigest: nil)
            return
        }

        let accountDigest = OfflineCachePathPolicy.digest(trimmedUsername)
        let identity = Identity(
            tokenDigest: OfflineCachePathPolicy.digest(token),
            accountKey: accountPrefix + accountDigest
        )
        if let data = try? JSONEncoder().encode(identity) {
            try? writeDefaults(data, identityKey)
        }
        select(accountDigest: accountDigest)
    }

    /// 冷启动恢复已登录账号：
    /// 1. 优先核验本仓库自己的 `offline-cache-identity`；
    /// 2. 若为老版本升级，依次尝试复用已核验的 `lesson-history-identity` 与 `reading-identity` 中的用户名摘要，
    ///    仅迁移摘要本身，免重登即可启用独立离线空间；
    /// 3. 任何校验不通过时保持未绑定状态，绝不猜测账号归属。
    func restore(token: String) {
        let tokenDigest = OfflineCachePathPolicy.digest(token)

        if let digest = verifiedAccountDigest(
            forIdentityKey: identityKey,
            expectedPrefix: accountPrefix,
            tokenDigest: tokenDigest
        ) {
            select(accountDigest: digest)
            return
        }

        // 老用户无缝升级迁移：依次检查课文历史身份与朗读偏好身份。
        let legacySources: [(identityKey: String, prefix: String)] = [
            (
                "english-learning:lesson-history-identity:\(namespace)",
                "english-learning:lesson-history:\(namespace):"
            ),
            (
                "english-learning:reading-identity:\(namespace)",
                "english-learning:reading-preferences:\(namespace):"
            )
        ]

        for source in legacySources {
            if let digest = verifiedAccountDigest(
                forIdentityKey: source.identityKey,
                expectedPrefix: source.prefix,
                tokenDigest: tokenDigest
            ) {
                let migrated = Identity(
                    tokenDigest: tokenDigest,
                    accountKey: accountPrefix + digest
                )
                if let data = try? JSONEncoder().encode(migrated) {
                    try? writeDefaults(data, identityKey)
                }
                select(accountDigest: digest)
                return
            }
        }

        select(accountDigest: nil)
    }

    /// 退出登录或会话过期（401）时解绑当前账号：
    /// 删除身份映射、刷新代次、清空内存展示态，但保留磁盘上各账号目录（同账号重登不丢离线内容，换号完全不可见）。
    func reset() {
        defaults.removeObject(forKey: identityKey)
        select(accountDigest: nil)
    }

    /// 返回当前已绑定账号的物理目录 URL（仅包含哈希摘要，不含明文 origin 或用户名）。
    func currentAccountDirectoryURL() -> URL? {
        guard let digest = activeAccountDigest,
              OfflineCachePathPolicy.isValidDigest(namespace),
              OfflineCachePathPolicy.isValidDigest(digest) else {
            return nil
        }
        return rootDirectory
            .appendingPathComponent(OfflineCachePathPolicy.layoutVersion, isDirectory: true)
            .appendingPathComponent(namespace, isDirectory: true)
            .appendingPathComponent(digest, isDirectory: true)
    }

    // MARK: - 统计刷新与单账号清空

    /// 刷新当前账号的真实磁盘容量统计与清单状态。
    func refresh() async {
        guard isBound, let directory = currentAccountDirectoryURL() else {
            manifest = .empty
            stats = .empty
            isManifestCorrupted = false
            return
        }

        let capturedGeneration = generation
        let capturedClearGeneration = clearGeneration
        isWorking = true
        errorMessage = nil
        defer {
            if generation == capturedGeneration && clearGeneration == capturedClearGeneration {
                isWorking = false
            }
        }

        do {
            let result = try await worker.scan(
                accountDirectory: directory,
                fallbackLastClearedAt: lastClearedAtInSession,
                expectedGeneration: capturedGeneration
            )
            // 仅当账号代次与清空代次都未发生变化时才回写界面状态，防止旧扫描覆盖刚清空的结果。
            guard generation == capturedGeneration, clearGeneration == capturedClearGeneration else {
                return
            }
            applyScanResult(result)
        } catch OfflineCacheError.staleGeneration {
            return
        } catch {
            guard generation == capturedGeneration else { return }
            errorMessage = "读取本机离线缓存统计失败，请稍后重试。"
        }
    }

    /// 清空当前已绑定账号的全部本机离线缓存文件与清单。
    /// - Returns: 是否成功完成清空（未绑定或磁盘删除失败返回 `false`）。
    /// - Note: 只删除当前账号目录，绝不影响同设备其他账号或其他 API origin 的离线缓存。
    @discardableResult
    func clearCurrentAccount() async -> Bool {
        guard isBound, let directory = currentAccountDirectoryURL() else {
            return false
        }

        // 在任何 await 之前先同步递增 clearGeneration 并写入守卫盒，
        // 立刻阻断所有在途旧写入任务在清空后写回磁盘或内存。
        let capturedGeneration = generation
        clearGeneration &+= 1
        let targetClearGeneration = clearGeneration
        generationGuard.update(generation: capturedGeneration, clearGeneration: targetClearGeneration)
        activeRefreshTask?.cancel()
        activeRefreshTask = nil

        isWorking = true
        errorMessage = nil
        defer {
            if generation == capturedGeneration && clearGeneration == targetClearGeneration {
                isWorking = false
            }
        }

        do {
            try await worker.clearAccountDirectory(directory)
            guard generation == capturedGeneration, clearGeneration == targetClearGeneration else {
                return false
            }
            let clearedAt = Date()
            lastClearedAtInSession = clearedAt
            manifest = OfflineCacheManifest(
                schemaVersion: OfflineCacheManifest.currentSchemaVersion,
                updatedAt: nil,
                lastClearedAt: clearedAt,
                entries: [:]
            )
            stats = OfflineStorageStats(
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
                lastClearedAt: clearedAt
            )
            isManifestCorrupted = false
            return true
        } catch {
            guard generation == capturedGeneration else { return false }
            errorMessage = "清空当前账号缓存失败，请重试。"
            return false
        }
    }

    // MARK: - 通用基础存储原语（O1 生产路径 0 处调用，供 O2 契约与 XCTest 使用）

    /// 原子保存一份离线载荷并更新当前账号清单。
    @discardableResult
    func storePayload(
        _ data: Data,
        key: String,
        kind: OfflineCacheResourceKind,
        fileExtension: String = "bin",
        contentVersion: Int? = nil,
        title: String? = nil,
        pinned: Bool? = nil,
        generation expectedGeneration: UUID,
        clearGeneration expectedClearGeneration: UInt64? = nil
    ) async throws -> OfflineCacheEntry {
        guard isBound, let directory = currentAccountDirectoryURL() else {
            throw OfflineCacheError.unbound
        }
        let targetClearGeneration = expectedClearGeneration ?? clearGeneration
        guard generation == expectedGeneration, clearGeneration == targetClearGeneration else {
            throw OfflineCacheError.staleGeneration
        }
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw OfflineCacheError.invalidKey
        }

        let (entry, scanResult) = try await worker.storePayload(
            data,
            key: trimmedKey,
            kind: kind,
            fileExtension: fileExtension,
            contentVersion: contentVersion,
            title: title,
            pinnedOverride: pinned,
            accountDirectory: directory,
            expectedGeneration: expectedGeneration,
            expectedClearGeneration: targetClearGeneration,
            fallbackLastClearedAt: lastClearedAtInSession
        )

        guard generation == expectedGeneration, clearGeneration == targetClearGeneration else {
            throw OfflineCacheError.staleGeneration
        }
        applyScanResult(scanResult)
        return entry
    }

    /// 按逻辑键读取已缓存文件的只读本地 URL；未绑定、代次过期或文件不存在时返回 `nil`。
    func readPayloadURL(forKey key: String, generation expectedGeneration: UUID) async -> URL? {
        guard isBound,
              generation == expectedGeneration,
              let directory = currentAccountDirectoryURL() else {
            return nil
        }
        return await worker.readPayloadURL(
            forKey: key,
            accountDirectory: directory,
            expectedGeneration: expectedGeneration
        )
    }

    /// 按逻辑键读取已缓存文件的原始字节数据；未绑定、代次过期或文件不存在时返回 `nil`。
    func readPayloadData(forKey key: String, generation expectedGeneration: UUID) async -> Data? {
        guard isBound,
              generation == expectedGeneration,
              let directory = currentAccountDirectoryURL() else {
            return nil
        }
        return await worker.readPayloadData(
            forKey: key,
            accountDirectory: directory,
            expectedGeneration: expectedGeneration
        )
    }

    /// 删除单条已缓存记录及其磁盘文件。
    func removeEntry(
        forKey key: String,
        generation expectedGeneration: UUID,
        clearGeneration expectedClearGeneration: UInt64? = nil
    ) async throws {
        guard isBound, let directory = currentAccountDirectoryURL() else {
            throw OfflineCacheError.unbound
        }
        let targetClearGeneration = expectedClearGeneration ?? clearGeneration
        guard generation == expectedGeneration, clearGeneration == targetClearGeneration else {
            throw OfflineCacheError.staleGeneration
        }

        let scanResult = try await worker.removeEntry(
            forKey: key,
            accountDirectory: directory,
            expectedGeneration: expectedGeneration,
            expectedClearGeneration: targetClearGeneration,
            fallbackLastClearedAt: lastClearedAtInSession
        )

        guard generation == expectedGeneration, clearGeneration == targetClearGeneration else {
            throw OfflineCacheError.staleGeneration
        }
        applyScanResult(scanResult)
    }

    // MARK: - O2 兼容契约接口（课文文本、课文音频与固定标记，O1 生产路径 0 处调用）

    /// O2 课文正文缓存的统一逻辑键。
    static func lessonTextKey(lessonId: String) -> String {
        "lesson:\(lessonId)"
    }

    /// O2 课文音频缓存的统一逻辑键（课文音频归 O2 管理）。
    static func lessonMediaKey(lessonId: String) -> String {
        "lesson-media:\(lessonId)"
    }

    /// O2 契约：保存课文离线正文快照（原始 JSON 字节）。
    @discardableResult
    func saveLesson(
        _ data: Data,
        lessonId: String,
        title: String? = nil,
        contentVersion: Int? = nil,
        pinned: Bool? = nil,
        generation expectedGeneration: UUID,
        clearGeneration expectedClearGeneration: UInt64? = nil
    ) async throws -> OfflineCacheEntry {
        let trimmedId = lessonId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else { throw OfflineCacheError.invalidKey }
        return try await storePayload(
            data,
            key: Self.lessonTextKey(lessonId: trimmedId),
            kind: .lessonText,
            fileExtension: "json",
            contentVersion: contentVersion,
            title: title,
            pinned: pinned,
            generation: expectedGeneration,
            clearGeneration: expectedClearGeneration
        )
    }

    /// O2 契约：保存任意可编码课文快照模型（薄适配封装）。
    @discardableResult
    func saveLesson<T: Encodable>(
        _ payload: T,
        lessonId: String,
        title: String? = nil,
        contentVersion: Int? = nil,
        pinned: Bool? = nil,
        generation expectedGeneration: UUID,
        clearGeneration expectedClearGeneration: UInt64? = nil
    ) async throws -> OfflineCacheEntry {
        let data = try OfflineCacheManifest.makeEncoder().encode(payload)
        return try await saveLesson(
            data,
            lessonId: lessonId,
            title: title,
            contentVersion: contentVersion,
            pinned: pinned,
            generation: expectedGeneration,
            clearGeneration: expectedClearGeneration
        )
    }

    /// O2 契约：读取已缓存的课文原始 JSON 字节。
    func loadLesson(lessonId: String, generation expectedGeneration: UUID? = nil) async -> Data? {
        let trimmedId = lessonId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else { return nil }
        let targetGeneration = expectedGeneration ?? generation
        return await readPayloadData(
            forKey: Self.lessonTextKey(lessonId: trimmedId),
            generation: targetGeneration
        )
    }

    /// O2 契约：读取并解码已缓存的课文模型（支持 `LessonDetail` 等 `Decodable` 类型，无需修改 `LessonModels.swift`）。
    func loadLesson<T: Decodable>(
        _ type: T.Type,
        lessonId: String,
        generation expectedGeneration: UUID? = nil
    ) async -> T? {
        guard let data = await loadLesson(lessonId: lessonId, generation: expectedGeneration) else {
            return nil
        }
        return try? OfflineCacheManifest.makeDecoder().decode(type, from: data)
    }

    /// O2 契约：保存课文音频字节到当前账号的受控 `blobs/` 目录。
    @discardableResult
    func storeAudio(
        _ data: Data,
        lessonId: String,
        fileExtension: String = "mp3",
        title: String? = nil,
        contentVersion: Int? = nil,
        pinned: Bool? = nil,
        generation expectedGeneration: UUID,
        clearGeneration expectedClearGeneration: UInt64? = nil
    ) async throws -> OfflineCacheEntry {
        let trimmedId = lessonId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else { throw OfflineCacheError.invalidKey }
        return try await storePayload(
            data,
            key: Self.lessonMediaKey(lessonId: trimmedId),
            kind: .lessonMedia,
            fileExtension: fileExtension,
            contentVersion: contentVersion,
            title: title,
            pinned: pinned,
            generation: expectedGeneration,
            clearGeneration: expectedClearGeneration
        )
    }

    /// O2 契约：从临时文件复制保存课文音频到受控缓存目录（不删除调用方临时文件，保持所有权边界清晰）。
    @discardableResult
    func storeAudio(
        from sourceURL: URL,
        lessonId: String,
        fileExtension: String? = nil,
        title: String? = nil,
        contentVersion: Int? = nil,
        pinned: Bool? = nil,
        generation expectedGeneration: UUID,
        clearGeneration expectedClearGeneration: UInt64? = nil
    ) async throws -> OfflineCacheEntry {
        let data: Data
        do {
            data = try Data(contentsOf: sourceURL)
        } catch {
            throw OfflineCacheError.ioFailure("读取待缓存音频文件失败：\(error.localizedDescription)")
        }
        let resolvedExtension = fileExtension ?? (sourceURL.pathExtension.isEmpty ? "mp3" : sourceURL.pathExtension)
        return try await storeAudio(
            data,
            lessonId: lessonId,
            fileExtension: resolvedExtension,
            title: title,
            contentVersion: contentVersion,
            pinned: pinned,
            generation: expectedGeneration,
            clearGeneration: expectedClearGeneration
        )
    }

    /// O2 契约：返回当前账号已缓存课文音频的受控本地只读 URL。
    /// 调用方（播放器）不得删除该 URL 指向的文件；该文件所有权归 `OfflineCacheStore`。
    func audioFileURL(lessonId: String, generation expectedGeneration: UUID? = nil) async -> URL? {
        let trimmedId = lessonId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else { return nil }
        let targetGeneration = expectedGeneration ?? generation
        return await readPayloadURL(
            forKey: Self.lessonMediaKey(lessonId: trimmedId),
            generation: targetGeneration
        )
    }

    /// O2 契约：按逻辑键固定单条缓存记录。
    @discardableResult
    func pin(
        key: String,
        generation expectedGeneration: UUID,
        clearGeneration expectedClearGeneration: UInt64? = nil
    ) async throws -> Bool {
        try await updatePinned(
            true,
            forKeys: [key],
            generation: expectedGeneration,
            clearGeneration: expectedClearGeneration
        )
    }

    /// O2 契约：按逻辑键取消固定单条缓存记录。
    @discardableResult
    func unpin(
        key: String,
        generation expectedGeneration: UUID,
        clearGeneration expectedClearGeneration: UInt64? = nil
    ) async throws -> Bool {
        try await updatePinned(
            false,
            forKeys: [key],
            generation: expectedGeneration,
            clearGeneration: expectedClearGeneration
        )
    }

    /// O2 契约：按课文 ID 固定该课文的离线正文与离线音频（若已缓存）。
    @discardableResult
    func pin(
        lessonId: String,
        generation expectedGeneration: UUID,
        clearGeneration expectedClearGeneration: UInt64? = nil
    ) async throws -> Bool {
        let trimmedId = lessonId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else { throw OfflineCacheError.invalidKey }
        return try await updatePinned(
            true,
            forKeys: [Self.lessonTextKey(lessonId: trimmedId), Self.lessonMediaKey(lessonId: trimmedId)],
            generation: expectedGeneration,
            clearGeneration: expectedClearGeneration
        )
    }

    /// O2 契约：按课文 ID 取消固定该课文的离线正文与离线音频。
    @discardableResult
    func unpin(
        lessonId: String,
        generation expectedGeneration: UUID,
        clearGeneration expectedClearGeneration: UInt64? = nil
    ) async throws -> Bool {
        let trimmedId = lessonId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedId.isEmpty else { throw OfflineCacheError.invalidKey }
        return try await updatePinned(
            false,
            forKeys: [Self.lessonTextKey(lessonId: trimmedId), Self.lessonMediaKey(lessonId: trimmedId)],
            generation: expectedGeneration,
            clearGeneration: expectedClearGeneration
        )
    }

    // MARK: - 私有辅助

    private func updatePinned(
        _ pinned: Bool,
        forKeys keys: [String],
        generation expectedGeneration: UUID,
        clearGeneration expectedClearGeneration: UInt64?
    ) async throws -> Bool {
        guard isBound, let directory = currentAccountDirectoryURL() else {
            throw OfflineCacheError.unbound
        }
        let targetClearGeneration = expectedClearGeneration ?? clearGeneration
        guard generation == expectedGeneration, clearGeneration == targetClearGeneration else {
            throw OfflineCacheError.staleGeneration
        }

        let (updated, scanResult) = try await worker.setPinned(
            pinned,
            forKeys: keys,
            accountDirectory: directory,
            expectedGeneration: expectedGeneration,
            expectedClearGeneration: targetClearGeneration,
            fallbackLastClearedAt: lastClearedAtInSession
        )

        guard generation == expectedGeneration, clearGeneration == targetClearGeneration else {
            throw OfflineCacheError.staleGeneration
        }
        applyScanResult(scanResult)
        return updated
    }

    /// 切换当前绑定的账号摘要，同步更新双重代次并重置内存态。
    private func select(accountDigest: String?) {
        activeRefreshTask?.cancel()
        activeRefreshTask = nil

        generation = UUID()
        clearGeneration &+= 1
        generationGuard.update(generation: generation, clearGeneration: clearGeneration)

        if let accountDigest, OfflineCachePathPolicy.isValidDigest(accountDigest) {
            activeAccountDigest = accountDigest
            isBound = true
        } else {
            activeAccountDigest = nil
            isBound = false
        }

        manifest = .empty
        stats = .empty
        isManifestCorrupted = false
        errorMessage = nil
        isWorking = false
        lastClearedAtInSession = nil

        // 绑定后异步刷新一次真实磁盘统计，让页面进入前或刚进入即可看到最新状态。
        if isBound {
            let task = Task { [weak self] in
                guard let self else { return }
                await self.refresh()
            }
            activeRefreshTask = task
        }
    }

    private func applyScanResult(_ result: OfflineDiskScanResult) {
        manifest = result.manifest
        stats = result.stats
        isManifestCorrupted = result.isManifestCorrupted
    }

    /// 核对指定 UserDefaults 身份条目的 token 摘要、命名空间前缀及 64 位十六进制账号摘要。
    private func verifiedAccountDigest(
        forIdentityKey key: String,
        expectedPrefix: String,
        tokenDigest: String
    ) -> String? {
        guard let data = defaults.data(forKey: key),
              let identity = try? JSONDecoder().decode(Identity.self, from: data),
              identity.tokenDigest == tokenDigest,
              identity.accountKey.hasPrefix(expectedPrefix) else {
            return nil
        }
        let suffix = String(identity.accountKey.dropFirst(expectedPrefix.count))
        guard OfflineCachePathPolicy.isValidDigest(suffix) else {
            return nil
        }
        return suffix
    }
}
