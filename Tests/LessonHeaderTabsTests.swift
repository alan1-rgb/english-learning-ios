import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 使用页头实际持有的 Binding 验证双向同步；账号偏好采用隔离存储，不接触真实用户数据。
@MainActor
final class LessonHeaderTabsTests: XCTestCase {
    func testHeaderUsesThreeLanguageModesAndKeepsBlindOverrideBinding() async throws {
        let preferences = try makePreferences()
        let model = try await makeLoadedModel()
        let navigation = LessonNavigationModel(lessonId: model.lessonId, courseId: "7", service: try makeService())
        var blindOverride = true
        let header = LessonHeaderView(model: model, preferences: preferences, navigation: navigation,
                                      courseTitle: "课程名", openPractice: {}, openPrevious: {}, openNext: {},
                                      blindMode: Binding(get: { blindOverride }, set: { blindOverride = $0 }),
                                      undoCompletion: {})
        XCTAssertEqual(LessonReadingLanguage.allCases, [.bilingual, .english, .translation])
        XCTAssertEqual(header.subtitle, "课程名", "目录尚未就绪时不编造课次")
        header.cycleLanguage()
        XCTAssertEqual(preferences.lessonLanguage, .english)
        header.cycleLanguage()
        XCTAssertEqual(preferences.lessonLanguage, .translation)
        header.cycleLanguage()
        XCTAssertEqual(preferences.lessonLanguage, .bilingual)
        preferences.lessonLanguage = .translation
        XCTAssertTrue(preferences.showTranslation)
        preferences.showTranslation = false
        XCTAssertEqual(preferences.lessonLanguage, .english)
        XCTAssertTrue(header.$blindMode.wrappedValue)
        header.$blindMode.wrappedValue = false
        XCTAssertFalse(blindOverride, "专项盲听入口写回本次覆盖状态")
        XCTAssertFalse(preferences.blindMode, "专项入口不污染账号偏好")
    }

    func testSpeedPanelKeepsFiveAccountSyncedRates() async throws {
        let preferences = try makePreferences()
        let model = try await makeLoadedModel()
        let panels = LessonReaderPanels()
        XCTAssertEqual(LessonSpeedOptions.rates, [0.75, 1, 1.25, 1.5, 2])
        panels.active = .speed
        XCTAssertEqual(panels.title, "朗读倍速")
        XCTAssertEqual(preferences.readingSpeed, 1)
        model.deactivate()
    }

