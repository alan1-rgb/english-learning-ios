import Foundation
import XCTest
@testable import EnglishLearning

/// 使用真实 APIClient 编码和解码，由 NetworkTestHarness 注入 MockURLProtocol。
/// 所有响应都在进程内提供，不会访问部署环境，也不会调用实际的 AI 服务。
@MainActor
final class ExamplesServiceTests: XCTestCase {
    func testCapabilityUsesExpectedPathAndDecodesFieldsForEveryFlagCombination() async throws {
        // 两个开关必须同时为真；覆盖四种组合，避免误把逻辑“且”写成逻辑“或”。
        for configured in [false, true] {
            for available in [false, true] {
                let harness = try NetworkTestHarness { request in
                    XCTAssertEqual(request.httpMethod, "GET")
                    XCTAssertEqual(request.url?.path, "/api/v1/ai/capabilities")
                    XCTAssertNil(request.url?.query)
                    XCTAssertNil(request.httpBody)
                    XCTAssertNil(request.httpBodyStream)
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer examples-test-token")
                    return MockHTTPResponse(chunks: [Data("""
                    {"configured":\(configured),"examplesAvailable":\(available),"message":"服务能力说明"}
                    """.utf8)])
                }
                let capability = try await examplesTestService(harness).capability()
                XCTAssertEqual(capability.configured, configured)
                XCTAssertEqual(capability.examplesAvailable, available)
                XCTAssertEqual(capability.message, "服务能力说明")
                XCTAssertEqual(capability.canGenerate, configured && available)
                XCTAssertEqual(harness.requests.count, 1)
            }
        }
    }

