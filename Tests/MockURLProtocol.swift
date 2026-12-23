import Foundation
import XCTest

/// 一份响应可以拆成多个数据块，还可以在发送部分内容后断线或保持连接等待取消。
struct MockHTTPResponse {
    var statusCode = 200
    var headers = ["Content-Type": "application/json"]
    var chunks: [Data] = []
    var error: Error?
    var keepsConnectionOpen = false
    var onStop: (() -> Void)?
    /// 可选异步放行钩子：当测试需要挂起某条请求、同时又要求同一 `URLSession` 的其他并发请求
    /// 立刻进入 `MockURLProtocol.startLoading()` 时使用。
    /// 传入此闭包后，`startLoading()` 不会阻塞 CFNetwork 内部串行 `URLProtocol` 队列，
    /// 而是把交付动作封装成 `deliver()` 交给测试方在合适时机触发。
    var onStartDefer: ((@escaping @Sendable () -> Void) -> Void)? = nil
}

/// 通过 URLSessionConfiguration 注入，所有请求都在进程内完成，不访问真实网络。
/// 每个测试使用独立 host 注册处理器，锁保护注册表，避免并行测试互相覆盖 mock。
final class MockURLProtocol: URLProtocol {
    typealias Handler = (URLRequest) throws -> MockHTTPResponse
    private static let registryLock = NSLock()
    private static var handlers: [String: Handler] = [:]
    private let stateLock = NSLock()
    private var stopCallback: (() -> Void)?
    private var isStopped = false
    private var hasDelivered = false

    static func register(host: String, handler: @escaping Handler) {
        registryLock.lock()
        defer { registryLock.unlock() }
        handlers[host] = handler
    }

    static func unregister(host: String) {
        registryLock.lock()
        defer { registryLock.unlock() }
        handlers.removeValue(forKey: host)
    }

    private static func handler(for request: URLRequest) -> Handler? {
        registryLock.lock()
        defer { registryLock.unlock() }
        return handlers[request.url?.host ?? ""]
    }

    override class func canInit(with request: URLRequest) -> Bool {
        // 即使某个测试误写 URL，也不能退回真实网络。
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        do {
            guard let handler = Self.handler(for: request), let url = request.url else {
                throw URLError(.unsupportedURL)
            }
            let stub = try handler(request)
            stateLock.lock()
            stopCallback = stub.onStop
            stateLock.unlock()

            if let onStartDefer = stub.onStartDefer {
                // 非阻塞延迟交付：立刻结束 startLoading() 释放 CFNetwork 串行队列，
                // 等测试方调用回调时在后台队列完成响应交付（取消后自动忽略，保证线程安全）。
                onStartDefer { [weak self] in
                    DispatchQueue.global(qos: .userInitiated).async {
                        guard let self else { return }
                        self.stateLock.lock()
                        guard !self.isStopped, !self.hasDelivered else {
                            self.stateLock.unlock()
                            return
                        }
                        self.hasDelivered = true
                        self.stateLock.unlock()
                        self.deliver(stub: stub, url: url)
                    }
                }
                return
            }

            deliver(stub: stub, url: url)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func deliver(stub: MockHTTPResponse, url: URL) {
        guard let response = HTTPURLResponse(
            url: url, statusCode: stub.statusCode, httpVersion: "HTTP/1.1", headerFields: stub.headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in stub.chunks {
            // 分别回调 didLoad，模拟网络把同一行拆成多次到达的数据。
            client?.urlProtocol(self, didLoad: chunk)
        }
        if let error = stub.error {
            client?.urlProtocol(self, didFailWithError: error)
        } else if !stub.keepsConnectionOpen {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        stateLock.lock()
        isStopped = true
        let callback = stopCallback
        stopCallback = nil
        stateLock.unlock()
        // 先解锁再执行回调，避免测试回调访问共享状态时形成死锁。
        callback?()
    }
}

/// 将 session、独立 URL 和请求记录放在一起，测试结束时释放连接并清理注册项。
final class NetworkTestHarness {
    let session: URLSession
    let baseURL: URL
    private let host: String
    private let requestsLock = NSLock()
    private var recordedRequests: [URLRequest] = []

    init(handler: @escaping MockURLProtocol.Handler) throws {
        host = "\(UUID().uuidString.lowercased()).example.invalid"
        baseURL = try XCTUnwrap(URL(string: "https://\(host)/api/v1"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
        MockURLProtocol.register(host: host) { [weak self] request in
            self?.record(request)
            return try handler(request)
        }
    }

    var requests: [URLRequest] {
        requestsLock.lock()
        defer { requestsLock.unlock() }
        return recordedRequests
    }

    private func record(_ request: URLRequest) {
        requestsLock.lock()
        defer { requestsLock.unlock() }
        recordedRequests.append(request)
    }

    deinit {
        session.invalidateAndCancel()
        MockURLProtocol.unregister(host: host)
    }
}

/// URLSession 可能把 httpBody 转为输入流，测试必须同时支持两种形式才能可靠断言 JSON。
func requestBodyData(_ request: URLRequest) throws -> Data {
    if let body = request.httpBody { return body }
    let stream = try XCTUnwrap(request.httpBodyStream)
    stream.open()
    defer { stream.close() }
    var result = Data()
    var buffer = [UInt8](repeating: 0, count: 1_024)
    while true {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count == 0 { return result }
        if count < 0 { throw stream.streamError ?? URLError(.cannotDecodeRawData) }
        result.append(contentsOf: buffer.prefix(count))
    }
}
