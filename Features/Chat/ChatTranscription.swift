import Foundation

enum ChatTranscriptionMode: String { case voice, text }

/// 后端只返回最终转写和可选点评，没有 provider/source 字段。
/// 不能凭有没有点评猜测 Gemini 或 ASR，也不能把发音建议拼进用户说过的文字。
struct ChatTranscription: Decodable {
    let status: String
    let transcript: String?
    let audioId: String?
    let audioUrl: String?
    let pronunciationFeedback: String?
    let pronunciationIssues: [ChatPronunciationIssue]

    private enum CodingKeys: String, CodingKey {
        case status, transcript, audioId, audioUrl, pronunciationFeedback, pronunciationIssues
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        status = try values.decode(String.self, forKey: .status)
        transcript = try values.decodeIfPresent(String.self, forKey: .transcript)
        audioId = try values.decodeIfPresent(String.self, forKey: .audioId)
        audioUrl = try values.decodeIfPresent(String.self, forKey: .audioUrl)
        pronunciationFeedback = try values.decodeIfPresent(String.self, forKey: .pronunciationFeedback)
        pronunciationIssues = try values.decodeIfPresent([ChatPronunciationIssue].self, forKey: .pronunciationIssues) ?? []
    }

    func text(for mode: ChatTranscriptionMode) throws -> String {
        guard status == "COMPLETED", let transcript = transcript,
              !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw APIError.invalidRequest(status == "UNAVAILABLE"
                ? "语音转写暂不可用，录音已保留。" : "未得到有效转写，录音已保留，请重试。")
        }
        // 转文字可以保留超过输入框上限的全文供编辑；语音直接发送则不能截断用户原话。
        if mode == .voice {
            guard transcript.utf16.count <= 2_000, let id = audioId,
                  let uuid = UUID(uuidString: id), uuid.uuidString.lowercased() == id.lowercased() else {
                throw APIError.invalidRequest("转写过长或缺少有效录音 ID，请保留录音并重试。")
            }
        }
        return transcript
    }
}

/// 与课文 multipart 的字段不同：聊天只发送 file，不附加课文版本、句子索引或本机路径。
struct ChatAudioMultipart {
    let body: Data
    let boundary: String
    static let maximumBytes = 10 * 1_024 * 1_024

    static func make(fileURL: URL) throws -> ChatAudioMultipart {
        guard fileURL.isFileURL else { throw APIError.invalidRequest("只能上传本机录音。") }
        let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= maximumBytes else {
            throw APIError.invalidRequest("录音为空或超过 10 MiB，请重新录制。")
        }
        let bytes = try Data(contentsOf: fileURL)
        guard !bytes.isEmpty, bytes.count <= maximumBytes else { throw APIError.invalidResponse }
        let boundary = "ChatAudio-\(UUID().uuidString)"
        // 系统录音保存为 .m4a，但内部是装有 AAC 音轨的 MP4 容器；旧后端仅接受 .mp4 后缀。
        // 上传时使用兼容的文件名和 audio/mp4，不改本机文件、不重新编码，重试仍复用原始字节。
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"recording.mp4\"\r\nContent-Type: audio/mp4\r\n\r\n".utf8)
        // 直接附加 AAC 容器的二进制数据，不进行 base64 或字符串转换。
        body.append(bytes)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return ChatAudioMultipart(body: body, boundary: boundary)
    }
}

@MainActor
protocol ChatTranscribing {
    func transcribe(fileURL: URL, mode: ChatTranscriptionMode) async throws -> ChatTranscription
}

extension ChatService: ChatTranscribing {}