    func testWordGenerationPostsOnlyCamelCaseWordIDWithoutLosingInt64Precision() async throws {
        // 这些 ID 超过浮点数能精确表示整数的范围；最大值还验证 Int64 的合法上界。
        for id in ["9223372036854775806", "9223372036854775807"] {
            let harness = try NetworkTestHarness { request in
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.url?.path, "/api/v1/ai/examples")
                XCTAssertNil(request.url?.query)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer examples-test-token")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: String])
                // 比较整个字典，既验证字符串精度，也禁止 snake_case、其他来源字段和多余字段。
                XCTAssertEqual(body, ["wordId": id])
                return MockHTTPResponse(chunks: [Data(examplesReadyServiceFixture.utf8)])
            }
            _ = try await examplesTestService(harness).generate(target: .word(id: id))
            XCTAssertEqual(harness.requests.count, 1, "一次生成只允许发送一次请求，不应自动查询或重试")
        }
    }

    func testSentenceGenerationPostsExactCamelCaseBodyIncludingZeroAndUpperBoundaries() async throws {
        // 首句索引是 0，不应被当作“未选择”；版本 100、索引 199 都是允许的边界。
        for version in [1, 100] {
            for index in [0, 199] {
                let harness = try NetworkTestHarness { request in
                    XCTAssertEqual(request.httpMethod, "POST")
                    XCTAssertEqual(request.url?.path, "/api/v1/ai/examples")
                    XCTAssertNil(request.url?.query)
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer examples-test-token")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                    let body = try JSONSerialization.jsonObject(with: requestBodyData(request))
                    let expected = try JSONSerialization.jsonObject(with: Data("""
                    {"lessonId":"9223372036854775806","contentVersion":\(version),"sentenceIndex":\(index)}
                    """.utf8))
                    // JSON 对象的键顺序没有意义，因此排序后比较完整内容。
                    // 这仍会严格区分字符串、数字、空值，并检查没有夹带 wordId 或原句文本。
                    XCTAssertEqual(try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]),
                                   try JSONSerialization.data(withJSONObject: expected, options: [.sortedKeys]))
                    return MockHTTPResponse(chunks: [Data(examplesReadyServiceFixture.utf8)])
                }
                _ = try await examplesTestService(harness).generate(target: .sentence(
                    lessonId: "9223372036854775806", contentVersion: version, sentenceIndex: index
                ))
                XCTAssertEqual(harness.requests.count, 1)
            }
        }
    }

    func testMissingAndInvalidSourceIDsAreRejectedBeforeNetwork() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("来源 ID 无效时必须在本地拒绝，不能发送网络请求")
            return MockHTTPResponse()
        }
        let service = examplesTestService(harness)
        // nil 表示尚未加载；其余样本分别覆盖格式错误、非正数、非 ASCII 数字及整数溢出。
        let invalidIDs: [String?] = [
            nil, "", "0", "00", "01", "-1", "+1", " 7", "7 ", "7\n", "1.5", "1e3",
            "../7", "7?q=bad", "abc", "７", "٧", "9223372036854775808"
        ]
        for id in invalidIDs {
            let targets: [ExamplesTarget] = [
                .word(id: id),
                .sentence(lessonId: id, contentVersion: 1, sentenceIndex: 0)
            ]
            for target in targets {
                do {
                    _ = try await service.generate(target: target)
                    XCTFail("无效来源应抛出 invalidRequest：\(target)")
                } catch APIError.invalidRequest(let message) {
                    XCTAssertFalse(message.isEmpty, "拒绝请求时应给用户可读的原因")
                }
                XCTAssertTrue(harness.requests.isEmpty, "无效来源不应产生任何请求：\(target)")
            }
        }
    }

    func testMissingAndOutOfRangeSentenceVersionOrIndexAreRejectedBeforeNetwork() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("版本或索引不完整时必须在发请求前拒绝")
            return MockHTTPResponse()
        }
        let service = examplesTestService(harness)
        // 每次只改变一个字段，确保版本和索引各自都有独立的校验，而不是互相掩盖问题。
        let invalidVersions: [Int?] = [nil, -1, 0, 101, Int.max]
        let invalidIndices: [Int?] = [nil, Int.min, -1, 200, Int.max]
        let targets = invalidVersions.map {
            ExamplesTarget.sentence(lessonId: "7", contentVersion: $0, sentenceIndex: 0)
        } + invalidIndices.map {
            ExamplesTarget.sentence(lessonId: "7", contentVersion: 1, sentenceIndex: $0)
        } + [.sentence(lessonId: nil, contentVersion: nil, sentenceIndex: nil)]
        for target in targets {
            do {
                _ = try await service.generate(target: target)
                XCTFail("缺失或越界的课文来源应被拒绝：\(target)")
            } catch APIError.invalidRequest(let message) {
                XCTAssertFalse(message.isEmpty)
            }
            XCTAssertTrue(harness.requests.isEmpty, "无效来源不应触发网络：\(target)")
        }
    }

    func testReadyResponseDecodesCachedTextTranslationAndPreservesExampleOrder() async throws {
        for cached in [false, true] {
            let harness = try NetworkTestHarness { _ in
                MockHTTPResponse(chunks: [Data("""
                {"status":"ready","message":"例句已就绪","examples":[
                  {"text":"She said, \\\"Run!\\\"\\nThen stopped.","translation":"她说：“跑！”\\n然后停下。"},
                  {"text":"<b>Run</b> & **learn**.","translation":"跑步与学习。"}
                ],"cached":\(cached)}
                """.utf8)])
            }
            let response = try await examplesTestService(harness).generate(target: .word(id: "7"))
            XCTAssertEqual(response.status, "ready")
            XCTAssertEqual(response.message, "例句已就绪")
            // 比较完整数组可同时验证顺序、换行、引号，以及文本不会被当成富文本改写。
            XCTAssertEqual(response.examples, [
                AIExample(text: "She said, \"Run!\"\nThen stopped.", translation: "她说：“跑！”\n然后停下。"),
                AIExample(text: "<b>Run</b> & **learn**.", translation: "跑步与学习。")
            ])
            XCTAssertEqual(response.cached, cached)
            XCTAssertEqual(response.cacheNotice, cached ? "已使用缓存，没有重复调用" : nil)
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testAllFourBackendStatusesDecodeWithoutBecomingHTTPFailures() async throws {
        // status 是响应中的业务状态，不是 HTTP 状态码；非 ready 也必须保留服务端说明。
        for status in ["ready", "busy", "unavailable", "not_configured"] {
            let harness = try NetworkTestHarness { _ in
                MockHTTPResponse(chunks: [Data("""
                {"status":"\(status)","message":"状态说明：\(status)","examples":[],"cached":false}
                """.utf8)])
            }
            let response = try await examplesTestService(harness).generate(target: .word(id: "7"))
            XCTAssertEqual(response.status, status)
            XCTAssertEqual(response.message, "状态说明：\(status)")
            XCTAssertTrue(response.examples.isEmpty)
            XCTAssertFalse(response.cached)
            XCTAssertNil(response.cacheNotice)
            XCTAssertEqual(harness.requests.count, 1, "业务状态不能引起自动重试")
        }
    }

    func testAdditionalStatusesPreserveRawStatusAndMessage() async throws {
        // 模型故意用 String 而不是固定枚举；服务端增加状态时仍应能显示原始说明。
        for status in ["failed", "future_status"] {
            let harness = try NetworkTestHarness { _ in
                MockHTTPResponse(chunks: [Data("""
                {"status":"\(status)","message":"保留服务端说明","examples":[],"cached":false}
                """.utf8)])
            }
            let response = try await examplesTestService(harness).generate(target: .word(id: "7"))
            XCTAssertEqual(response.status, status)
            XCTAssertEqual(response.message, "保留服务端说明")
            XCTAssertTrue(response.examples.isEmpty)
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testCapabilityAndGenerationPreserveHTTPErrorsWithoutRetry() async throws {
        // 两个入口都要验证：HTTP 错误不能被伪装成能力关闭、空列表或普通业务状态。
        let cases: [(status: Int, body: String, code: String?, message: String?)] = [
            (401, #"{"code":"UNAUTHORIZED","message":"请重新登录"}"#, "UNAUTHORIZED", "请重新登录"),
            (429, #"{"code":"LIMIT","message":"请求过于频繁"}"#, "LIMIT", "请求过于频繁"),
            (500, #"{"code":50001,"message":"服务暂不可用"}"#, "50001", "服务暂不可用"),
            (503, "<html>Unavailable</html>", nil, nil)
        ]
        for capabilityRequest in [true, false] {
            for item in cases {
                let harness = try NetworkTestHarness { _ in
                    MockHTTPResponse(statusCode: item.status, chunks: [Data(item.body.utf8)])
                }
                let service = examplesTestService(harness)
                do {
                    if capabilityRequest { _ = try await service.capability() }
                    else { _ = try await service.generate(target: .word(id: "7")) }
                    XCTFail("HTTP \(item.status) 应抛出错误，能力查询：\(capabilityRequest)")
                } catch APIError.http(let status, let code, let message) {
                    XCTAssertEqual(status, item.status)
                    XCTAssertEqual(code, item.code)
                    XCTAssertEqual(message, item.message)
                }
                XCTAssertEqual(harness.requests.count, 1, "失败请求不应自动重试")
            }
        }
    }

    func testMalformedCapabilityJSONThrowsDecodingError() async throws {
        // 分别覆盖非法 JSON、缺字段和类型错误，不能静默回退成 configured=false。
        let bodies = [
            "not-json", "{}",
            #"{"configured":true,"message":"缺少可用开关"}"#,
            #"{"examplesAvailable":true,"message":"缺少配置开关"}"#,
            #"{"configured":true,"examplesAvailable":true}"#,
            #"{"configured":"true","examplesAvailable":true,"message":"类型错误"}"#,
            #"{"configured":true,"examplesAvailable":"true","message":"类型错误"}"#,
            #"{"configured":true,"examplesAvailable":true,"message":null}"#
        ]
        for body in bodies {
            let harness = try NetworkTestHarness { _ in MockHTTPResponse(chunks: [Data(body.utf8)]) }
            do {
                _ = try await examplesTestService(harness).capability()
                XCTFail("无效能力响应应解码失败：\(body)")
            } catch APIError.decoding(let underlying) {
                XCTAssertTrue(underlying is DecodingError)
            }
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testMalformedGenerationJSONThrowsDecodingError() async throws {
        // 请求成功不等于 JSON 合法；尤其不能把缺少译文或错误的 cached 类型当作正常结果。
        let bodies = [
            "not-json", "{}",
            #"{"message":"缺少状态","examples":[],"cached":false}"#,
            #"{"status":"ready","examples":[],"cached":false}"#,
            #"{"status":"ready","message":"缺少例句","cached":false}"#,
            #"{"status":"ready","message":"缺少缓存标志","examples":[]}"#,
            #"{"status":7,"message":"类型错误","examples":[],"cached":false}"#,
            #"{"status":"ready","message":"类型错误","examples":[],"cached":"false"}"#,
            #"{"status":"ready","message":"缺少译文","examples":[{"text":"Run."}],"cached":false}"#,
            #"{"status":"ready","message":"缺少原文","examples":[{"translation":"跑。"}],"cached":false}"#,
            #"{"status":"ready","message":"原文类型错误","examples":[{"text":7,"translation":"跑。"}],"cached":false}"#,
            #"{"status":"ready","message":"译文类型错误","examples":[{"text":"Run.","translation":null}],"cached":false}"#
        ]
        for body in bodies {
            let harness = try NetworkTestHarness { _ in MockHTTPResponse(chunks: [Data(body.utf8)]) }
            do {
                _ = try await examplesTestService(harness).generate(target: .word(id: "7"))
                XCTFail("无效生成响应应解码失败：\(body)")
            } catch APIError.decoding(let underlying) {
                XCTAssertTrue(underlying is DecodingError)
            }
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testSessionSwitchRejectsOldCapabilityAndBothGenerationSourcesBeforeNetwork() async throws {
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in
            XCTFail("旧会话的服务不得借用新会话发送请求")
            return MockHTTPResponse()
        }
        let service = examplesTestService(harness, context: context)
        // 服务创建时绑定会话；推进代次模拟退出后重新登录，不依赖真实账号或凭据。
        context.advance()
        do {
            _ = try await service.capability()
            XCTFail("旧会话的能力查询应取消")
        } catch is CancellationError { }
        let targets: [ExamplesTarget] = [
            .word(id: "7"),
            .sentence(lessonId: "8", contentVersion: 1, sentenceIndex: 0)
        ]
        for target in targets {
            do {
                _ = try await service.generate(target: target)
                XCTFail("旧会话的生成请求应取消")
            } catch is CancellationError { }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testSessionSwitchDuringRequestRejectsLateCapabilityAndGenerationResponses() async throws {
        for capabilityRequest in [true, false] {
            let context = SessionContext()
            let harness = try NetworkTestHarness { _ in
                // 处理器被调用说明请求已经发出；此时切换会话，再交回成功响应。
                // 这样能稳定模拟迟到响应，不需要 sleep，也没有依赖执行速度的竞争条件。
                context.advance()
                let body = capabilityRequest
                    ? #"{"configured":true,"examplesAvailable":true,"message":"可用"}"#
                    : examplesReadyServiceFixture
                return MockHTTPResponse(chunks: [Data(body.utf8)])
            }
            let service = examplesTestService(harness, context: context)
            do {
                if capabilityRequest { _ = try await service.capability() }
                else { _ = try await service.generate(target: .word(id: "7")) }
                XCTFail("换账号后不能接收旧请求的成功结果，能力查询：\(capabilityRequest)")
            } catch is CancellationError { }
            XCTAssertEqual(harness.requests.count, 1)
        }
    }
}

/// 为服务测试和同模块的模型测试提供相同的隔离配置；这里的 token 只是测试占位符。
/// harness 地址以 /api/v1 结尾，而 ExamplesService 自带此路径前缀，所以移除两级得到 origin。
/// 使用独立通知中心，避免测试里的 401 通知影响其他测试或应用状态。
@MainActor
func examplesTestService(_ harness: NetworkTestHarness, context: SessionContext = SessionContext()) -> ExamplesService {
    ExamplesService(client: APIClient(
        tokenStore: InMemoryTokenStore(token: "examples-test-token"),
        session: harness.session,
        baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
        notificationCenter: NotificationCenter(), sessionContext: context
    ))
}

/// 路径和请求体测试只需一份合法响应；详细字段解码由独立测试负责，便于定位失败原因。
private let examplesReadyServiceFixture = #"{"status":"ready","message":"例句已就绪","examples":[],"cached":false}"#
