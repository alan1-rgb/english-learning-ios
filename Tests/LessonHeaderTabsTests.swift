import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 使用页头实际持有的 Binding 验证双向同步；账号偏好采用隔离存储，不接触真实用户数据。
@MainActor
final class LessonHeaderTabsTests: XCTestCase {
    func testHeaderReadsAndWritesTheSamePreferencesAsSettings() async throws {
        let preferences = try makePreferences()
        let model = try await makeLoadedModel()
        let header = LessonHeaderView(model: model, preferences: preferences, comfortable: .constant(false),
                                      openDictation: {}, openOptions: {}, onCompleted: {})
        let blind = header.$preferences.blindMode
        for enabled in [false, true] {
            // 设置页与页头观察同一对象；已有 Binding 必须立即读到外部修改。
            preferences.blindMode = enabled
            XCTAssertEqual(blind.wrappedValue, enabled)
            blind.wrappedValue.toggle()
            XCTAssertEqual(preferences.blindMode, !enabled)
        }
        let language = header.$preferences.lessonLanguage
        let cases: [(LessonReadingLanguage, String)] = [
            (.bilingual, "双语"), (.english, "英文"), (.translation, "仅译文")
        ]
        for (value, title) in cases {
            language.wrappedValue = value
            XCTAssertEqual(preferences.lessonLanguage, value)
            XCTAssertEqual(header.languageTitle, title)
            preferences.lessonLanguage = .bilingual
            XCTAssertEqual(language.wrappedValue, .bilingual)
        }
    }

    func testLanguageMenuKeepsThreeModesAndTranslationMapping() async throws {
        let preferences = try makePreferences()
        let model = try await makeLoadedModel()
        let header = LessonHeaderView(model: model, preferences: preferences, comfortable: .constant(false),
                                      openDictation: {}, openOptions: {}, onCompleted: {})
        XCTAssertEqual(LessonReadingLanguage.allCases, [.bilingual, .english, .translation])
        header.$preferences.lessonLanguage.wrappedValue = .translation
        XCTAssertTrue(preferences.showTranslation)
        // 面板沿用旧映射：对“仅译文”重复开启译文不会悄悄改成双语。
        preferences.showTranslation = true
        XCTAssertEqual(header.$preferences.lessonLanguage.wrappedValue, .translation)
        preferences.showTranslation = false
        XCTAssertEqual(header.languageTitle, "英文")
        preferences.showTranslation = true
        XCTAssertEqual(header.languageTitle, "双语")
        XCTAssertFalse(preferences.largeText)
        XCTAssertTrue(preferences.autoNext)
        XCTAssertFalse(preferences.blindMode)
    }

    func testComfortableAndBlindModeDoNotRewriteOtherPreferences() async throws {
        let preferences = try makePreferences()
        let model = try await makeLoadedModel()
        var comfortable = false
        let header = LessonHeaderView(model: model, preferences: preferences,
                                      comfortable: Binding(get: { comfortable }, set: { comfortable = $0 }),
                                      openDictation: {}, openOptions: {}, onCompleted: {})
        preferences.lessonLanguage = .translation
        preferences.autoNext = false
        header.$preferences.blindMode.wrappedValue = true
        header.$comfortable.wrappedValue = true
        XCTAssertTrue(comfortable)
        XCTAssertFalse(preferences.largeText, "舒适排版不能代替账号的大字号偏好")
        preferences.largeText = true
        comfortable = false
        XCTAssertFalse(header.comfortable, "面板修改外部 Binding 后页头必须同步")
        header.$preferences.blindMode.wrappedValue = false
        XCTAssertTrue(preferences.largeText)
        XCTAssertFalse(preferences.blindMode)
        XCTAssertEqual(preferences.lessonLanguage, .translation)
        XCTAssertFalse(preferences.autoNext)
    }

    func testDictationAllowsBlindModeButKeepsContentRestrictions() async throws {
        let preferences = try makePreferences()
        preferences.blindMode = true
        // 盲听不再禁用听写；空课及超出服务支持范围的版本仍不能进入。
        for (version, sentences, expected) in [(1, ["Hello."], true), (100, ["Hello."], true),
                                                (101, ["Hello."], false), (0, ["Hello."], false),
                                                (1, [String](), false)] {
            let model = try await makeLoadedModel(version: version, sentences: sentences)
            let header = LessonHeaderView(model: model, preferences: preferences, comfortable: .constant(false),
                                          openDictation: {}, openOptions: {}, onCompleted: {})
            XCTAssertEqual(header.dictationAvailable, expected)
        }
    }

