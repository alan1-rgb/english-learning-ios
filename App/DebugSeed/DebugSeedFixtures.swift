#if DEBUG
import Foundation

/// 单条离线模拟响应的定义：支持普通 JSON、二进制音频、204 空响应以及保持打开的 SSE 长连接。
struct DebugSeedStubResponse {
    var statusCode: Int = 200
    var headers: [String: String] = ["Content-Type": "application/json; charset=utf-8"]
    var chunks: [Data] = []
    /// 为 true 时不主动结束连接（用于聊天页的 SSE 事件订阅，避免页面进入断线重连循环）。
    var keepsConnectionOpen: Bool = false

    static func json(_ text: String, statusCode: Int = 200) -> DebugSeedStubResponse {
        DebugSeedStubResponse(
            statusCode: statusCode,
            headers: ["Content-Type": "application/json; charset=utf-8"],
            chunks: [Data(text.utf8)]
        )
    }

    static func noContent() -> DebugSeedStubResponse {
        DebugSeedStubResponse(statusCode: 204, headers: [:], chunks: [])
    }

    static func audioWAV(_ data: Data) -> DebugSeedStubResponse {
        DebugSeedStubResponse(
            statusCode: 200,
            headers: [
                "Content-Type": "audio/wav",
                "Content-Length": String(data.count)
            ],
            chunks: [data]
        )
    }

    static func openSSE(initialEvent: String) -> DebugSeedStubResponse {
        DebugSeedStubResponse(
            statusCode: 200,
            headers: [
                "Content-Type": "text/event-stream; charset=utf-8",
                "Cache-Control": "no-cache"
            ],
            chunks: [Data(initialEvent.utf8)],
            keepsConnectionOpen: true
        )
    }

    static func notFound(path: String) -> DebugSeedStubResponse {
        json(#"{"code":"NOT_FOUND","message":"未注册的调试种子路径：\#(path)"}"#, statusCode: 404)
    }
}

/// 调试种子数据仓库：提供覆盖全部业务接口的确定性示例数据，以及内存生成的标准静音 WAV。
/// 所有 ID 均严格遵循各业务 Service 的格式校验：
/// - 课程/课文/媒体/单词/词书/语法/练习题：正十进制数字字符串（Int64 > 0）；
/// - 聊天会话/口语任务：路径安全的 ASCII 字母数字短横线 slug。
enum DebugSeedFixtures {
    // MARK: - 固定种子 ID 常量（供路由宿主与单元测试共同引用，防止拼写不一致）

    static let primaryCourseID = "101"
    static let primaryLessonID = "1001"
    static let completedLessonID = "1002"
    static let primaryMediaID = "2001"
    static let primaryWordID = "5001"
    static let primaryWordbookID = "301"
    static let primaryGrammarPointID = "401"
    static let primaryConversationID = "conv-coffee-01"
    static let primarySpeakingTaskID = "daily-cafe"

    // MARK: - 强类型种子模型（用于本机历史预填与详情页直达构造）

    /// 主课程快照：供「课程目录」直达路由使用，与 `GET api/v1/courses` 首条保持完全一致。
    static let primaryCourse = LessonCourse(
        id: primaryCourseID,
        title: "职场沟通与日常表达",
        description: "围绕晨会同步、项目协作与客户跟进的实用英语短文，每课配有双语对照与标准朗读。",
        lessonCount: 4,
        completedCount: 1
    )

    /// 正在学习中的课文快照（写入本机历史后，首页与「我的课程」的「继续学习」卡会直接显示它）。
    static let learningLessonDetail = LessonDetail(
        id: primaryLessonID,
        courseId: primaryCourseID,
        title: "Morning Standup Updates",
        version: 1,
        sentences: [
            LessonSentence(
                text: "Good morning everyone, let us take five minutes to align on today's priorities.",
                translation: "大家早上好，我们花五分钟对齐一下今天的重点事项。",
                startMs: 0,
                endMs: 4_500
            ),
            LessonSentence(
                text: "I wrapped up the onboarding checklist yesterday and shared the notes in our channel.",
                translation: "我昨天完成了入职清单，并把整理好的说明发到了群里。",
                startMs: 4_500,
                endMs: 9_200
            ),
            LessonSentence(
                text: "Today I will focus on refining the release schedule before our afternoon review.",
                translation: "今天下午评审前，我会重点完善发布排期。",
                startMs: 9_200,
                endMs: 14_000
            ),
            LessonSentence(
                text: "Please flag any blockers early so we can solve them together without delay.",
                translation: "如果遇到任何阻塞请尽早提出来，方便我们及时一起解决。",
                startMs: 14_000,
                endMs: 18_500
            )
        ],
        progress: LessonProgress(contentVersion: 1, sentenceIndex: 1, positionMs: 5_200, completed: false)
    )

    /// 已完成的课文快照（让「学习历史」同时呈现「学习中」与「已完成」两种真实状态）。
    static let completedLessonDetail = LessonDetail(
        id: completedLessonID,
        courseId: primaryCourseID,
        title: "Ordering at a Neighborhood Cafe",
        version: 1,
        sentences: [
            LessonSentence(
                text: "Could I get a medium oat milk latte with less ice, please?",
                translation: "请给我一杯中杯少冰燕麦拿铁。",
                startMs: 0,
                endMs: 4_000
            ),
            LessonSentence(
                text: "Would you like that for here or to go today?",
                translation: "请问您今天堂食还是外带？",
                startMs: 4_000,
                endMs: 8_000
            )
        ],
        progress: LessonProgress(contentVersion: 1, sentenceIndex: 1, positionMs: 8_000, completed: true)
    )

    /// 主词书快照：供「词书内单词」直达路由使用，与 `GET api/v1/books` 首条保持一致。
    static let primaryWordbook = Wordbook(
        id: primaryWordbookID,
        bookKey: "cet6-core",
        name: "大学英语六级核心词",
        type: "public",
        source: "ECDICT",
        sourceVersion: "2026.1",
        tags: "cet6 ky",
        wordCount: 2_480,
        enabled: true,
        newWordPriority: 1
    )

    /// 主口语任务快照：供「口语任务详情」直达路由使用，与 `GET api/v1/speaking-tasks` 首条保持一致。
    static let primarySpeakingTask = SpeakingTask(
        id: primarySpeakingTaskID,
        version: 2,
        category: "日常生活",
        title: "咖啡馆点单与定制口味",
        scenario: "你在社区咖啡馆点一杯燕麦拿铁，需要说明杯型、甜度和冰量，并询问是否有无麸质点心。",
        goal: "自然礼貌地完成点单、确认定制要求并顺畅结账。",
        patterns: [
            "Could I get a medium oat milk latte with less ice, please?",
            "Do you happen to have any gluten-free pastries today?",
            "I will have it to go, and I can pay by card."
        ]
    )

    // MARK: - 静音 WAV 内存生成器（用于课文音频与单词发音占位，零外部文件依赖）

