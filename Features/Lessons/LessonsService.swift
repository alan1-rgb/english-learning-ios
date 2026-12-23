import Foundation

/// 按登录会话生命周期隔离的听写模型缓存（与 `LessonProgressStore` / `LessonSpeakingStore` 同模式）：
/// 1. 使用 `(lessonId, version)` 作为缓存键，让外层值类型路由 `LessonReaderDestination.dictation`
///    只需携带纯值参数（不把引用类型 `DictationModel` 塞进导航状态）；
/// 2. 返回课文再次点击「听写」时仍能自动找回同一篇、同一版本下未提交的听写草稿与结果；
/// 3. 由本次登录的 `LessonsService` 持有，不使用静态全局缓存，退出登录即彻底释放。
@MainActor
final class DictationSessionStore {
    private struct Key: Hashable {
        let lessonId: String
        let version: Int
    }

    private var models: [Key: DictationModel] = [:]

    /// 为指定课文准备或复用 `DictationModel`，并按入口语义对齐初始句子索引。
    /// - Parameters:
    ///   - lesson: 当前已加载的课文详情。
    ///   - explicitSentenceIndex: 从单句练习面板进入时传入的明确句号；顶栏进入时为 `nil`。
    ///   - currentSentenceIndex: 阅读页当前正在听/读的句号。
    ///   - service: 绑定本次登录会话的听写服务。
    func prepare(
        lesson: LessonDetail,
        explicitSentenceIndex: Int?,
        currentSentenceIndex: Int,
        service: DictationService
    ) -> DictationModel {
        let key = Key(lessonId: lesson.id, version: lesson.version)
        let model: DictationModel
        if let existing = models[key] {
            model = existing
        } else {
            let created = DictationModel(lesson: lesson, service: service)
            models[key] = created
            model = created
        }

        // 与原 openDictation 保持完全一致的草稿保护逻辑：
        // - 单句练习显式指定句号时，若与当前句不同才切句（同句保留草稿，待提交时由 model.canSelect 拦截）；
        // - 顶栏打开时仅在当前尚无草稿且无结果且允许切句时对齐到课文当前句。
        if let index = explicitSentenceIndex {
            if index != model.sentenceIndex {
                model.selectSentence(index)
            }
        } else if model.answer.isEmpty && model.result == nil && model.canSelect {
            model.selectSentence(currentSentenceIndex)
        }
        return model
    }

    /// 按 `(lessonId, version)` 读取已缓存的 `DictationModel`；若未命中则返回 `nil`。
    func cachedModel(lessonId: String, version: Int) -> DictationModel? {
        models[Key(lessonId: lessonId, version: version)]
    }
}

/// 主动打开课文正文时的读取结果，区分在线最新响应与断网回落缓存。
struct LessonOpenResult {
    let lesson: LessonDetail
    /// 是否由断网回落读取本机离线缓存产生；联网成功时始终为 `false`。
    let isOfflineFallback: Bool
}

/// 媒体元数据解析结果（用于将“确认媒体身份”与“准备/下载音频文件”解耦，支持下载失败重试时复用已识别的 mediaId）。
enum LessonMediaMetadataResolution {
    /// 服务端明确返回 204 / null，确认无原音频。
    case none
    /// 联网确认的在线媒体元数据（附带请求前捕获的双代次写穿令牌）。
    case online(media: LessonMedia, writeToken: OfflineCacheWriteToken?)
    /// 断网（仅网络传输错误）回落命中的本机离线音频与元数据（已完成 `.borrowedCached` + 播放期 pin 封装）。
    case offline(media: LessonMedia, file: LessonAudioPreparedFile)
}

/// 课文音频解析结果（供正文主播放器、听写播放器与跟读原句播放器三处共用）。
enum LessonMediaResolution {
    /// 服务端明确返回 204 / null，表示本课没有原音频。
    case none
    /// 已准备好可供播放器装载的本地音频文件（携带所有权与播放期 pin 租约）。
    case ready(media: LessonMedia, file: LessonAudioPreparedFile, isOfflineFallback: Bool)
}

