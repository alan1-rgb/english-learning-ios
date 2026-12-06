import Foundation

/// 每个上传任务独享一个 delegate。闭包可能在 URLSession 的队列执行，界面需自行切回主 actor。
/// 100% 仅说明请求体已发出，服务端仍可能返回错误；业务层收到有效 DTO 才标记上传成功。
final class APIUploadProgressDelegate: NSObject, URLSessionTaskDelegate {
    private let report: @Sendable (Double) -> Void

    init(report: @escaping @Sendable (Double) -> Void) {
        self.report = report
        super.init()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        report(min(1, max(0, Double(totalBytesSent) / Double(totalBytesExpectedToSend))))
    }
}
