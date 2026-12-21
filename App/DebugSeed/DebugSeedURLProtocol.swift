#if DEBUG
import Foundation

/// 进程内全离线 URLProtocol 拦截器（仅在 DEBUG 种子模式下挂载到独立 URLSession）。
/// 设计底线：
/// 1. `canInit(with:)` 固定返回 `true`，任何请求都绝不透传到真实网络或 `Config.apiBaseURL`；
/// 2. 普通 HTTP/音频请求发送完响应体后立即结束；
/// 3. 聊天页 SSE 长连接（`keepsConnectionOpen == true`）在发完初始 `ready` 事件后保持打开，
///    直到页面退出调用 `stopLoading()` 才结束，避免断线重连横幅干扰截图。
final class DebugSeedURLProtocol: URLProtocol {
    /// 锁保护取消回调，防止多线程同时触发 stopLoading 时产生竞态。
    private let stateLock = NSLock()
    private var isStopped = false

    /// 构造专供调试种子模式使用的 URLSession：
    /// 使用 `.ephemeral` 并禁用缓存与 Cookie，保证每次启动结果完全确定、不留磁盘痕迹。
    static func makeSeedSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DebugSeedURLProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        // 拦截该会话发出的全部请求，杜绝任何漏网请求访问外部网络。
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        let stub = DebugSeedFixtures.response(for: request)
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: stub.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: stub.headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        stateLock.lock()
        let alreadyStopped = isStopped
        stateLock.unlock()
        if alreadyStopped { return }

        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in stub.chunks where !chunk.isEmpty {
            client?.urlProtocol(self, didLoad: chunk)
        }

        // SSE 长连接需要保持打开；其余普通请求和音频下载直接完成传输。
        if !stub.keepsConnectionOpen {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        stateLock.lock()
        isStopped = true
        stateLock.unlock()
    }
}
#endif