    func testBlindPickerHidesOriginalAndSubmitsOnlyWhileOpen() async throws {
        let preferences = try makePreferences()
        let model = try await makeLoadedModel(sentences: ["First.", "Second."])
        let panels = LessonReaderPanels()
        let options = LessonReaderOptions(model: model, audio: model.audio, preferences: preferences,
                                          comfortable: .constant(false), panels: panels,
                                          lesson: try XCTUnwrap(model.lesson), loopChanged: { _ in }, settings: {})
        XCTAssertEqual(LessonReaderOptions.rates, [0.75, 1, 1.25, 1.5, 2])
        panels.active = .sentences
        XCTAssertEqual(options.sentenceDetail(1), "Second.")
        preferences.blindMode = true
        XCTAssertNil(options.sentenceDetail(1))
        // 取消和过期回调均不写位置。只有有效句被确认后才收起列表。
        panels.close(model: model)
        options.chooseSentence(1)
        XCTAssertEqual(model.currentSentenceIndex, 0)
        panels.active = .sentences
        options.chooseSentence(2)
        XCTAssertEqual(panels.active, .sentences)
        options.chooseSentence(1)
        XCTAssertEqual(model.currentSentenceIndex, 1)
        XCTAssertNil(panels.active)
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
        _ = try XCTUnwrap(model.lesson)
        var completions = 0
        let header = LessonHeaderView(model: model, preferences: try makePreferences(), comfortable: .constant(false),
                                      openDictation: {}, openOptions: {}, onCompleted: { completions += 1 })
        XCTAssertEqual(header.completionTitle, "完成")
        XCTAssertTrue(header.completionAvailable)
        await header.completeManually()
        // 模型先乐观更新 completed；网络失败不能通知父页面展示成功 toast。
        XCTAssertTrue(model.completed)
        XCTAssertNotNil(model.completionErrorMessage)
        XCTAssertEqual(header.completionTitle, "重试保存")
        XCTAssertTrue(header.completionAvailable)
        XCTAssertEqual(completions, 0)
        await header.completeManually()
        XCTAssertNil(model.completionErrorMessage)
        XCTAssertEqual(header.completionTitle, "已完成")
        XCTAssertFalse(header.completionAvailable)
        XCTAssertEqual(completions, 1)
        // 完成为单向操作；成功后重复调用既不再次保存，也不重复发出提示。
        await header.completeManually()
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(attempts, 2)
        model.deactivate()
    }

    func testHeaderLongTitleWrapsAtPhoneWidthsAndAccessibilitySizes() async throws {
        let preferences = try makePreferences()
        let shortModel = try await makeLoadedModel(title: "课文")
        let longModel = try await makeLoadedModel(title: String(repeating: "A very long lesson title ", count: 10))
        // 页头现在直接使用整个页面宽度；12pt 内边距由组件自己负责。
        // 长标题应增加高度，而不是沿用旧版两行总高度上限把标题截断。
        for typeSize in [DynamicTypeSize.large, .accessibility3] {
            let short = UIHostingController(rootView:
                LessonHeaderView(model: shortModel, preferences: preferences, comfortable: .constant(false),
                                 openDictation: {}, openOptions: {}, onCompleted: {})
                    .dynamicTypeSize(typeSize).fixedSize(horizontal: false, vertical: true))
            let long = UIHostingController(rootView:
                LessonHeaderView(model: longModel, preferences: preferences, comfortable: .constant(false),
                                 openDictation: {}, openOptions: {}, onCompleted: {})
                    .dynamicTypeSize(typeSize).fixedSize(horizontal: false, vertical: true))
            var previousHeight: CGFloat?
            for width in [CGFloat(320), 375, 430] {
                let constraint = CGSize(width: width, height: 10_000)
                let shortSize = short.sizeThatFits(in: constraint)
                let longSize = long.sizeThatFits(in: constraint)
                XCTAssertLessThanOrEqual(longSize.width, width + 1)
                XCTAssertGreaterThanOrEqual(shortSize.height, 92, "导航至少48pt，工具至少44pt")
                XCTAssertGreaterThan(longSize.height, shortSize.height + 20, "真实长课名必须完整换行")
                if let previousHeight = previousHeight {
                    XCTAssertLessThanOrEqual(longSize.height, previousHeight + 1, "加宽后不应产生更多行")
                }
                previousHeight = longSize.height
            }
        }
    }

    func testToolFlowWrapsInOrderAndIncludesTallestItemInEachRow() {
        let layout = LessonHeaderFlowLayout(spacing: 4)
        // 用不同宽高模拟语言、听写、盲听、舒适、完成；检查边界刚好放满与下一项换行。
        let sizes = [CGSize(width: 60, height: 44), CGSize(width: 44, height: 52),
                     CGSize(width: 80, height: 44), CGSize(width: 44, height: 44),
                     CGSize(width: 60, height: 44)]
        let narrow = layout.arrangement(sizes: sizes, width: 108)
        XCTAssertEqual(narrow.origins, [CGPoint(x: 0, y: 0), CGPoint(x: 64, y: 0),
                                       CGPoint(x: 0, y: 56), CGPoint(x: 0, y: 104),
                                       CGPoint(x: 48, y: 104)])
        XCTAssertEqual(narrow.size, CGSize(width: 108, height: 148))
        let wide = layout.arrangement(sizes: sizes, width: 400)
        XCTAssertEqual(wide.origins, [CGPoint(x: 0, y: 0), CGPoint(x: 64, y: 0),
                                     CGPoint(x: 112, y: 0), CGPoint(x: 196, y: 0),
                                     CGPoint(x: 244, y: 0)])
        XCTAssertEqual(wide.size, CGSize(width: 400, height: 52))
        XCTAssertEqual(layout.arrangement(sizes: [], width: 320).size.height, 0)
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
