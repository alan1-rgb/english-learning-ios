import Foundation

/// 后端接口一次只接收一个名为 file 的二进制部分，多个图片需要分别上传。
/// 5 MiB 是客户端自设的内存/流量保护值，不宣称它等于未公开的服务端上限。
enum ChatImageMultipart {
    static let maximumBytes = 5 * 1_024 * 1_024

    static func make(data: Data) throws -> (body: Data, boundary: String) {
        guard !data.isEmpty, data.count <= maximumBytes else {
            throw APIError.invalidRequest("单张图片不能为空，且处理后不能超过 5 MiB。")
        }
        let boundary = "ChatImage-\(UUID().uuidString)"
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"image.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return (body, boundary)
    }
}