    /// 生成 20 秒标准 PCM WAV 静音数据（8 kHz、单声道、16-bit）：
    /// 时长 20 秒足以完整覆盖示例课文的 0–18.5 秒时间轴，让阅读器与听写页的播控条均处于可交互就绪态。
    static let silentWAVData: Data = makeSilentWAV(durationSeconds: 20, sampleRate: 8_000)

    private static func makeSilentWAV(durationSeconds: Int, sampleRate: Int) -> Data {
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let bytesPerSample = Int(bitsPerSample / 8)
        let dataByteCount = durationSeconds * sampleRate * Int(channels) * bytesPerSample
        let byteRate = UInt32(sampleRate * Int(channels) * bytesPerSample)
        let blockAlign = UInt16(Int(channels) * bytesPerSample)
        let chunkSize = UInt32(36 + dataByteCount)

        var data = Data()
        data.reserveCapacity(44 + dataByteCount)

        // 依次写入标准 RIFF / WAVE / fmt / data 头部（全部为小端字节序）。
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: "RIFF".utf8)
        appendLE(chunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))             // PCM fmt 块固定长度 16 字节
        appendLE(UInt16(1))              // 音频格式 1 = PCM
        appendLE(channels)
        appendLE(UInt32(sampleRate))
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        data.append(contentsOf: "data".utf8)
        appendLE(UInt32(dataByteCount))
        // 全 0 字节即静音采样。
        data.append(Data(count: dataByteCount))
        return data
    }

    // MARK: - 请求路由分发（全部离线完成）

    /// 根据 URL 路径、HTTP 方法与查询参数返回对应的确定性响应。
    /// 任何未匹配的路径都会明确返回 404 JSON，绝不透传至真实网络。
    static func response(for request: URLRequest) -> DebugSeedStubResponse {
        guard let url = request.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .notFound(path: "<invalid-url>")
        }
        let method = (request.httpMethod ?? "GET").uppercased()
        let path = components.path
        let query = Dictionary(
            (components.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { _, last in last }
        )

        // 1. 认证与设置 / 统计 / TTS / AI 能力
        if method == "GET" && path == "/api/v1/me" {
            return .json(currentUserJSON)
        }
        if method == "GET" && path == "/api/v1/tts/status" {
            return .json(#"{"configured":true}"#)
        }
        if method == "POST" && path == "/api/v1/tts/speech" {
            return .audioWAV(silentWAVData)
        }
        if method == "GET" && path == "/api/v1/statistics/overview" {
            return .json(statisticsOverviewJSON)
        }
        if method == "GET" && path == "/api/v1/statistics/review-forecast" {
            return .json(statisticsForecastJSON)
        }
        if method == "GET" && path == "/api/v1/ai/capabilities" {
            return .json(#"{"configured":true,"examplesAvailable":true,"message":"AI 例句服务已就绪"}"#)
        }
        if method == "POST" && path == "/api/v1/ai/examples" {
            return .json(aiExamplesJSON)
        }

        // 2. 首页与学习队列 / 评分预览
        if method == "GET" && path == "/api/v1/study/queue" {
            return .json(studyQueueJSON)
        }
        if method == "GET" && path == "/api/v1/study/due" {
            return .json(studyDueJSON)
        }
        if method == "GET",
           let wordID = matchSingleSegment(path, prefix: "/api/v1/study/cards/", suffix: "/preview") {
            return .json(studyPreviewJSON(wordID: wordID))
        }

        // 3. 课程 / 课文 / 媒体 / 课文关联语法 / 课文跟读 / 听写
        if method == "GET" && path == "/api/v1/courses" {
            return .json(coursesPageJSON)
        }
        if method == "GET",
           let courseID = matchSingleSegment(path, prefix: "/api/v1/courses/", suffix: "/lessons") {
            return .json(courseLessonsPageJSON(courseID: courseID))
        }
        if method == "GET",
           let lessonID = matchSingleSegment(path, prefix: "/api/v1/lessons/", suffix: "/media") {
            return .json(lessonMediaJSON(lessonID: lessonID))
        }
        if method == "GET",
           matchSingleSegment(path, prefix: "/api/v1/media/", suffix: "/content") != nil {
            return .audioWAV(silentWAVData)
        }
        if method == "GET",
           matchSingleSegment(path, prefix: "/api/v1/lessons/", suffix: "/grammar-points") != nil {
            return .json(grammarPointsListJSON)
        }
        if method == "GET",
           let lessonID = matchSingleSegment(path, prefix: "/api/v1/lessons/", suffix: "/recordings") {
            return .json(lessonRecordingsJSON(lessonID: lessonID))
        }
        if method == "GET" && path == "/api/v1/speaking/capabilities" {
            return .json(speakingCapabilitiesJSON)
        }
        if method == "GET",
           matchSingleSegment(path, prefix: "/api/v1/lessons/", suffix: "/dictation-attempts") != nil {
            return .json(dictationHistoryJSON)
        }
        if method == "GET" && path == "/api/v1/me/listening/summary" {
            return .json(#"{"firstAttempts":18,"firstCorrect":15,"retries":4}"#)
        }
        if method == "GET",
           let lessonID = matchTailSegment(path, prefix: "/api/v1/lessons/") {
            return .json(lessonDetailJSON(lessonID: lessonID))
        }

        // 4. 词典 / 标签 / 浏览 / 词详情 / 真人发音 / 生词本 / 词书
        if method == "GET" && path == "/api/v1/words" {
            return .json(dictionarySearchJSON(query: query["q"] ?? query["query"] ?? ""))
        }
        if method == "GET" && path == "/api/v1/word-tags" {
            return .json(dictionaryTagsJSON)
        }
        if method == "GET" && path == "/api/v1/words/browse" {
            return .json(dictionaryBrowsePageJSON)
        }
        if method == "GET",
           matchSingleSegment(path, prefix: "/api/v1/words/", suffix: "/pronunciation") != nil {
            return .audioWAV(silentWAVData)
        }
        if method == "GET",
           let wordID = matchTailSegment(path, prefix: "/api/v1/words/") {
            return .json(dictionaryWordJSON(wordID: wordID))
        }
        if method == "GET" && path == "/api/v1/me/words" {
            return .json(notebookPageJSON(filter: query["filter"] ?? "favorite"))
        }
        if method == "GET" && path == "/api/v1/me/words/counts" {
            // 与下方 notebookPageJSON(filter: "favorite") 扩充后的 8 条高频生词保持严格一致。
            return .json(#"{"favorite":8,"mistaken":2,"paused":0,"mastered":2}"#)
        }
        if method == "GET" && path == "/api/v1/books" {
            return .json(wordbooksJSON)
        }
        if method == "GET",
           matchSingleSegment(path, prefix: "/api/v1/books/", suffix: "/words") != nil {
            return .json(wordbookWordsPageJSON)
        }

        // 5. AI 聊天列表 / 能力 / 场景 / 会话详情 / SSE 长连接保活
        if method == "GET" && path == "/api/v1/ai/conversations" {
            return .json(chatConversationsJSON)
        }
        if method == "GET" && path == "/api/v1/ai/conversations/capabilities" {
            return .json(#"{"configured":true,"transcriptionAvailable":true,"visionAvailable":true,"visionPending":false,"contextRounds":12,"maxTextLength":2000}"#)
        }
        if method == "GET" && path == "/api/v1/ai/conversations/scenarios" {
            return .json(chatScenariosJSON)
        }
        if method == "GET",
           let conversationID = matchTailSegment(path, prefix: "/api/v1/ai/conversations/") {
            return .json(chatConversationDetailJSON(conversationID: conversationID))
        }
        if method == "GET",
           matchSingleSegment(path, prefix: "/api/v1/conversations/", suffix: "/events") != nil {
            // 发送标准 ready 事件并保持连接打开，让 ChatConversationSync 进入已连接态且无断线重连横幅。
            return .openSSE(initialEvent: "event: ready\ndata: {\"seq\":1,\"reset\":true}\n\n")
        }

        // 6. 语法 / 口语任务 / 词汇配对
        if method == "GET" && path == "/api/v1/grammar-points" {
            return .json(grammarPointsListJSON)
        }
        if method == "GET",
           let pointID = matchTailSegment(path, prefix: "/api/v1/grammar-points/") {
            return .json(grammarPointDetailJSON(pointID: pointID))
        }
        if method == "GET" && path == "/api/v1/me/grammar/summary" {
            return .json(grammarSummaryJSON)
        }
        if method == "GET" && path == "/api/v1/speaking-tasks" {
            return .json(speakingTasksJSON)
        }
        if method == "GET" && path == "/api/v1/me/speaking-task-completions" {
            return .json(speakingTaskCompletionsJSON)
        }
        if method == "GET" && path == "/api/v1/matching/round" {
            let count = Int(query["count"] ?? "") ?? 10
            return .json(matchingRoundJSON(requestedCount: count))
        }

        // 7. 写请求容错兜底（如离开课文时自动 PUT 进度），保证界面不弹报错。
        if method == "PUT" || method == "PATCH" || method == "DELETE" {
            return .noContent()
        }

        return .notFound(path: path)
    }

    // MARK: - 简单路径匹配辅助函数

    /// 提取 `/prefix/<segment>/suffix` 中间不含斜杠的单段标识。
    private static func matchSingleSegment(_ path: String, prefix: String, suffix: String) -> String? {
        guard path.hasPrefix(prefix), path.hasSuffix(suffix) else { return nil }
        let start = path.index(path.startIndex, offsetBy: prefix.count)
        let end = path.index(path.endIndex, offsetBy: -suffix.count)
        guard start < end else { return nil }
        let segment = String(path[start..<end])
        return segment.contains("/") ? nil : segment
    }

    /// 提取 `/prefix/<segment>` 末尾不含斜杠的单段标识。
    private static func matchTailSegment(_ path: String, prefix: String) -> String? {
        guard path.hasPrefix(prefix) else { return nil }
        let segment = String(path.dropFirst(prefix.count))
        guard !segment.isEmpty, !segment.contains("/") else { return nil }
        return segment
    }

    // MARK: - 确定性业务 JSON Fixtures

    private static let currentUserJSON = """
    {
      "id": "9001",
      "username": "demo",
      "timezone": "Asia/Shanghai",
      "dailyNewLimit": 20,
      "settingsVersion": 3,
      "pendingTimezone": null,
      "timezoneEffectiveAt": null
    }
    """

    private static let statisticsOverviewJSON = """
    {
      "localDate": "2026-12-21",
      "timezone": "Asia/Shanghai",
      "newWordsUsed": 12,
      "dailyNewLimit": 20,
      "learnedWords": 428,
      "dueWords": 14,
      "streakDays": 18,
      "flashcardRatings": {
        "Again": 6,
        "Hard": 14,
        "Good": 52,
        "Easy": 21
      },
      "spelling": {
        "total": 36,
        "correct": 31,
        "accuracy": 0.861
      }
    }
    """

    private static let statisticsForecastJSON = """
    {
      "localDate": "2026-12-21",
      "timezone": "Asia/Shanghai",
      "overdueWords": 4,
      "days": [
        {"localDate": "2026-12-21", "dueWords": 14},
        {"localDate": "2026-12-22", "dueWords": 19},
        {"localDate": "2026-12-23", "dueWords": 11},
        {"localDate": "2026-12-24", "dueWords": 16},
        {"localDate": "2026-12-25", "dueWords": 9},
        {"localDate": "2026-12-26", "dueWords": 13},
        {"localDate": "2026-12-27", "dueWords": 8}
      ]
    }
    """

    private static let studyQueueJSON = """
    {
      "items": [
        {
          "wordId": "5001",
          "word": "resilient",
          "translation": "adj. 有韧性的；能迅速恢复的",
          "version": 4,
          "dueAt": "2026-12-21T08:00:00Z",
          "state": "Review"
        },
        {
          "wordId": "5002",
          "word": "concise",
          "translation": "adj. 简明的；简洁的",
          "version": 2,
          "dueAt": "2026-12-21T09:00:00Z",
          "state": "Review"
        },
        {
          "wordId": "5003",
          "word": "pragmatic",
          "translation": "adj. 务实的；实用主义的",
          "version": 1,
          "dueAt": null,
          "state": "New"
        },
        {
          "wordId": "5004",
          "word": "coherent",
          "translation": "adj. 连贯的；条理清晰的",
          "version": 3,
          "dueAt": "2026-12-21T10:30:00Z",
          "state": "Review"
        }
      ],
      "localDate": "2026-12-21",
      "timezone": "Asia/Shanghai",
      "newWordsUsed": 12,
      "dailyNewLimit": 20,
      "schedulingEnabled": true
    }
    """

    private static let studyDueJSON = """
    {
      "items": [
        {
          "wordId": "5001",
          "word": "resilient",
          "translation": "adj. 有韧性的；能迅速恢复的",
          "version": 4,
          "dueAt": "2026-12-21T08:00:00Z",
          "state": "Review"
        },
        {
          "wordId": "5002",
          "word": "concise",
          "translation": "adj. 简明的；简洁的",
          "version": 2,
          "dueAt": "2026-12-21T09:00:00Z",
          "state": "Review"
        },
        {
          "wordId": "5004",
          "word": "coherent",
          "translation": "adj. 连贯的；条理清晰的",
          "version": 3,
          "dueAt": "2026-12-21T10:30:00Z",
          "state": "Review"
        }
      ],
      "localDate": "2026-12-21",
      "timezone": "Asia/Shanghai",
      "newWordsUsed": 12,
      "dailyNewLimit": 20,
      "schedulingEnabled": true
    }
    """

    private static func studyPreviewJSON(wordID: String) -> String {
        """
        {
          "wordId": "\(wordID)",
          "version": 4,
          "ratings": {
            "AGAIN": {"due": "2026-12-21T09:42:00Z", "lastReview": "2026-12-21T09:41:00Z"},
            "HARD":  {"due": "2026-12-21T09:51:00Z", "lastReview": "2026-12-21T09:41:00Z"},
            "GOOD":  {"due": "2026-12-25T09:41:00Z", "lastReview": "2026-12-21T09:41:00Z"},
            "EASY":  {"due": "2026-12-28T09:41:00Z", "lastReview": "2026-12-21T09:41:00Z"}
          }
        }
        """
    }

    private static let coursesPageJSON = """
    {
      "items": [
        {
          "id": "101",
          "title": "职场沟通与日常表达",
          "description": "围绕晨会同步、项目协作与客户跟进的实用英语短文，每课配有双语对照与标准朗读。",
          "lessonCount": 4,
          "completedCount": 1
        },
        {
          "id": "102",
          "title": "新闻精读与科技观察",
          "description": "精选清晰自然的现代科技与生活方式短文，训练长难句断句与语境猜词。",
          "lessonCount": 6,
          "completedCount": 2
        },
        {
          "id": "103",
          "title": "海外出行高频对话",
          "description": "覆盖机场值机、酒店入住、餐厅点单与城市交通的真实对话场景。",
          "lessonCount": 5,
          "completedCount": 5
        }
      ],
      "nextAfterId": null
    }
    """

    private static func courseLessonsPageJSON(courseID: String) -> String {
        """
        {
          "items": [
            {
              "id": "1001",
              "courseId": "\(courseID)",
              "title": "Morning Standup Updates",
              "currentVersion": 1,
              "updatedAt": "2026-12-20T10:15:00Z",
              "completed": false
            },
            {
              "id": "1002",
              "courseId": "\(courseID)",
              "title": "Ordering at a Neighborhood Cafe",
              "currentVersion": 1,
              "updatedAt": "2026-12-19T14:30:00Z",
              "completed": true
            },
            {
              "id": "1003",
              "courseId": "\(courseID)",
              "title": "Following Up After a Client Call",
              "currentVersion": 1,
              "updatedAt": "2026-12-18T08:45:00Z",
              "completed": false
            },
            {
              "id": "1004",
              "courseId": "\(courseID)",
              "title": "Sharing Feedback Constructively",
              "currentVersion": 1,
              "updatedAt": "2026-12-17T16:20:00Z",
              "completed": false
            }
          ],
          "nextAfterId": null
        }
        """
    }

    private static func lessonDetailJSON(lessonID: String) -> String {
        if lessonID == completedLessonID {
            return """
            {
              "id": "1002",
              "courseId": "101",
              "title": "Ordering at a Neighborhood Cafe",
              "version": 1,
              "sentences": [
                {
                  "text": "Could I get a medium oat milk latte with less ice, please?",
                  "translation": "请给我一杯中杯少冰燕麦拿铁。",
                  "startMs": 0,
                  "endMs": 4000
                },
                {
                  "text": "Would you like that for here or to go today?",
                  "translation": "请问您今天堂食还是外带？",
                  "startMs": 4000,
                  "endMs": 8000
                }
              ],
              "progress": {
                "contentVersion": 1,
                "sentenceIndex": 1,
                "positionMs": 8000,
                "completed": true
              }
            }
            """
        }
        return """
        {
          "id": "\(lessonID)",
          "courseId": "101",
          "title": "Morning Standup Updates",
          "version": 1,
          "sentences": [
            {
              "text": "Good morning everyone, let us take five minutes to align on today's priorities.",
              "translation": "大家早上好，我们花五分钟对齐一下今天的重点事项。",
              "startMs": 0,
              "endMs": 4500
            },
            {
              "text": "I wrapped up the onboarding checklist yesterday and shared the notes in our channel.",
              "translation": "我昨天完成了入职清单，并把整理好的说明发到了群里。",
              "startMs": 4500,
              "endMs": 9200
            },
            {
              "text": "Today I will focus on refining the release schedule before our afternoon review.",
              "translation": "今天下午评审前，我会重点完善发布排期。",
              "startMs": 9200,
              "endMs": 14000
            },
            {
              "text": "Please flag any blockers early so we can solve them together without delay.",
              "translation": "如果遇到任何阻塞请尽早提出来，方便我们及时一起解决。",
              "startMs": 14000,
              "endMs": 18500
            }
          ],
          "progress": {
            "contentVersion": 1,
            "sentenceIndex": 1,
            "positionMs": 5200,
            "completed": false
          }
        }
        """
    }

    private static func lessonMediaJSON(lessonID: String) -> String {
        """
        {
          "id": "\(primaryMediaID)",
          "lessonId": "\(lessonID)",
          "originalName": "lesson-\(lessonID).wav",
          "contentType": "audio/wav"
        }
        """
    }

    private static let speakingCapabilitiesJSON = """
    {
      "transcriptionAvailable": true,
      "maxRecordingBytes": 10485760,
      "maxDurationMs": 120000,
      "scoringMethod": "transcript_similarity",
      "scoreNotice": "参考分为基于转写文本的相似度估算，仅供跟读练习参考。"
    }
    """

    private static func lessonRecordingsJSON(lessonID: String) -> String {
        """
        [
          {
            "id": "7001",
            "lessonId": "\(lessonID)",
            "contentVersion": 1,
            "sentenceIndex": 0,
            "expectedText": "Good morning everyone, let us take five minutes to align on today's priorities.",
            "mediaUrl": "/api/v1/media/2001/content",
            "contentType": "audio/wav",
            "sizeBytes": 160044,
            "durationMs": 4200,
            "selfRating": 4,
            "transcript": "Good morning everyone, let us take five minutes to align on today's priorities.",
            "score": 94.0,
            "status": "completed",
            "scoringMethod": "transcript_similarity",
            "scoreNotice": "参考分为基于转写文本的相似度估算，仅供跟读练习参考。",
            "createdAt": "2026-12-20T09:10:00Z"
          }
        ]
        """
    }

    private static let dictationHistoryJSON = """
    [
      {
        "id": "8001",
        "contentVersion": 1,
        "sentenceIndex": 0,
        "answer": "Good morning everyone, let us take five minutes to align on today's priorities.",
        "expectedText": "Good morning everyone, let us take five minutes to align on today's priorities.",
        "correct": true,
        "firstAttempt": true,
        "diff": [
          {"type": "MATCH", "expected": "Good morning everyone,", "actual": "Good morning everyone,"}
        ],
        "createdAt": "2026-12-20T09:20:00Z"
      }
    ]
    """

    private static let allDictionaryWordsJSONObjects: [(id: String, word: String, json: String)] = [
        (
            id: "5001",
            word: "resilient",
            json: """
            {
              "id": "5001",
              "word": "resilient",
              "phonetic": "rɪˈzɪliənt",
              "definition": "able to withstand or recover quickly from difficult conditions\\nrecoiling or springing back into shape after bending or stretching",
              "translation": "adj. 有韧性的；能迅速恢复的\\nadj. 有弹性的；可复原的",
              "pos": "adj.",
              "collins": 3,
              "oxford": 1,
              "bnc": 7210,
              "frq": 6540,
              "exchange": "r:more resilient/t:most resilient",
              "tags": "cet6 ielts toefl",
              "source": "ecdict"
            }
            """
        ),
        (
            id: "5002",
            word: "concise",
            json: """
            {
              "id": "5002",
              "word": "concise",
              "phonetic": "kənˈsaɪs",
              "definition": "giving a lot of information clearly and in a few words; brief but comprehensive",
              "translation": "adj. 简明的；简洁的",
              "pos": "adj.",
              "collins": 2,
              "oxford": 1,
              "bnc": 8420,
              "frq": 7910,
              "exchange": "r:more concise/t:most concise",
              "tags": "cet6 ky ielts",
              "source": "ecdict"
            }
            """
        ),
        (
            id: "5003",
            word: "pragmatic",
            json: """
            {
              "id": "5003",
              "word": "pragmatic",
              "phonetic": "præɡˈmætɪk",
              "definition": "dealing with things sensibly and realistically in a way that is based on practical rather than theoretical considerations",
              "translation": "adj. 务实的；实用主义的",
              "pos": "adj.",
              "collins": 3,
              "oxford": 1,
              "bnc": 6980,
              "frq": 6120,
              "exchange": null,
              "tags": "ielts toefl gre",
              "source": "ecdict"
            }
            """
        ),
        (
            id: "5004",
            word: "coherent",
            json: """
            {
              "id": "5004",
              "word": "coherent",
              "phonetic": "koʊˈhɪrənt",
              "definition": "logical and consistent; united as or forming a whole",
              "translation": "adj. 连贯的；条理清晰的",
              "pos": "adj.",
              "collins": 2,
              "oxford": 1,
              "bnc": 6150,
              "frq": 5890,
              "exchange": null,
              "tags": "cet6 toefl ielts",
              "source": "ecdict"
            }
            """
        ),
        (
            id: "5005",
            word: "resilience",
            json: """
            {
              "id": "5005",
              "word": "resilience",
              "phonetic": "rɪˈzɪliəns",
              "definition": "the capacity to withstand or to recover quickly from difficulties; toughness",
              "translation": "n. 韧性；恢复力；适应力",
              "pos": "n.",
              "collins": 3,
              "oxford": 1,
              "bnc": 7540,
              "frq": 6880,
              "exchange": "s:resiliences",
              "tags": "ielts toefl",
              "source": "ecdict"
            }
            """
        ),
        (
            id: "5006",
            word: "align",
            json: """
            {
              "id": "5006",
              "word": "align",
              "phonetic": "əˈlaɪn",
              "definition": "place or arrange things in a straight line; bring into agreement or coordination",
              "translation": "v. 对齐；使一致；协调",
              "pos": "v.",
              "collins": 3,
              "oxford": 1,
              "bnc": 5410,
              "frq": 4870,
              "exchange": "p:aligned/d:aligned/i:aligning/3:aligns",
              "tags": "cet4 cet6 toefl",
              "source": "ecdict"
            }
            """
        ),
        (
            id: "5007",
            word: "resolve",
            json: """
            {
              "id": "5007",
              "word": "resolve",
              "phonetic": "rɪˈzɒlv",
              "definition": "settle or find a solution to a problem or contentious matter; decide firmly on a course of action",
              "translation": "v. 解决；决定；消除\\nn. 决心；坚定的信念",
              "pos": "v.",
              "collins": 4,
              "oxford": 1,
              "bnc": 2180,
              "frq": 2340,
              "exchange": "p:resolved/d:resolved/i:resolving/3:resolves",
              "tags": "cet4 cet6 ielts toefl",
              "source": "ecdict"
            }
            """
        ),
        (
            id: "5008",
            word: "resource",
            json: """
            {
              "id": "5008",
              "word": "resource",
              "phonetic": "rɪˈsɔːs",
              "definition": "a stock or supply of money, materials, staff, and other assets that can be drawn on to function effectively",
              "translation": "n. 资源；财力；应对办法",
              "pos": "n.",
              "collins": 4,
              "oxford": 1,
              "bnc": 1050,
              "frq": 1120,
              "exchange": "s:resources",
              "tags": "cet4 cet6 ky ielts",
              "source": "ecdict"
            }
            """
        ),
        (
            id: "5009",
            word: "respond",
            json: """
            {
              "id": "5009",
              "word": "respond",
              "phonetic": "rɪˈspɒnd",
              "definition": "say something in reply; do something as a reaction to someone or something",
              "translation": "v. 回应；响应；作出反应",
              "pos": "v.",
              "collins": 4,
              "oxford": 1,
              "bnc": 1340,
              "frq": 1490,
              "exchange": "p:responded/d:responded/i:responding/3:responds",
              "tags": "cet4 cet6 toefl",
              "source": "ecdict"
            }
            """
        ),
        (
            id: "5010",
            word: "clarity",
            json: """
            {
              "id": "5010",
              "word": "clarity",
              "phonetic": "ˈklærəti",
              "definition": "the quality of being coherent, intelligible, and easy to understand",
              "translation": "n. 清晰；明晰；清澈",
              "pos": "n.",
              "collins": 3,
              "oxford": 1,
              "bnc": 4620,
              "frq": 4210,
              "exchange": null,
              "tags": "cet6 ielts toefl",
              "source": "ecdict"
            }
            """
        ),
        (
            id: "5011",
            word: "refine",
            json: """
            {
              "id": "5011",
              "word": "refine",
              "phonetic": "rɪˈfaɪn",
              "definition": "improve an idea, method, or system by making small changes",
              "translation": "v. 完善；精炼；改进",
              "pos": "v.",
              "collins": 3,
              "oxford": 1,
              "bnc": 5190,
              "frq": 4760,
              "exchange": "p:refined/d:refined/i:refining/3:refines",
              "tags": "cet6 ky ielts",
              "source": "ecdict"
            }
            """
        )
    ]

    private static func dictionarySearchJSON(query: String) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matched = allDictionaryWordsJSONObjects.filter { item in
            trimmed.isEmpty || item.word.lowercased().contains(trimmed)
        }
        let items = matched.isEmpty ? Array(allDictionaryWordsJSONObjects.prefix(3)) : matched
        return "[\n" + items.map(\.json).joined(separator: ",\n") + "\n]"
    }

    private static func dictionaryWordJSON(wordID: String) -> String {
        allDictionaryWordsJSONObjects.first(where: { $0.id == wordID })?.json
            ?? allDictionaryWordsJSONObjects[0].json
    }

    private static let dictionaryTagsJSON = """
    {
      "items": [
        {"tag": "cet4", "wordCount": 4210},
        {"tag": "cet6", "wordCount": 2480},
        {"tag": "ielts", "wordCount": 3620},
        {"tag": "toefl", "wordCount": 4150},
        {"tag": "ky", "wordCount": 5120},
        {"tag": "gre", "wordCount": 3290}
      ],
      "message": "同一词条可带有多个标签，计数按共享词库统计。"
    }
    """

    private static var dictionaryBrowsePageJSON: String {
        let items = allDictionaryWordsJSONObjects.map(\.json).joined(separator: ",\n")
        return """
        {
          "items": [
            \(items)
          ],
          "nextAfterId": null
        }
        """
    }

    private static let aiExamplesJSON = """
    {
      "status": "ok",
      "message": "已生成 2 条实用例句",
      "examples": [
        {
          "text": "Our team stayed resilient even when the release timeline tightened unexpectedly.",
          "translation": "即便发布排期意外收紧，我们团队依然保持了韧性。"
        },
        {
          "text": "Building resilient habits starts with showing up for ten minutes every day.",
          "translation": "养成有韧性的习惯，始于每天坚持投入十分钟。"
        }
      ],
      "cached": true
    }
    """

    private static func notebookPageJSON(filter: String) -> String {
        switch filter {
        case "favorite":
            return """
            {
              "items": [
                {
                  "id": "5001",
                  "word": "resilient",
                  "phonetic": "rɪˈzɪliənt",
                  "definition": "able to withstand or recover quickly from difficult conditions",
                  "translation": "adj. 有韧性的；能迅速恢复的",
                  "pos": "adj.",
                  "collins": 3,
                  "oxford": 1,
                  "bnc": 7210,
                  "frq": 6540,
                  "exchange": "r:more resilient/t:most resilient",
                  "tags": "cet6 ielts toefl",
                  "source": "ecdict",
                  "favorite": true,
                  "mistaken": false,
                  "version": 4,
                  "dueAt": "2026-12-21T08:00:00Z",
                  "firstLearnedAt": "2026-12-10T09:00:00Z",
                  "status": "active",
                  "state": "Review"
                },
                {
                  "id": "5002",
                  "word": "concise",
                  "phonetic": "kənˈsaɪs",
                  "definition": "giving a lot of information clearly and in a few words",
                  "translation": "adj. 简明的；简洁的",
                  "pos": "adj.",
                  "collins": 2,
                  "oxford": 1,
                  "bnc": 8420,
                  "frq": 7910,
                  "exchange": null,
                  "tags": "cet6 ky ielts",
                  "source": "ecdict",
                  "favorite": true,
                  "mistaken": true,
                  "version": 2,
                  "dueAt": "2026-12-21T09:00:00Z",
                  "firstLearnedAt": "2026-12-12T08:30:00Z",
                  "status": "active",
                  "state": "Review"
                },
                {
                  "id": "5006",
                  "word": "align",
                  "phonetic": "əˈlaɪn",
                  "definition": "bring into agreement or coordination",
                  "translation": "v. 对齐；使一致；协调",
                  "pos": "v.",
                  "collins": 3,
                  "oxford": 1,
                  "bnc": 5410,
                  "frq": 4870,
                  "exchange": "p:aligned/d:aligned/i:aligning/3:aligns",
                  "tags": "cet4 cet6 toefl",
                  "source": "ecdict",
                  "favorite": true,
                  "mistaken": false,
                  "version": 3,
                  "dueAt": "2026-12-22T09:00:00Z",
                  "firstLearnedAt": "2026-12-14T11:20:00Z",
                  "status": "active",
                  "state": "Review"
                },
                {
                  "id": "5007",
                  "word": "resolve",
                  "phonetic": "rɪˈzɒlv",
                  "definition": "settle or find a solution to a problem; decide firmly on a course of action",
                  "translation": "v. 解决；决定；消除",
                  "pos": "v.",
                  "collins": 4,
                  "oxford": 1,
                  "bnc": 2180,
                  "frq": 2340,
                  "exchange": "p:resolved/d:resolved/i:resolving/3:resolves",
                  "tags": "cet4 cet6 ielts toefl",
                  "source": "ecdict",
                  "favorite": true,
                  "mistaken": false,
                  "version": 2,
                  "dueAt": "2026-12-22T10:30:00Z",
                  "firstLearnedAt": "2026-12-15T08:40:00Z",
                  "status": "active",
                  "state": "Review"
                },
                {
                  "id": "5008",
                  "word": "resource",
                  "phonetic": "rɪˈsɔːs",
                  "definition": "a stock or supply of assets that can be drawn on to function effectively",
                  "translation": "n. 资源；财力；应对办法",
                  "pos": "n.",
                  "collins": 4,
                  "oxford": 1,
                  "bnc": 1050,
                  "frq": 1120,
                  "exchange": "s:resources",
                  "tags": "cet4 cet6 ky ielts",
                  "source": "ecdict",
                  "favorite": true,
                  "mistaken": false,
                  "version": 2,
                  "dueAt": "2026-12-23T09:00:00Z",
                  "firstLearnedAt": "2026-12-16T09:15:00Z",
                  "status": "active",
                  "state": "Review"
                },
                {
                  "id": "5009",
                  "word": "respond",
                  "phonetic": "rɪˈspɒnd",
                  "definition": "say something in reply; do something as a reaction",
                  "translation": "v. 回应；响应；作出反应",
                  "pos": "v.",
                  "collins": 4,
                  "oxford": 1,
                  "bnc": 1340,
                  "frq": 1490,
                  "exchange": "p:responded/d:responded/i:responding/3:responds",
                  "tags": "cet4 cet6 toefl",
                  "source": "ecdict",
                  "favorite": true,
                  "mistaken": false,
                  "version": 1,
                  "dueAt": "2026-12-23T14:00:00Z",
                  "firstLearnedAt": "2026-12-17T10:05:00Z",
                  "status": "active",
                  "state": "Review"
                },
                {
                  "id": "5010",
                  "word": "clarity",
                  "phonetic": "ˈklærəti",
                  "definition": "the quality of being coherent, intelligible, and easy to understand",
                  "translation": "n. 清晰；明晰；清澈",
                  "pos": "n.",
                  "collins": 3,
                  "oxford": 1,
                  "bnc": 4620,
                  "frq": 4210,
                  "exchange": null,
                  "tags": "cet6 ielts toefl",
                  "source": "ecdict",
                  "favorite": true,
                  "mistaken": false,
                  "version": 1,
                  "dueAt": "2026-12-24T09:00:00Z",
                  "firstLearnedAt": "2026-12-18T11:30:00Z",
                  "status": "active",
                  "state": "Review"
                },
                {
                  "id": "5011",
                  "word": "refine",
                  "phonetic": "rɪˈfaɪn",
                  "definition": "improve an idea, method, or system by making small changes",
                  "translation": "v. 完善；精炼；改进",
                  "pos": "v.",
                  "collins": 3,
                  "oxford": 1,
                  "bnc": 5190,
                  "frq": 4760,
                  "exchange": "p:refined/d:refined/i:refining/3:refines",
                  "tags": "cet6 ky ielts",
                  "source": "ecdict",
                  "favorite": true,
                  "mistaken": false,
                  "version": 1,
                  "dueAt": "2026-12-24T16:00:00Z",
                  "firstLearnedAt": "2026-12-19T15:00:00Z",
                  "status": "active",
                  "state": "Review"
                }
              ],
              "nextAfterId": null
            }
            """
        case "mistaken":
            return """
            {
              "items": [
                {
                  "id": "5002",
                  "word": "concise",
                  "phonetic": "kənˈsaɪs",
                  "definition": "giving a lot of information clearly and in a few words",
                  "translation": "adj. 简明的；简洁的",
                  "pos": "adj.",
                  "collins": 2,
                  "oxford": 1,
                  "bnc": 8420,
                  "frq": 7910,
                  "exchange": null,
                  "tags": "cet6 ky ielts",
                  "source": "ecdict",
                  "favorite": true,
                  "mistaken": true,
                  "version": 2,
                  "dueAt": "2026-12-21T09:00:00Z",
                  "firstLearnedAt": "2026-12-12T08:30:00Z",
                  "status": "active",
                  "state": "Review"
                },
                {
                  "id": "5003",
                  "word": "pragmatic",
                  "phonetic": "præɡˈmætɪk",
                  "definition": "dealing with things sensibly and realistically",
                  "translation": "adj. 务实的；实用主义的",
                  "pos": "adj.",
                  "collins": 3,
                  "oxford": 1,
                  "bnc": 6980,
                  "frq": 6120,
                  "exchange": null,
                  "tags": "ielts toefl gre",
                  "source": "ecdict",
                  "favorite": false,
                  "mistaken": true,
                  "version": 1,
                  "dueAt": "2026-12-21T11:00:00Z",
                  "firstLearnedAt": "2026-12-15T10:00:00Z",
                  "status": "active",
                  "state": "Relearning"
                }
              ],
              "nextAfterId": null
            }
            """
        case "mastered":
            return """
            {
              "items": [
                {
                  "id": "5004",
                  "word": "coherent",
                  "phonetic": "koʊˈhɪrənt",
                  "definition": "logical and consistent",
                  "translation": "adj. 连贯的；条理清晰的",
                  "pos": "adj.",
                  "collins": 2,
                  "oxford": 1,
                  "bnc": 6150,
                  "frq": 5890,
                  "exchange": null,
                  "tags": "cet6 toefl ielts",
                  "source": "ecdict",
                  "favorite": false,
                  "mistaken": false,
                  "version": 5,
                  "dueAt": null,
                  "firstLearnedAt": "2026-11-28T09:00:00Z",
                  "status": "mastered",
                  "state": "Review"
                },
                {
                  "id": "5005",
                  "word": "resilience",
                  "phonetic": "rɪˈzɪliəns",
                  "definition": "the capacity to recover quickly from difficulties",
                  "translation": "n. 韧性；恢复力；适应力",
                  "pos": "n.",
                  "collins": 3,
                  "oxford": 1,
                  "bnc": 7540,
                  "frq": 6880,
                  "exchange": "s:resiliences",
                  "tags": "ielts toefl",
                  "source": "ecdict",
                  "favorite": false,
                  "mistaken": false,
                  "version": 6,
                  "dueAt": null,
                  "firstLearnedAt": "2026-11-22T09:00:00Z",
                  "status": "mastered",
                  "state": "Review"
                }
              ],
              "nextAfterId": null
            }
            """
        default:
            return #"{"items":[],"nextAfterId":null}"#
        }
    }

    private static let wordbooksJSON = """
    [
      {
        "id": "301",
        "bookKey": "cet6-core",
        "name": "大学英语六级核心词",
        "type": "public",
        "source": "ECDICT",
        "sourceVersion": "2026.1",
        "tags": "cet6 ky",
        "wordCount": 2480,
        "enabled": true,
        "newWordPriority": 1
      },
      {
        "id": "302",
        "bookKey": "ielts-speaking",
        "name": "雅思高频口语与写作",
        "type": "public",
        "source": "ECDICT",
        "sourceVersion": "2026.1",
        "tags": "ielts",
        "wordCount": 1860,
        "enabled": true,
        "newWordPriority": 2
      },
      {
        "id": "303",
        "bookKey": "workplace-custom",
        "name": "我的职场高频词本",
        "type": "custom",
        "source": "自建词书",
        "sourceVersion": null,
        "tags": null,
        "wordCount": 86,
        "enabled": false,
        "newWordPriority": 3
      }
    ]
    """

    private static var wordbookWordsPageJSON: String {
        let items = allDictionaryWordsJSONObjects.map(\.json).joined(separator: ",\n")
        return """
        {
          "items": [
            \(items)
          ],
          "nextAfterId": null
        }
        """
    }

    private static let chatConversationsJSON = """
    [
      {
        "id": "conv-coffee-01",
        "scenarioId": "daily-cafe",
        "title": "咖啡馆点单练习",
        "scenario": "在社区咖啡馆点单并自定义甜度与奶制品",
        "goal": "礼貌点单并自然沟通饮食偏好",
        "createdAt": "2026-12-21T01:20:00Z",
        "updatedAt": "2026-12-21T01:35:00Z"
      },
      {
        "id": "conv-standup-02",
        "scenarioId": "work-standup",
        "title": "英语晨会同步",
        "scenario": "用简洁的英语汇报昨日进展、今日计划与风险",
        "goal": "在一分钟内清晰说明任务进度",
        "createdAt": "2026-12-20T02:10:00Z",
        "updatedAt": "2026-12-20T02:28:00Z"
      },
      {
        "id": "conv-airport-03",
        "scenarioId": "travel-checkin",
        "title": "机场值机与改签",
        "scenario": "在国际机场柜台确认靠窗座位和行李托运",
        "goal": "顺利办理值机并应对航班时间调整",
        "createdAt": "2026-12-18T11:00:00Z",
        "updatedAt": "2026-12-18T11:18:00Z"
      }
    ]
    """

    private static let chatScenariosJSON = """
    [
      {
        "id": "daily-cafe",
        "title": "咖啡馆点单练习",
        "scenario": "在社区咖啡馆点单并自定义甜度与奶制品",
        "goal": "礼貌点单并自然沟通饮食偏好"
      },
      {
        "id": "work-standup",
        "title": "英语晨会同步",
        "scenario": "用简洁的英语汇报昨日进展、今日计划与风险",
        "goal": "在一分钟内清晰说明任务进度"
      },
      {
        "id": "travel-checkin",
        "title": "机场值机与改签",
        "scenario": "在国际机场柜台确认靠窗座位和行李托运",
        "goal": "顺利办理值机并应对航班时间调整"
      }
    ]
    """

    private static func chatConversationDetailJSON(conversationID: String) -> String {
        """
        {
          "id": "\(conversationID)",
          "scenarioId": "daily-cafe",
          "title": "咖啡馆点单练习",
          "scenario": "在社区咖啡馆点单并自定义甜度与奶制品",
          "goal": "礼貌点单并自然沟通饮食偏好",
          "createdAt": "2026-12-21T01:20:00Z",
          "updatedAt": "2026-12-21T01:35:00Z",
          "turns": [
            {
              "id": "6001",
              "userText": "Hi, could I get a medium iced oat milk latte with less ice, please?",
              "reply": "Of course! One medium iced oat milk latte with light ice. Would you like any pastry to go with that?",
              "suggestion": "表达非常自然！点单时说 light ice 也非常地道，比 less ice 更常见。",
              "status": "completed",
              "createdAt": "2026-12-21T01:25:00Z",
              "images": [],
              "audioId": null,
              "audioUrl": null,
              "replyLanguage": "english",
              "pronunciationFeedback": null,
              "pronunciationIssues": []
            },
            {
              "id": "6002",
              "userText": "No thanks, just the coffee. I will take it to go and pay by card.",
              "reply": "Sounds great. Your total is $5.75—just tap your card whenever you are ready, and I will have your latte right up!",
              "suggestion": "句型清晰准确，“I will take it to go” 非常符合日常口语习惯。",
              "status": "completed",
              "createdAt": "2026-12-21T01:35:00Z",
              "images": [],
              "audioId": null,
              "audioUrl": null,
              "replyLanguage": "english",
              "pronunciationFeedback": null,
              "pronunciationIssues": []
            }
          ]
        }
        """
    }

    private static let grammarPointsListJSON = """
    [
      {"id": "401", "category": "时态与语态", "title": "现在完成时与一般过去时的区别"},
      {"id": "402", "category": "时态与语态", "title": "被动语态在正式表达中的用法"},
      {"id": "403", "category": "从句结构", "title": "非限制性定语从句与逗号用法"}
    ]
    """

    private static func grammarPointDetailJSON(pointID: String) -> String {
        """
        {
          "id": "\(pointID)",
          "category": "时态与语态",
          "title": "现在完成时与一般过去时的区别",
          "explanation": "现在完成时强调过去动作对现在造成的结果或持续到现在的状态；一般过去时只说明动作发生在明确的过去时间点，与现在没有直接关联。",
          "examples": [
            {
              "text": "I have already shared the meeting notes in the team channel.",
              "translation": "我已经把会议纪要发到团队群里了。（强调现在已经可以查看）"
            },
            {
              "text": "I shared the meeting notes right after yesterday's call.",
              "translation": "我昨天开完会后马上发了会议纪要。（强调昨天这一过去时间）"
            }
          ],
          "commonMistakes": "避免把明确的过去时间状语（如 yesterday、last week）直接与 have/has + 过去分词连用。",
          "exercises": [
            {
              "id": "4001",
              "type": "CHOICE",
              "prompt": "She ____ the quarterly report yesterday afternoon.",
              "options": ["finished", "has finished", "finishes", "will finish"],
              "version": 1,
              "history": []
            },
            {
              "id": "4002",
              "type": "FILL",
              "prompt": "We ____ (work) together on this release since Monday.",
              "options": [],
              "version": 1,
              "history": []
            }
          ]
        }
        """
    }

    private static let grammarSummaryJSON = """
    [
      {
        "pointId": "401",
        "category": "时态与语态",
        "title": "现在完成时与一般过去时的区别",
        "firstAttempts": 6,
        "firstCorrect": 5,
        "retries": 1,
        "retryCorrect": 1
      },
      {
        "pointId": "402",
        "category": "时态与语态",
        "title": "被动语态在正式表达中的用法",
        "firstAttempts": 4,
        "firstCorrect": 3,
        "retries": 1,
        "retryCorrect": 1
      },
      {
        "pointId": "403",
        "category": "从句结构",
        "title": "非限制性定语从句与逗号用法",
        "firstAttempts": 0,
        "firstCorrect": 0,
        "retries": 0,
        "retryCorrect": 0
      }
    ]
    """

    private static let speakingTasksJSON = """
    [
      {
        "id": "daily-cafe",
        "version": 2,
        "category": "日常生活",
        "title": "咖啡馆点单与定制口味",
        "scenario": "你在社区咖啡馆点一杯燕麦拿铁，需要说明杯型、甜度和冰量，并询问是否有无麸质点心。",
        "goal": "自然礼貌地完成点单、确认定制要求并顺畅结账。",
        "patterns": [
          "Could I get a medium oat milk latte with less ice, please?",
          "Do you happen to have any gluten-free pastries today?",
          "I will have it to go, and I can pay by card."
        ]
      },
      {
        "id": "work-standup",
        "version": 1,
        "category": "职场协作",
        "title": "一分钟英语晨会同步",
        "scenario": "在跨时区产品晨会上，向队友同步昨天完成的工作、今天计划以及需要协助的阻塞项。",
        "goal": "用清晰简洁的三段结构完成站会发言。",
        "patterns": [
          "Yesterday I wrapped up the onboarding checklist.",
          "Today my main focus is refining the release timeline.",
          "I do not have any blockers right now, thanks."
        ]
      },
      {
        "id": "travel-hotel",
        "version": 1,
        "category": "海外出行",
        "title": "酒店前台办理入住",
        "scenario": "长途飞行后抵达酒店，需要核对预订信息、申请安静的高楼层房间并确认早餐时间。",
        "goal": "顺利办理入住并明确提出合理需求。",
        "patterns": [
          "Hi, I have a reservation under the name Lin.",
          "Would it be possible to get a quiet room on a higher floor?",
          "What time is breakfast served tomorrow morning?"
        ]
      }
    ]
    """

    private static let speakingTaskCompletionsJSON = """
    [
      {
        "id": "9101",
        "taskId": "daily-cafe",
        "templateVersion": 2,
        "title": "咖啡馆点单与定制口味",
        "targetPatterns": "Could I get a medium oat milk latte with less ice, please?",
        "selfRating": 4,
        "reflection": "点单和询问点心都比较顺畅，下次把 light ice 说得更自然一些。",
        "createdAt": "2026-12-20T09:15:00Z"
      },
      {
        "id": "9102",
        "taskId": "work-standup",
        "templateVersion": 1,
        "title": "一分钟英语晨会同步",
        "targetPatterns": "Yesterday I wrapped up the onboarding checklist.",
        "selfRating": 5,
        "reflection": "控制在一分钟内完成，节奏稳定。",
        "createdAt": "2026-12-19T02:00:00Z"
      }
    ]
    """

    private static let matchingPool: [(id: String, word: String, meaning: String)] = [
        ("5001", "resilient", "有韧性的；能迅速恢复的"),
        ("5002", "concise", "简明的；简洁的"),
        ("5003", "pragmatic", "务实的；实用主义的"),
        ("5004", "coherent", "连贯的；条理清晰的"),
        ("5005", "resilience", "韧性；恢复力"),
        ("5006", "align", "对齐；使一致"),
        ("5007", "clarity", "清晰；明晰"),
        ("5008", "priority", "优先事项"),
        ("5009", "refine", "完善；精炼"),
        ("5010", "blocker", "阻塞项；障碍"),
        ("5011", "feedback", "反馈意见"),
        ("5012", "milestone", "里程碑")
    ]

    private static func matchingRoundJSON(requestedCount: Int) -> String {
        let clamped = min(max(requestedCount, 8), matchingPool.count)
        let items = matchingPool.prefix(clamped).map { item in
            """
            {"id":"\(item.id)","word":"\(item.word)","meaning":"\(item.meaning)"}
            """
        }.joined(separator: ",\n    ")
        return """
        {
          "items": [
            \(items)
          ],
          "requestedCount": \(clamped),
          "availableCount": \(clamped)
        }
        """
    }
}
#endif