/// 所有路径都相对于 Config 的 API origin，版本前缀只添加一次；不使用媒体响应中的任意 URL。
struct LessonsService {
    static let pageLimit = 50
    private let client: APIClient
    private let progressStore: LessonProgressStore
    private let speakingStore: LessonSpeakingStore
    private let dictationStore: DictationSessionStore
    private let readerSession: LessonReaderSession

    private let history: LessonHistoryStore?
    private let historyGeneration: UUID?
    /// 账号级离线缓存仓库（O2 仅对主动打开过的课文正文与音频执行写穿及断网回落）。
    private let offlineCache: OfflineCacheStore?
    /// 课文音频缓存收敛适配器：收敛 PR #76 `Library/Caches/LessonAudio` 与 O1 `Application Support/OfflineCache`。
    private let offlineAudioCache: OfflineAudioCacheAdapter?

    @MainActor
    init(client: APIClient, history: LessonHistoryStore? = nil, offlineCache: OfflineCacheStore? = nil) {
        self.history = history
        historyGeneration = history?.generation
        self.offlineCache = offlineCache
        self.offlineAudioCache = offlineCache.map { OfflineAudioCacheAdapter(store: $0) }
        self.client = client.scopedToCurrentSession()
        progressStore = LessonProgressStore()
        speakingStore = LessonSpeakingStore()
        dictationStore = DictationSessionStore()
        readerSession = LessonReaderSession()
    }

    /// 多个导航入口可以保留页面，但同一时刻只允许一个阅读模型播放和提交进度。
    @MainActor
    func activateReader(_ model: LessonModel) {
        readerSession.activate(model)
    }

    /// 同一登录里的页面实例共享每篇课文的保存队列，防止退出页的慢请求覆盖重新进入后的新进度。
    @MainActor
    func progressSaver(lessonId: String) -> LessonProgressSaver {
        progressStore.saver(lessonId: lessonId) { [client] progress in
            // 只捕获客户端，不捕获 service/store，避免 store → saver → store 的强引用环。
            try Self.validateID(lessonId)
            try await client.sendIgnoringResponse(
                path: "api/v1/me/lessons/\(lessonId)/progress", method: .put, body: progress
            )
        }
    }

    /// 与课文共用绑定本次登录的客户端，换账号后旧朗读不能借用新 token。
    var ttsService: TTSService { TTSService(client: client) }

    /// AI 例句沿用课文客户端，保证旧页面不能在换账号后借用新 token 生成例句。
    var examplesService: ExamplesService { ExamplesService(client: client) }

    /// 听写子服务复用课文的鉴权和会话代次，不需要页面重新组装网络客户端。
    var dictationService: DictationService { DictationService(client: client) }

    /// 课文查词直接复用词典服务，保留鉴权、词形还原以及切换账号后的请求隔离。
    var dictionaryService: DictionaryService { DictionaryService(client: client) }

    // 从阅读偏好进入设置时复用同一个客户端，确保请求仍属于打开课文时的账号。
    var settingsService: SettingsService { SettingsService(client: client) }

    /// 关联语法详情沿用课文绑定的登录会话，旧课文页不能借用新账号的 token。
    var grammarService: GrammarService { GrammarService(client: client) }

    /// 内嵌讲解通过同一客户端消费后端 SSE，不在设备端配置 AI 提供商。
    var explanationService: LessonExplanationService { LessonExplanationService(client: client) }

    /// 跟读上传也绑定本次登录，防止退出账号后旧草稿使用另一个账号的 token。
    @MainActor
    var speakingService: LessonSpeakingService { LessonSpeakingService(client: client) }

    /// 同一登录会话内重进课文复用草稿，上传失败后返回目录再回来仍可继续重试。
    @MainActor
    func speakingModel(lessonId: String) -> LessonSpeakingModel {
        speakingStore.model(lessonId: lessonId, service: speakingService)
    }

    /// 同一登录会话内按 `(lessonId, version)` 准备或复用听写模型，供值类型路由推入 `DictationView` 时复用草稿。
    @MainActor
    func prepareDictationModel(
        lesson: LessonDetail,
        explicitSentenceIndex: Int?,
        currentSentenceIndex: Int
    ) -> DictationModel {
        dictationStore.prepare(
            lesson: lesson,
            explicitSentenceIndex: explicitSentenceIndex,
            currentSentenceIndex: currentSentenceIndex,
            service: dictationService
        )
    }

