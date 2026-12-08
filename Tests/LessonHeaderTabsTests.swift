import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 使用生产工具栏的 Binding 验证双向同步；不复制一份测试用开关，也不接触真实账号偏好。
@MainActor
final class LessonHeaderTabsTests: XCTestCase {
    func testHeaderChipsReadAndWriteTheSamePreferencesAsSettings() throws {
        let preferences = try makePreferences()
        let tools = LessonHeaderTools(preferences: preferences, dictationAvailable: true, openDictation: {})
        // 明确列出预期字段，不能用生产枚举的 keyPath 来验证它自己，否则接错字段也会通过。
        let cases: [(LessonPreferenceChip, ReferenceWritableKeyPath<TTSReadingPreferences, Bool>)] = [
            (.largeText, \.largeText), (.showTranslation, \.showTranslation),
            (.autoNext, \.autoNext), (.blindMode, \.blindMode)
        ]
        for (chip, keyPath) in cases {
            let binding = tools.binding(for: chip)
            for enabled in [false, true] {
                // 模拟设置页先改同一对象，已有 Binding 必须读到新状态，不能保存页面自己的副本。
                preferences[keyPath: keyPath] = enabled
                XCTAssertEqual(binding.wrappedValue, enabled, chip.rawValue)
                // 模拟头部点按，设置页所观察的原属性必须立即得到反向写入。
                binding.wrappedValue.toggle()
                XCTAssertEqual(preferences[keyPath: keyPath], !enabled, chip.rawValue)
            }
        }
    }

    func testTranslationChipAndLanguageMenuKeepThreeModeSemantics() throws {
        let preferences = try makePreferences()
        let tools = LessonHeaderTools(preferences: preferences, dictationAvailable: true, openDictation: {})
        let translation = tools.binding(for: .showTranslation)
        preferences.lessonLanguage = .translation
        XCTAssertTrue(translation.wrappedValue)
        // “仅译文”已开启译文；写回相同值不能误改成双语。
        translation.wrappedValue = true
        XCTAssertEqual(preferences.lessonLanguage, .translation)
        translation.wrappedValue = false
        XCTAssertEqual(preferences.lessonLanguage, .english)
        translation.wrappedValue = true
        XCTAssertEqual(preferences.lessonLanguage, .bilingual)
        preferences.lessonLanguage = .english
        XCTAssertFalse(translation.wrappedValue)
        XCTAssertFalse(tools.binding(for: .largeText).wrappedValue)
        XCTAssertTrue(tools.binding(for: .autoNext).wrappedValue)
        XCTAssertFalse(tools.binding(for: .blindMode).wrappedValue)
    }

    func testBlindAndLargeTextChipsDoNotRewriteLanguageOrAutoNext() throws {
        let preferences = try makePreferences()
        let tools = LessonHeaderTools(preferences: preferences, dictationAvailable: false, openDictation: {})
        preferences.lessonLanguage = .translation
        preferences.autoNext = false
        tools.binding(for: .blindMode).wrappedValue = true
        tools.binding(for: .largeText).wrappedValue = true
        tools.binding(for: .blindMode).wrappedValue = false
        XCTAssertTrue(preferences.largeText)
        XCTAssertFalse(preferences.blindMode)
        XCTAssertEqual(preferences.lessonLanguage, .translation)
        XCTAssertFalse(preferences.autoNext)
    }

    func testCompletionChipReportsFailedSaveBeforeLocalCompletedState() async throws {
        var attempts = 0
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/progress") == true {
                attempts += 1
                return MockHTTPResponse(statusCode: attempts == 1 ? 503 : 204)
            }
            if request.url?.path.hasSuffix("/media") == true { return MockHTTPResponse(statusCode: 204) }
            return MockHTTPResponse(chunks: [Data(#"{"id":"10","courseId":"7","title":"课文","version":1,"sentences":[{"text":"Hello.","translation":"你好。"}],"progress":null}"#.utf8)])
        }
        let service = lessonsTestService(harness)
        let model = LessonModel(lessonId: "10", service: service)
        // 退出会异步补存进度；测试结束前等待原队列完成，不能提前销毁其 URLSession。
        addTeardownBlock { @MainActor in
            model.deactivate()
            await service.progressSaver(lessonId: "10").flush()
            withExtendedLifetime(harness) {}
        }
        await model.activate()
        let lesson = try XCTUnwrap(model.lesson)
        let header = LessonHeaderView(model: model, preferences: try makePreferences(), lesson: lesson,
                                      courseTitle: "第一册", openDictation: {})
        XCTAssertEqual(header.completionTitle, "标记完成")
        await model.markCompleted()
        // 模型先乐观更新 completed；失败时可见标题和无障碍标签都应提示重试，不能误报已保存。
        XCTAssertTrue(model.completed)
        XCTAssertNotNil(model.completionErrorMessage)
        XCTAssertEqual(header.completionTitle, "重试保存")
        await model.markCompleted()
        XCTAssertNil(model.completionErrorMessage)
        XCTAssertEqual(header.completionTitle, "已完成")
        XCTAssertEqual(attempts, 2)
        model.deactivate()
    }

    func testHeaderLongTitleKeepsCompactHeightAtPhoneWidths() throws {
        let preferences = try makePreferences()
        let harness = try NetworkTestHarness { _ in
            XCTFail("头部布局测试不应发起网络请求")
            return MockHTTPResponse(statusCode: 500)
        }
        let model = LessonModel(lessonId: "10", service: lessonsTestService(harness))
        let lesson = LessonDetail(id: "10", courseId: "7",
                                  title: String(repeating: "A very long lesson title ", count: 10), version: 2,
                                  sentences: [LessonSentence(text: "Hello.", translation: "你好。", startMs: nil, endMs: nil)],
                                  progress: nil)
        let header = LessonHeaderView(model: model, preferences: preferences, lesson: lesson,
                                      courseTitle: "第一册：很长的课程版本说明", openDictation: {})
            .dynamicTypeSize(.large)
            .fixedSize(horizontal: false, vertical: true)
        let controller = UIHostingController(rootView: header)
        // 正文两侧各 24pt；在 320/375/430pt 手机宽度下测量真实 SwiftUI 布局的理想高度。
        // 这里验证组件尺寸，不声称已覆盖真机首屏句数、系统字号或导航滚动行为。
        for width in [CGFloat(272), 327, 382] {
            let size = controller.sizeThatFits(in: CGSize(width: width, height: 1_000))
            XCTAssertLessThanOrEqual(size.width, width + 1)
            XCTAssertGreaterThan(size.height, 44)
            XCTAssertLessThanOrEqual(size.height, 104, "标题和工具两行不应被长标题撑高")
        }
        XCTAssertTrue(harness.requests.isEmpty)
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
