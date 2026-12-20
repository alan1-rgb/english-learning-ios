import Foundation
import XCTest
@testable import EnglishLearning

/// 验证练习中心「逐句听写」会话缓存规则：
/// - 非法句数、越界句号或非法正文版本必须立刻拒绝，不能悄悄落回第 1 句；
/// - 返回练习中心再进同一句时保留草稿；
/// - 有待确认的提交请求时，既不能被重新阅读清掉，也不能被另一篇课文覆盖。
@MainActor
final class PracticeDictationSessionTests: XCTestCase {
    func testPrepareRejectsEmptySentencesOutOfRangeIndexAndInvalidVersions() throws {
        let harness = try NetworkTestHarness { request in
            XCTFail("纯本地校验不应发出网络请求：\(request)")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = lessonsTestService(harness)
        let session = PracticeDictationSession()

        // 情况 1：课文没有任何句子，索引 0 不存在。
        let emptyLesson = LessonDetail(id: "10", courseId: "2", title: "空课文", version: 1,
                                       sentences: [], progress: nil)
        assertInvalidResponse { try session.prepare(emptyLesson, service: service) }

        // 情况 2：后端听写接口只接受 0...199 的句号；即使正文有 201 句且进度停在第 200 句，也必须拒绝。
        let manySentences = (0..<201).map {
            LessonSentence(text: "Line \($0).", translation: "第 \($0) 句", startMs: nil, endMs: nil)
        }
        let progressAt200 = LessonProgress(contentVersion: 1, sentenceIndex: 200, positionMs: 0, completed: false)
        let tooManyLesson = LessonDetail(id: "10", courseId: "2", title: "超长课文", version: 1,
                                         sentences: manySentences, progress: progressAt200)
        assertInvalidResponse { try session.prepare(tooManyLesson, service: service) }

        // 情况 3：版本号超出 1...100 合法区间（0 和 101）都必须拒绝。
        for invalidVersion in [0, 101] {
            let invalidVersionLesson = dictationTestLesson(version: invalidVersion)
            assertInvalidResponse { try session.prepare(invalidVersionLesson, service: service) }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testPrepareReusesDraftForSameLessonVersionAndSentenceAndRebuildsOnSentenceChange() throws {
        let harness = try NetworkTestHarness { request in
            XCTFail("准备草稿本身不应触发网络请求：\(request)")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = lessonsTestService(harness)
        let session = PracticeDictationSession()

        // 初次打开第 2 句（0-based 索引 1），用户输入一半草稿。
        let lessonAtSecond = makeLesson(id: "10", version: 3, sentenceIndex: 1)
        let first = try session.prepare(lessonAtSecond, service: service)
        XCTAssertEqual(first.sentenceIndex, 1)
        first.updateAnswer("Good morn")

        // 返回练习中心再重新进入同一课、同一版本、同一句，应复用同一个模型实例并保留草稿。
        let reused = try session.prepare(lessonAtSecond, service: service)
        XCTAssertTrue(first === reused, "同课同版本同句应复用原模型，不能丢掉未提交草稿")
        XCTAssertEqual(reused.answer, "Good morn")

        // 空闲状态下，若服务端最新进度已经切到第 1 句（索引 0），则应创建新模型切到新句。
        let lessonAtFirst = makeLesson(id: "10", version: 3, sentenceIndex: 0)
        let rebuilt = try session.prepare(lessonAtFirst, service: service)
        XCTAssertFalse(first === rebuilt, "空闲时切换到其他句子应重新准备对应句子的模型")
        XCTAssertEqual(rebuilt.sentenceIndex, 0)
        XCTAssertEqual(rebuilt.answer, "")
    }

    func testPendingSubmissionProtectsSameLessonBlocksSwitchingAndSurvivesReset() async throws {
        let counter = DictationRequestCounter()
        let harness = try NetworkTestHarness { request in
            // 提交成功后 DictationModel 会自动发 GET 刷新汇总和历史，这里为刷新请求返回最小合法响应。
            guard request.httpMethod == "POST" else {
                if request.url?.path == "/api/v1/me/listening/summary" {
                    return MockHTTPResponse(chunks: [Data(#"{"firstAttempts":1,"firstCorrect":1,"retries":0}"#.utf8)])
                }
                return MockHTTPResponse(chunks: [Data("[]".utf8)])
            }
            // 第一次提交模拟 503 失败，让模型留下 pending 状态（canSelect == false）；第二次恢复 200。
            if counter.next() == 1 {
                return MockHTTPResponse(statusCode: 503)
            }
            return MockHTTPResponse(chunks: [try dictationAttemptData(version: 3, index: 1, answer: "Good morning.")])
        }
        let service = lessonsTestService(harness)
        let session = PracticeDictationSession()

        let lessonSentence1 = makeLesson(id: "10", version: 3, sentenceIndex: 1)
        let model = try session.prepare(lessonSentence1, service: service)
        model.updateAnswer("Good morning.")
        await model.submit()
        XCTAssertFalse(model.canSelect, "提交失败留有待确认请求时，应锁定切换")
        XCTAssertNotNil(model.pending)

        // 1. 同一课文同一版本，即使服务端进度变成了第 0 句，仍必须返回原模型保护未确认作答。
        let lessonSentence0 = makeLesson(id: "10", version: 3, sentenceIndex: 0)
        let kept = try session.prepare(lessonSentence0, service: service)
        XCTAssertTrue(kept === model, "有待确认请求时，同课同版本必须继续返回原模型")
        XCTAssertEqual(kept.sentenceIndex, 1)

        // 2. 尝试切到另一篇课文或同一课的新版本时，必须拒绝覆盖待确认请求。
        let otherLesson = makeLesson(id: "20", version: 3, sentenceIndex: 0)
        assertInvalidResponse { try session.prepare(otherLesson, service: service) }
        let newerVersion = makeLesson(id: "10", version: 4, sentenceIndex: 1)
        assertInvalidResponse { try session.prepare(newerVersion, service: service) }

        // 3. 重新阅读触发 resetDraftForReading() 时，也不能清掉待确认请求。
        session.resetDraftForReading()
        let afterReset = try session.prepare(lessonSentence0, service: service)
        XCTAssertTrue(afterReset === model, "待确认提交不能被重新阅读清除")

        // 4. 重试提交成功后，两次 POST 复用同一个幂等键，且锁定解除。
        await afterReset.submit()
        XCTAssertTrue(afterReset.canSelect)
        XCTAssertNil(afterReset.pending)
        let posts = harness.requests.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(posts.count, 2)
        XCTAssertEqual(posts[0].value(forHTTPHeaderField: "Idempotency-Key"),
                       posts[1].value(forHTTPHeaderField: "Idempotency-Key"))
    }

    func testResetDraftForReadingClearsIdleDraft() throws {
        let harness = try NetworkTestHarness { request in
            XCTFail("空闲清草稿不应发出网络请求：\(request)")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = lessonsTestService(harness)
        let session = PracticeDictationSession()

        let lesson = makeLesson(id: "10", version: 3, sentenceIndex: 0)
        let first = try session.prepare(lesson, service: service)
        first.updateAnswer("Hello")
        XCTAssertTrue(first.canSelect)

        // 用户回到阅读页重读课文，空闲草稿应被清理，再次进入听写时得到空白草稿。
        session.resetDraftForReading()
        let fresh = try session.prepare(lesson, service: service)
        XCTAssertFalse(first === fresh)
        XCTAssertEqual(fresh.answer, "")
    }

    private func makeLesson(id: String, version: Int, sentenceIndex: Int) -> LessonDetail {
        let sentences = [
            LessonSentence(text: "Hello, world!", translation: "你好，世界！", startMs: 100, endMs: 500),
            LessonSentence(text: "Good morning.", translation: "早上好。", startMs: 700, endMs: 1_000)
        ]
        let progress = LessonProgress(contentVersion: version, sentenceIndex: sentenceIndex,
                                      positionMs: 0, completed: false)
        return LessonDetail(id: id, courseId: "2", title: "听写测试课文 \(id)", version: version,
                            sentences: sentences, progress: progress)
    }

    private func assertInvalidResponse(_ block: () throws -> DictationModel,
                                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try block(), file: file, line: line) { error in
            guard case APIError.invalidResponse = error else {
                XCTFail("期望抛出 APIError.invalidResponse，实际得到：\(error)", file: file, line: line)
                return
            }
        }
    }
}