    /// 读取已缓存的听写模型；配合 `LessonReaderDestination.dictation` 实现纯值路由与零闪烁呈现。
    @MainActor
    func dictationModel(lessonId: String, version: Int) -> DictationModel? {
        dictationStore.cachedModel(lessonId: lessonId, version: version)
    }

    /// 只消费正文 GET 已返回的快照；此方法没有网络请求，也不会调用进度保存接口。
    @MainActor
    func recordOpened(_ lesson: LessonDetail) {
        guard let historyGeneration = historyGeneration else { return }
        history?.record(lesson, generation: historyGeneration)
    }

    func courses(afterId: String?) async throws -> ContentPage<LessonCourse> {
        try await client.send(path: "api/v1/courses", queryItems: pageQuery(afterId: afterId))
    }

    func lessons(courseId: String, afterId: String?) async throws -> ContentPage<LessonSummary> {
        try Self.validateID(courseId)
        return try await client.send(
            path: "api/v1/courses/\(courseId)/lessons", queryItems: pageQuery(afterId: afterId)
        )
    }

    /// 只读拉取单篇课文详情（不触发离线写穿与断网回落）。
    /// 首页“继续学习”预览（`HomeLessonModel`）必须调用此只读接口，绝不把首页预览当成“主动打开过”而写入离线缓存。
    func lesson(id: String) async throws -> LessonDetail {
        try Self.validateID(id)
        return try await client.send(path: "api/v1/lessons/\(id)")
    }

