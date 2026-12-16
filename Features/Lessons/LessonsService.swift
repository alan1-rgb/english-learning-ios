import Foundation

/// 所有路径都相对于 Config 的 API origin，版本前缀只添加一次；不使用媒体响应中的任意 URL。
struct LessonsService {
    static let pageLimit = 50
    private let client: APIClient
    private let progressStore: LessonProgressStore
    private let speakingStore: LessonSpeakingStore
    private let readerSession: LessonReaderSession

    private let history: LessonHistoryStore?
    private let historyGeneration: UUID?

    @MainActor
    init(client: APIClient, history: LessonHistoryStore? = nil) {
        self.history = history
        historyGeneration = history?.generation
        self.client = client.scopedToCurrentSession()
        progressStore = LessonProgressStore()
        speakingStore = LessonSpeakingStore()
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

    func lesson(id: String) async throws -> LessonDetail {
        try Self.validateID(id)
        return try await client.send(path: "api/v1/lessons/\(id)")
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
