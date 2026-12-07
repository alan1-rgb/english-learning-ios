import Foundation

/// 能力和生成结果是两份独立响应：必须同时满足两个开关，客户端才允许提交来源。
struct ExamplesCapability: Decodable {
    let configured: Bool
    let examplesAvailable: Bool
    let message: String

    var canGenerate: Bool { configured && examplesAvailable }
}

struct AIExample: Decodable, Equatable {
    let text: String
    let translation: String
}

struct ExamplesResponse: Decodable {
    // 保留原始状态，服务端将来新增状态时仍能显示 message，而不是整份解码失败。
    let status: String
    let message: String
    let examples: [AIExample]
    let cached: Bool

    var cacheNotice: String? { cached ? "已使用缓存，没有重复调用" : nil }
}

/// 用互斥的来源类型防止把 wordId 和 lessonId 同时发给后端。
/// 可选值用于接住尚未加载完整的页面数据；不完整的来源只显示说明，不发请求。
enum ExamplesTarget: Equatable {
    case word(id: String?)
    case sentence(lessonId: String?, contentVersion: Int?, sentenceIndex: Int?)

    var validationMessage: String? {
        switch self {
        case .word(let id):
            return Self.validID(id) ? nil : "单词 ID 不完整或无效，暂时无法获取 AI 例句。"
        case .sentence(let lessonId, let version, let index):
            guard Self.validID(lessonId), let version = version, (1...100).contains(version),
                  let index = index, (0...199).contains(index) else {
                return "课文 ID、内容版本或句子序号不完整，暂时无法获取 AI 例句。"
            }
            return nil
        }
    }

    private static func validID(_ id: String?) -> Bool {
        // 与后端十进制 long 校验一致，不接受前导零；不把 ID 转成浮点数，避免精度丢失。
        guard let id = id, !id.isEmpty, id.first != "0", id.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int64(id), value > 0 else { return false }
        return true
    }

    /// 只发送来源字段；原词、原句及访问权限都由服务端读取并校验。
    func requestBody() throws -> ExamplesRequest {
        if let message = validationMessage { throw APIError.invalidRequest(message) }
        switch self {
        case .word(let id):
            return ExamplesRequest(wordId: id, lessonId: nil, contentVersion: nil, sentenceIndex: nil)
        case .sentence(let id, let version, let index):
            return ExamplesRequest(wordId: nil, lessonId: id, contentVersion: version, sentenceIndex: index)
        }
    }
}

struct ExamplesRequest: Encodable {
    let wordId: String?
    let lessonId: String?
    let contentVersion: Int?
    let sentenceIndex: Int?
}