    /// 主动打开课文阅读页时使用（O2 写穿 + 断网回落）：
    /// 1. 发起请求前先同步捕获 `(generation, clearGeneration)` 快照令牌，防止清空缓存或切换账号后的在途写回；
    /// 2. 联网成功时立即把课文正文写穿到 `OfflineCacheStore`（只缓存主动打开过的课文）；
    /// 3. 仅当遭遇网络传输错误时回落读取本账号已缓存正文（401/403/404 等 HTTP 错误与业务/解码错误绝不回落）；
    /// 4. 若本地缓存文件损坏或课文 ID 不匹配，自动自愈清理坏记录并继续抛出原网络错误。
    @MainActor
    func openLesson(id: String) async throws -> LessonOpenResult {
        try Self.validateID(id)
        let writeToken = offlineCache?.captureWriteToken()
        do {
            let loaded: LessonDetail = try await client.send(path: "api/v1/lessons/\(id)")
            try Task.checkCancellation()
            guard loaded.id == id else {
                throw APIError.invalidResponse
            }
            if let offlineCache, let token = writeToken {
                // 写穿容错：若期间发生清空（clearGeneration 变更）或切账号（generation 变更）或磁盘故障，
                // 静默跳过写入，绝不影响本次已获取的正文展示。
                _ = try? await offlineCache.saveLesson(
                    loaded,
                    lessonId: id,
                    title: loaded.title,
                    contentVersion: loaded.version,
                    generation: token.generation,
                    clearGeneration: token.clearGeneration
                )
            }
            return LessonOpenResult(lesson: loaded, isOfflineFallback: false)
        } catch {
            // 严格遵守断网回落策略：只放行网络传输错误；401/403/404/5xx/业务/解码/取消绝不回落。
            guard OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: error),
                  let offlineCache,
                  let token = writeToken,
                  offlineCache.isBound,
                  offlineCache.generation == token.generation else {
                throw error
            }
            if let cached = await offlineCache.loadLesson(
                LessonDetail.self,
                lessonId: id,
                generation: token.generation
            ) {
                if cached.id == id {
                    return LessonOpenResult(lesson: cached, isOfflineFallback: true)
                }
                // 缓存正文与目标 lessonId 不符视为损坏记录，立即自愈清理。
                await offlineCache.invalidateEntry(
                    forKey: OfflineCacheStore.lessonTextKey(lessonId: id),
                    generation: token.generation
                )
            }
            throw error
        }
    }

    /// 仅解析课文媒体元数据（在线查询 `/lessons/{id}/media`，仅在网络传输错误时回落本地离线音频）。
    /// 将元数据查询与音频下载拆开后，调用方（如跟读原句重试）可以在下载失败时保留已确认的 `media` 身份。
    @MainActor
    func resolveLessonMediaMetadata(
        lessonId: String,
        allowOfflineFallback: Bool = true
    ) async throws -> LessonMediaMetadataResolution {
        try Self.validateID(lessonId)
        let writeToken = offlineAudioCache?.captureWriteToken()
        do {
            let media = try await media(lessonId: lessonId)
            try Task.checkCancellation()
            guard let media else {
                // 服务端明确确认本课无原音频：若代次未变，清理该课可能残留的过期音频缓存。
                if let offlineAudioCache, let token = writeToken {
                    await offlineAudioCache.invalidateAudio(
                        lessonId: lessonId,
                        generation: token.generation,
                        clearGeneration: token.clearGeneration
                    )
                }
                return .none
            }
            guard media.lessonId == lessonId else {
                throw APIError.invalidResponse
            }
            return .online(media: media, writeToken: writeToken)
        } catch {
            // 仅传输层网络错误且允许回落时读取本地离线音频；401/403/404/5xx 等绝不回落。
            guard allowOfflineFallback,
                  OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: error),
                  let offlineAudioCache,
                  let token = writeToken,
                  let offline = await offlineAudioCache.offlineMedia(
                    for: lessonId,
                    generation: token.generation
                  ) else {
                throw error
            }
            let lease = offlineAudioCache.acquirePlaybackPin(lessonId: lessonId)
            let file = LessonAudioPreparedFile(
                url: offline.fileURL,
                ownership: .borrowedCached,
                onRelease: { lease.release() }
            )
            return .offline(media: offline.media, file: file)
        }
    }

    /// 统一解析课文原音频（供课文阅读页、逐句听写页与半屏跟读原句三处共用）：
    /// - 联网查询 `/media` 成功返回 `nil`（204/null）时确认无音频，并清理该课可能残留的旧音频缓存；
    /// - 联网返回 `media` 时优先命中 O1 缓存（含旧 `Library/Caches/LessonAudio` 自动迁移），未命中则下载并写穿 O1；
    /// - 仅当查询 `/media` 遇到网络传输错误时回落读取本账号已缓存音频（401/403/404 等绝不回落）；
    /// - 命中缓存或写穿成功的文件一律以 `.borrowedCached` + 播放期 pin 租约交付播放器，防止 `reset()` 误删或 LRU 误淘汰。
    @MainActor
    func resolveLessonMedia(
        lessonId: String,
        lessonTitle: String? = nil,
        contentVersion: Int? = nil,
        bypassCache: Bool = false
    ) async throws -> LessonMediaResolution {
        let metadata = try await resolveLessonMediaMetadata(
            lessonId: lessonId,
            allowOfflineFallback: !bypassCache
        )
        switch metadata {
        case .none:
            return .none
        case .offline(let media, let file):
            return .ready(media: media, file: file, isOfflineFallback: true)
        case .online(let media, let writeToken):
            let prepared = try await prepareLessonAudio(
                for: media,
                lessonId: lessonId,
                lessonTitle: lessonTitle,
                contentVersion: contentVersion,
                bypassCache: bypassCache,
                capturedToken: writeToken
            )
            return .ready(media: media, file: prepared, isOfflineFallback: false)
        }
    }

    /// 已知 `LessonMedia` 元数据时，优先命中本机离线音频缓存（零下载流量），否则下载并按双代次门禁写穿。
    /// 跟读原句重试下载时复用已有 `media` 直接调用此方法，避免重复请求 `/lessons/{id}/media`。
    @MainActor
    func prepareLessonAudio(
        for media: LessonMedia,
        lessonId: String,
        lessonTitle: String? = nil,
        contentVersion: Int? = nil,
        bypassCache: Bool = false,
        capturedToken: OfflineCacheWriteToken? = nil
    ) async throws -> LessonAudioPreparedFile {
        try Self.validateID(lessonId)
        try Self.validateID(media.id)
        let writeToken = capturedToken ?? offlineAudioCache?.captureWriteToken()

        // 第一步：非自愈重下模式下，先尝试命中 O1 音频缓存（含 PR #76 旧目录单向迁移）。
        if !bypassCache,
           let offlineAudioCache,
           let token = writeToken,
           let match = await offlineAudioCache.cachedAudio(
            lessonId: lessonId,
            mediaId: media.id,
            expectedSize: media.sizeBytes,
            contentType: media.contentType,
            title: lessonTitle ?? media.originalName,
            contentVersion: contentVersion,
            generation: token.generation
           ) {
            let lease = offlineAudioCache.acquirePlaybackPin(lessonId: lessonId)
            return LessonAudioPreparedFile(
                url: match.fileURL,
                ownership: .borrowedCached,
                onRelease: { lease.release() }
            )
        }

        // 第二步：未命中或坏文件自愈重下 → 通过既有鉴权下载入口拉取到临时文件。
        try Task.checkCancellation()
        let tempURL = try await downloadMedia(id: media.id)
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: tempURL)
            throw CancellationError()
        }

        // 第三步：若账号已绑定且存在有效写穿令牌，尝试原子写穿到 O1 受控目录。
        if let offlineAudioCache, let token = writeToken {
            if let cachedURL = await offlineAudioCache.storeAudio(
                from: tempURL,
                lessonId: lessonId,
                mediaId: media.id,
                expectedSize: media.sizeBytes,
                contentType: media.contentType,
                title: lessonTitle ?? media.originalName,
                contentVersion: contentVersion,
                token: token
            ) {
                // 写穿成功后立即删除下载临时文件，避免临时目录堆积；播放器只读借用 O1 缓存文件并持有播放期 pin。
                try? FileManager.default.removeItem(at: tempURL)
                let lease = offlineAudioCache.acquirePlaybackPin(lessonId: lessonId)
                return LessonAudioPreparedFile(
                    url: cachedURL,
                    ownership: .borrowedCached,
                    onRelease: { lease.release() }
                )
            }
        }

        // 若未绑定离线空间，或在途期间触发了清空当前账号（clearGeneration 拦截写穿），
        // 退回 `.ownedTemporary` 临时文件交给本次播放使用，播完/离页由播放器自动删除，绝不写回已清空的缓存。
        return LessonAudioPreparedFile(url: tempURL, ownership: .ownedTemporary)
    }

    /// 坏音频文件自愈清理入口：供三处播放器调用方在 `.borrowedCached` 解码失败时立即清理损坏文件。
    @MainActor
    func invalidateCachedLessonAudio(lessonId: String, mediaId: String? = nil) async {
        await offlineAudioCache?.invalidateAudio(lessonId: lessonId, mediaId: mediaId)
    }

    /// 这里只读取关联列表，返回的摘要可直接复用语法列表的标题、类别和详情 ID。
    /// 关联的增删由 Web 管理；iOS 不暴露对应的 PUT 或 DELETE 方法。
    func grammarPoints(lessonId: String) async throws -> [GrammarPointSummary] {
        try Self.validateID(lessonId)
        return try await client.send(path: "api/v1/lessons/\(lessonId)/grammar-points")
    }

    func media(lessonId: String) async throws -> LessonMedia? {
        try Self.validateID(lessonId)
        return try await client.sendOptional(path: "api/v1/lessons/\(lessonId)/media")
    }

    func downloadMedia(id: String) async throws -> URL {
        try Self.validateID(id)
        return try await client.download(path: "api/v1/media/\(id)/content")
    }

    func saveProgress(lessonId: String, progress: LessonProgress) async throws {
        try Self.validateID(lessonId)
        try await client.sendIgnoringResponse(
            path: "api/v1/me/lessons/\(lessonId)/progress", method: .put, body: progress
        )
    }

    private func pageQuery(afterId: String?) throws -> [URLQueryItem] {
        var query = [URLQueryItem(name: "limit", value: String(Self.pageLimit))]
        if let afterId = afterId {
            try Self.validateID(afterId)
            query.append(URLQueryItem(name: "afterId", value: afterId))
        }
        return query
    }

    private static func validateID(_ id: String) throws {
        // 路径和游标仅接受正十进制 long；防止意外路径片段，也不把超大数交给服务器解析。
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int64(id), value > 0 else {
            throw APIError.invalidRequest("课程、课文或媒体 ID 无效。")
        }
    }
}
