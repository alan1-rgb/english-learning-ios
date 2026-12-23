import Foundation

/// DTO 保留后端 camelCase 与字符串 ID；未知 status 也能解码，由状态机给出可重试提示。
struct SpeakingCapabilities: Decodable {
    let transcriptionAvailable: Bool
    let maxRecordingBytes: Int
    let maxDurationMs: Int
    let scoringMethod: String
    let scoreNotice: String
}

struct LessonRecording: Decodable, Identifiable {
    let id: String
    let lessonId: String
    let contentVersion: Int
    let sentenceIndex: Int
    let expectedText: String
    let mediaUrl: String
    let contentType: String
    let sizeBytes: Int
    let durationMs: Int
    let selfRating: Int?
    let transcript: String?
    let score: Double?
    let status: String
    let scoringMethod: String
    let scoreNotice: String
    let createdAt: String
}

/// 每次录音固定其句子和版本；切换页面上的选择不能改变已经录好的文件的归属。
struct SpeakingTarget: Hashable {
    let contentVersion: Int
    let sentenceIndex: Int
    let text: String
}

/// 协议让单元测试可以控制上传/转写返回的时机，无需真实麦克风或服务器。
@MainActor
protocol LessonSpeakingServing {
    func capabilities() async throws -> SpeakingCapabilities
    func recordings(lessonId: String) async throws -> [LessonRecording]
    func upload(lessonId: String, target: SpeakingTarget, fileURL: URL,
                durationMs: Int, idempotencyKey: UUID) async throws -> LessonRecording
    func transcribe(recordingId: String) async throws -> LessonRecording
}

@MainActor
struct LessonSpeakingService: LessonSpeakingServing {
    private let client: APIClient
    /// 可选会话内能力缓存（仅由 `LessonsService` 注入，单测直接构造时为 nil 不缓存）。
    private let sessionCache: LessonsSessionCache?

    init(client: APIClient, sessionCache: LessonsSessionCache? = nil) {
        self.client = client.scopedToCurrentSession()
        self.sessionCache = sessionCache
    }

    func capabilities() async throws -> SpeakingCapabilities {
        if let cached = sessionCache?.cachedSpeakingCapabilities() {
            return cached
        }
        let value: SpeakingCapabilities = try await client.send(path: "api/v1/speaking/capabilities")
        // 仅缓存确认可用的能力结果；不可用或请求失败不缓存，确保用户点击「重试跟读服务」可立刻重新查询。
        if value.transcriptionAvailable {
            sessionCache?.storeSpeakingCapabilities(value)
        }
        return value
    }

    func recordings(lessonId: String) async throws -> [LessonRecording] {
        try Self.validateID(lessonId)
        return try await client.send(path: "api/v1/lessons/\(lessonId)/recordings")
    }

    func upload(lessonId: String, target: SpeakingTarget, fileURL: URL,
                durationMs: Int, idempotencyKey: UUID) async throws -> LessonRecording {
        try Self.validateID(lessonId)
        let multipart = try RecordingMultipart.make(fileURL: fileURL, target: target, durationMs: durationMs)
        return try await client.sendMultipart(
            path: "api/v1/lessons/\(lessonId)/recordings", body: multipart.body,
            boundary: multipart.boundary, idempotencyKey: idempotencyKey
        )
    }

    func transcribe(recordingId: String) async throws -> LessonRecording {
        try Self.validateID(recordingId)
        return try await client.sendLongRunning(path: "api/v1/recordings/\(recordingId)/transcription")
    }

    private static func validateID(_ id: String) throws {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }),
              let number = Int64(id), number > 0 else {
            throw APIError.invalidRequest("课文或录音 ID 无效。")
        }
    }
}

/// 边界分隔符必须使用 CRLF；只发送 Controller 允许的四个字段，不附加参考句或文件路径。
struct RecordingMultipart {
    let body: Data
    let boundary: String
    static let maximumBytes = 10 * 1_024 * 1_024

    static func make(fileURL: URL, target: SpeakingTarget, durationMs: Int) throws -> RecordingMultipart {
        guard fileURL.isFileURL, (1...100).contains(target.contentVersion),
              (0...199).contains(target.sentenceIndex), (1...120_000).contains(durationMs) else {
            throw APIError.invalidRequest("录音时长、课文版本或句子索引无效。")
        }
        // 在读取正文前检查大小，防止误把超大文件整体装进内存。原始文件始终保留。
        let size = try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= maximumBytes else {
            throw APIError.invalidRequest("录音文件为空或超过 10 MiB。")
        }
        let audio = try Data(contentsOf: fileURL)
        guard !audio.isEmpty, audio.count <= maximumBytes else { throw APIError.invalidResponse }
        let boundary = "Recording-\(UUID().uuidString)"
        var body = Data()
        func append(_ string: String) { body.append(Data(string.utf8)) }
        for (name, value) in [("contentVersion", target.contentVersion),
                              ("sentenceIndex", target.sentenceIndex), ("durationMs", durationMs)] {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        // 文件名固定为安全的 ASCII 名称；AVAudioRecorder 产物为 AAC 编码的 MPEG-4 容器。
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"recording.m4a\"\r\nContent-Type: audio/mp4\r\n\r\n")
        body.append(audio)
        append("\r\n--\(boundary)--\r\n")
        return RecordingMultipart(body: body, boundary: boundary)
    }
}