    func testCompletionCanBeMarkedAndUndoneWithoutReplacingCurrentPosition() async throws {
        var stored: LessonProgress?
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/progress") == true {
                stored = try JSONDecoder().decode(LessonProgress.self, from: requestBodyData(request))
                return MockHTTPResponse(chunks: [try JSONEncoder().encode(stored!)])
            }
            if request.url?.path.hasSuffix("/media") == true { return MockHTTPResponse(statusCode: 204) }
            return MockHTTPResponse(chunks: [Data(#"{"id":"10","courseId":"7","title":"课文","version":1,"sentences":[{"text":"Hello.","translation":"你好。"}],"progress":null}"#.utf8)])
        }
        let service = lessonsTestService(harness)
        let model = LessonModel(lessonId: "10", service: service)
        addTeardownBlock { @MainActor in
            model.deactivate()
            await service.progressSaver(lessonId: "10").flush()
            withExtendedLifetime(harness) {}
        }
        await model.activate()
        model.selectSentence(0)
        await model.markCompleted(true)
        XCTAssertTrue(model.completed)
        XCTAssertTrue(model.showsCompletionUndo)
        XCTAssertNotNil(model.completedAt)
        XCTAssertEqual(stored?.completed, true)
        let markedPosition = stored?.positionMs
        await model.markCompleted(false)
        XCTAssertFalse(model.completed)
        XCTAssertFalse(model.showsCompletionUndo)
        XCTAssertNil(model.completedAt)
        XCTAssertEqual(stored?.completed, false)
        XCTAssertEqual(stored?.positionMs, markedPosition, "撤销保留操作当下位置")
    }

    func testHeaderLongTitleWrapsAtPhoneWidths() async throws {
        let preferences = try makePreferences()
        let shortModel = try await makeLoadedModel(title: "课文")
        let longModel = try await makeLoadedModel(title: String(repeating: "A very long lesson title ", count: 10))
        let shortNavigation = LessonNavigationModel(lessonId: shortModel.lessonId, courseId: "7", service: try makeService())
        let longNavigation = LessonNavigationModel(lessonId: longModel.lessonId, courseId: "7", service: try makeService())
        for typeSize in [DynamicTypeSize.large, .accessibility3] {
            let short = UIHostingController(rootView:
                LessonHeaderView(model: shortModel, preferences: preferences, navigation: shortNavigation,
                                 courseTitle: "课程", openPractice: {}, openPrevious: {}, openNext: {},
                                 blindMode: .constant(false), undoCompletion: {})
                    .dynamicTypeSize(typeSize).fixedSize(horizontal: false, vertical: true))
            let long = UIHostingController(rootView:
                LessonHeaderView(model: longModel, preferences: preferences, navigation: longNavigation,
                                 courseTitle: "课程", openPractice: {}, openPrevious: {}, openNext: {},
                                 blindMode: .constant(false), undoCompletion: {})
                    .dynamicTypeSize(typeSize).fixedSize(horizontal: false, vertical: true))
            for width in [CGFloat(320), 375, 430] {
                let constraint = CGSize(width: width, height: 10_000)
                let shortSize = short.sizeThatFits(in: constraint)
                let longSize = long.sizeThatFits(in: constraint)
                XCTAssertLessThanOrEqual(longSize.width, width + 1)
                XCTAssertGreaterThanOrEqual(shortSize.height, 52)
                XCTAssertGreaterThan(longSize.height, shortSize.height, "真实长标题应自然换行")
            }
        }
    }

    func testSpeakingSheetSelectionAndClosePreserveReaderPosition() async throws {
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/progress") == true { return MockHTTPResponse(statusCode: 204) }
            if request.url?.path.hasSuffix("/media") == true { return MockHTTPResponse(statusCode: 204) }
            return MockHTTPResponse(chunks: [Data(#"{"id":"10","courseId":"7","title":"课文","version":1,"sentences":[{"text":"First.","translation":"第一句。"},{"text":"Second.","translation":"第二句。"},{"text":"Third.","translation":"第三句。"}],"progress":{"contentVersion":1,"sentenceIndex":0,"positionMs":0,"completed":false}}"#.utf8)])
        }
        let service = lessonsTestService(harness)
        let model = LessonModel(lessonId: "10", service: service)
        addTeardownBlock { @MainActor in
            model.deactivate()
            await service.progressSaver(lessonId: "10").flush()
            withExtendedLifetime(harness) {}
        }
        await model.activate()
        let lesson = try XCTUnwrap(model.lesson)
        let readerIndex = model.currentSentenceIndex
        let readerHighlight = model.highlightedSentenceIndex
        let readerPosition = model.positionMs
        // 从另一句打开跟读，再在半屏内部切句；正文滚动由高亮驱动，这三个字段必须保持不变。
        model.openSpeaking(1)
        XCTAssertEqual(model.speaking.target?.sentenceIndex, 1)
        model.speaking.select(SpeakingTarget(contentVersion: lesson.version, sentenceIndex: 2, text: "Third."))
        model.speaking.close()
        XCTAssertEqual(model.currentSentenceIndex, readerIndex)
        XCTAssertEqual(model.highlightedSentenceIndex, readerHighlight)
        XCTAssertEqual(model.positionMs, readerPosition)
        XCTAssertFalse(model.audio.isPlaying)
        XCTAssertFalse(model.reading.isReading)
    }

    func testOpeningSpeakingWhileTTSIsPlayingPreservesHighlight() async throws {
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/progress") == true { return MockHTTPResponse(statusCode: 204) }
            if request.url?.path.hasSuffix("/media") == true { return MockHTTPResponse(statusCode: 204) }
            return MockHTTPResponse(chunks: [Data(#"{"id":"10","courseId":"7","title":"课文","version":1,"sentences":[{"text":"First.","translation":"第一句。"},{"text":"Second.","translation":"第二句。"}],"progress":null}"#.utf8)])
        }
        let reading = TTSReadingModel(status: { true }, prepare: { _, started, _, _ in
            SpeakingSheetReadingGroup(started: started)
        })
        let service = lessonsTestService(harness)
        let model = LessonModel(lessonId: "10", service: service, reading: reading)
        addTeardownBlock { @MainActor in
            model.deactivate()
            await service.progressSaver(lessonId: "10").flush()
            withExtendedLifetime(harness) {}
        }
        await model.activate()
        await reading.refreshCapability()
        // 使用真正的 TTS 队列和 started 回调制造正在朗读的状态，只有最后音频句柄是替身。
        reading.read(sentences: [(index: 0, text: "First.")], lookAhead: false)
        XCTAssertTrue(reading.isReading)
        XCTAssertEqual(model.highlightedSentenceIndex, 0)
        model.openSpeaking(1)
        XCTAssertFalse(reading.isReading)
        XCTAssertEqual(model.highlightedSentenceIndex, 0, "stop 发出的 nil 不能抹掉正文高亮")
        // 原音频若在暂停时又送来一次采样，也不能改写已冻结的正文索引与位置。
        model.updatePlaybackPosition(900)
        model.speaking.close()
        XCTAssertEqual(model.highlightedSentenceIndex, 0)
        XCTAssertEqual(model.currentSentenceIndex, 0)
        XCTAssertEqual(model.positionMs, 0)
    }

    func testAllFourTabsSwitchWithinTheExpandedSentence() {
        var state = LessonSentenceActionState()
        var closes = 0
        state.toggleSentence(7, closeContent: { closes += 1 })
        XCTAssertEqual(state.expandedIndex, 7)
        XCTAssertEqual(state.selectedTab, .examples)
        XCTAssertEqual(LessonSentenceActionTab.allCases, [.examples, .dictation, .speaking, .explanation])
        for tab in [LessonSentenceActionTab.dictation, .speaking, .explanation, .examples] {
            let before = closes
            state.select(tab, closeContent: { closes += 1 })
            XCTAssertEqual(state.selectedTab, tab)
            XCTAssertEqual(state.expandedIndex, 7, "切 Tab 不能错用其他句子的索引")
            XCTAssertEqual(closes, before + 1, "离开旧内容时必须执行清理")
        }
    }

    func testSelectingCurrentTabDoesNotInterruptItsContent() {
        var state = LessonSentenceActionState()
        state.toggleSentence(0, closeContent: {})
        state.select(.speaking, closeContent: {})
        state.select(.speaking, closeContent: { XCTFail("重复点按不能停止当前录音或清空结果") })
        XCTAssertEqual(state.selectedTab, .speaking)
        XCTAssertEqual(state.expandedIndex, 0)
    }

    func testSwitchSentenceAndCollapseResetTabAndCloseContent() {
        var state = LessonSentenceActionState()
        var closes = 0
        state.toggleSentence(0, closeContent: { closes += 1 })
        state.select(.explanation, closeContent: { closes += 1 })
        state.toggleSentence(1, closeContent: { closes += 1 })
        XCTAssertEqual(state.expandedIndex, 1)
        XCTAssertEqual(state.selectedTab, .examples)
        XCTAssertEqual(closes, 3)
        state.toggleSentence(1, closeContent: { closes += 1 })
        XCTAssertNil(state.expandedIndex)
        XCTAssertEqual(closes, 4)
        state.select(.dictation, closeContent: { XCTFail("已收起时不应切换内容") })
        XCTAssertEqual(state.selectedTab, .examples)
    }

    func testLanguageOrVersionResetClosesExpandedTab() {
        var state = LessonSentenceActionState()
        state.toggleSentence(3, closeContent: {})
        state.select(.speaking, closeContent: {})
        var didClose = false
        // 页面在语言、课文 ID 或内容版本改变时调用同一 close 方法。
        state.close(closeContent: { didClose = true })
        XCTAssertTrue(didClose)
        XCTAssertNil(state.expandedIndex)
        XCTAssertEqual(state.selectedTab, .examples)
    }

    /// 页头现在从 model.lesson 读取真实课名，所以通过隔离网络替身正常加载模型。
    /// 不直接篡改模型的 private(set) 字段；清理时等进度队列结束，再释放测试会话。
    private func makeLoadedModel(title: String = "课文", version: Int = 1,
                                 sentences: [String] = ["Hello."]) async throws -> LessonModel {
        let payload = try JSONSerialization.data(withJSONObject: [
            "id": "10", "courseId": "7", "title": title, "version": version,
            "sentences": sentences.map { ["text": $0, "translation": "译文"] },
            "progress": NSNull()
        ])
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/progress") == true { return MockHTTPResponse(statusCode: 204) }
            if request.url?.path.hasSuffix("/media") == true { return MockHTTPResponse(statusCode: 204) }
            return MockHTTPResponse(chunks: [payload])
        }
        let service = lessonsTestService(harness)
        let model = LessonModel(lessonId: "10", service: service)
        addTeardownBlock { @MainActor in
            model.deactivate()
            await service.progressSaver(lessonId: "10").flush()
            withExtendedLifetime(harness) {}
        }
        await model.activate()
        _ = try XCTUnwrap(model.lesson)
        return model
    }

    private func makeService() throws -> LessonsService {
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: 204) }
        return lessonsTestService(harness)
    }

    private func makePreferences() throws -> TTSReadingPreferences {
        let name = "LessonHeaderTabsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return TTSReadingPreferences(defaults: defaults, origin: "https://header.example.invalid")
    }
}

/// 不发出声音的句柄：队列调用 play 时同步发出 started，让生产模型走真实高亮回调。
@MainActor
private final class SpeakingSheetReadingGroup: TTSPlaybackGroup {
    let started: () -> Void
    init(started: @escaping () -> Void) { self.started = started }
    func play() { started() }
    func dispose() {}
}
