import AVFoundation
import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import EnglishLearning

/// 挂载正式播放器读取每个控件的最终坐标；交互测试调用按钮实际使用的入口。
/// 网络与音频均为进程内夹具，不访问真实服务、不申请麦克风，也不生成 IPA。
@MainActor
final class LessonCompactPlayerTests: XCTestCase {
    func testAudioLoadingKeepsEveryControlGeometryAtPhoneWidthsInBothAppearances() async throws {
        let loading = expectation(description: "媒体查询保持加载中")
        let json = Self.lessonJSON
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/media") == true {
                loading.fulfill()
                return MockHTTPResponse(keepsConnectionOpen: true)
            }
            if request.url?.path.hasSuffix("/progress") == true { return MockHTTPResponse(statusCode: 204) }
            return MockHTTPResponse(chunks: [Data(json.utf8)])
        }
        let service = lessonsTestService(harness)
        let model = LessonModel(lessonId: "10", service: service)
        let navigation = LessonNavigationModel(lessonId: "10", courseId: "7", service: service)
        let controls = controls(model, navigation)
        let widths: [CGFloat] = [304, 359, 414]
        let schemes: [ColorScheme] = [.light, .dark]
        var before: [[String: CGRect]] = []
        for scheme in schemes {
            for width in widths { before.append(try await measure(controls, width: width, scheme: scheme)) }
        }
        // 激活仍在等待媒体响应，测试可在下载中读取同一生产布局。
        let activation = Task { await model.activate() }
        addTeardownBlock { @MainActor in
            model.deactivate()
            await activation.value
            await service.progressSaver(lessonId: "10").flush()
            withExtendedLifetime(harness) {}
        }
        await fulfillment(of: [loading], timeout: 3)
        XCTAssertTrue(model.isLoadingAudio)
        for (schemeIndex, scheme) in schemes.enumerated() {
            for (widthIndex, width) in widths.enumerated() {
                let frames = try await measure(controls, width: width, scheme: scheme)
                try assertGeometry(frames, width: width)
                let previous = before[schemeIndex * widths.count + widthIndex]
                // 句数字形宽度会随 0/0 → 1/3 改变；行、转圈占位及动作按钮不应移动。
                for name in Self.measuredNames where name != "sentenceCount" && name != "loadingSlot" {
                    let old = try XCTUnwrap(previous[name])
                    let new = try XCTUnwrap(frames[name])
                    XCTAssertEqual(new.minX, old.minX, accuracy: 1, name)
                    XCTAssertEqual(new.minY, old.minY, accuracy: 1, name)
                    XCTAssertEqual(new.width, old.width, accuracy: 1, name)
                    XCTAssertEqual(new.height, old.height, accuracy: 1, name)
                }
                XCTAssertEqual(frames["loadingSlot"]?.height, 16)
                XCTAssertFalse(controls.isEnabled(.playPause))
                XCTAssertFalse(controls.isEnabled(.loop))
                XCTAssertFalse(controls.isEnabled(.rate))
            }
        }
    }

    func testSentenceButtonsSliderAndVoiceOverSubmitOnceUsingOriginalIndices() async throws {
        let (model, navigation) = try await fixture()
        var opens = 0
        let controls = controls(model, navigation, showSentences: { opens += 1 })
        var selected: [Int] = []
        // 不去重：若同一索引被重复提交，也必须被这个计数器捕获。
        let observation = model.$currentSentenceIndex.dropFirst().sink { selected.append($0) }
        defer { observation.cancel() }
        controls.perform(.previousSentence)
        XCTAssertTrue(selected.isEmpty, "首句的上一句禁用，不能提交")
        controls.perform(.sentences)
        XCTAssertEqual(opens, 1)
        XCTAssertTrue(selected.isEmpty, "只打开列表不能选择句子")
        controls.perform(.nextSentence)
        XCTAssertEqual(selected, [1])
        XCTAssertEqual(model.highlightedSentenceIndex, 1)
        XCTAssertEqual(controls.sentenceCountText, "第 2 / 3 句")
        controls.adjustSentence(.increment)
        XCTAssertEqual(selected, [1, 2], "VoiceOver 一次调整只提交一次")
        controls.perform(.nextSentence)
        controls.adjustSentence(.increment)
        XCTAssertEqual(selected, [1, 2], "末句不回绕")
        controls.adjustSentence(.decrement)
        XCTAssertEqual(selected, [1, 2, 1])

        var draft = LessonSentenceSliderDraft()
        draft.begin(currentIndex: model.currentSentenceIndex)
        draft.update(2)
        draft.update(0)
        XCTAssertEqual(selected, [1, 2, 1], "拖动过程不触发模型选句")
        XCTAssertEqual(draft.position(currentIndex: 2), 0, "播放 tick 不能覆盖拖动草稿")
        let submit: (Int) -> Void = {
            LessonPlayerControls.selectSentence($0, model: model, lookAhead: false, autoNext: true)
        }
        draft.finish(enabled: true, count: 3, select: submit)
        draft.finish(enabled: true, count: 3, select: submit)
        XCTAssertEqual(selected, [1, 2, 1, 0], "抬手与重复结束回调合计只提交一次")
        XCTAssertEqual(draft.position(currentIndex: model.currentSentenceIndex), 0)
        XCTAssertEqual(model.highlightedSentenceIndex, 0)
        draft.begin(currentIndex: 0)
        draft.update(2)
        draft.cancel()
        draft.finish(enabled: true, count: 3, select: submit)
        XCTAssertEqual(selected.count, 4, "取消草稿不能提交")
        LessonPlayerControls.selectSentence(-1, model: model, lookAhead: false, autoNext: true)
        LessonPlayerControls.selectSentence(3, model: model, lookAhead: false, autoNext: true)
        XCTAssertEqual(selected.count, 4, "无效原始索引不能提交")
    }

    func testEmptySingleAndDisabledSliderNeverSubmit() async throws {
        for count in [0, 1] {
            let json = Self.lessonJSON.replacingOccurrences(of: Self.sentencesJSON,
                                                            with: count == 0 ? "[]" : #"[{"text":"Only","translation":"唯一一句"}]"#)
            let (model, navigation) = try await fixture(json: json)
            let controls = controls(model, navigation)
            XCTAssertFalse(controls.isEnabled(.previousSentence))
            XCTAssertFalse(controls.isEnabled(.nextSentence))
            XCTAssertEqual(controls.isEnabled(.sentences), count == 1)
            XCTAssertEqual(controls.sentenceCountText, count == 0 ? "第 0 / 0 句" : "第 1 / 1 句")
            try assertGeometry(try await measure(controls, width: 304, scheme: .light), width: 304)
            var draft = LessonSentenceSliderDraft()
            draft.begin(currentIndex: 0)
            draft.update(1)
            draft.finish(enabled: true, count: count) { _ in XCTFail("退化滑条不得提交") }
        }
        var draft = LessonSentenceSliderDraft()
        draft.begin(currentIndex: 0)
        draft.update(2)
        draft.finish(enabled: false, count: 3) { _ in XCTFail("禁用期间不得提交") }
        XCTAssertFalse(draft.isDragging)
        XCTAssertEqual(draft.position(currentIndex: 1), 1)
    }

    func testLoopPlaybackAndPanelsKeepOneActionPerInvocation() async throws {
        let (model, navigation) = try await fixture(withAudio: true)
        var loops: [LessonLoopMode] = []
        var speedOpens = 0
        var sentenceOpens = 0
        // seek 和真正开播都会调用 onWillPlay。观察实际播放状态，保留生产模型注册的停音回调。
        var starts = 0
        let observer = model.audio.$isPlaying.removeDuplicates().filter { $0 }.sink { _ in starts += 1 }
        defer { observer.cancel() }
        let controls = controls(model, navigation, showSentences: { sentenceOpens += 1 },
                                showSpeed: { speedOpens += 1 }, onLoopChange: {
            XCTAssertEqual($0, model.audio.loopMode, "回调必须在模型切换之后")
            loops.append($0)
        })
        controls.perform(.rate)
        XCTAssertEqual(speedOpens, 1)
        XCTAssertEqual(starts, 0, "打开倍速面板本身不重启音频")
        for (index, expected) in [LessonLoopMode.sentence, .lesson, .off].enumerated() {
            controls.perform(.loop)
            XCTAssertEqual(loops.count, index + 1)
            XCTAssertEqual(loops.last, expected)
            XCTAssertFalse(model.audio.wantsPlayback, "暂停时切循环不能自行开播")
            // 循环标签变长也要保持顶行顺序、44pt 点击区及固定五列。
            try assertGeometry(try await measure(controls, width: 304, scheme: .dark), width: 304)
        }
        controls.perform(.playPause)
        // AVPlayer 异步定位完成后才会进入播放态，此前再次点击的语义仍是请求播放。
        for _ in 0..<100 where !model.audio.isPlaying { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(model.audio.isPlaying)
        XCTAssertEqual(starts, 1)
        XCTAssertTrue(model.audio.wantsPlayback)
        controls.perform(.sentences)
        XCTAssertEqual(sentenceOpens, 1)
        XCTAssertTrue(model.audio.wantsPlayback, "只打开列表不能停播")
        controls.perform(.playPause)
        XCTAssertFalse(model.audio.wantsPlayback)
        XCTAssertEqual(starts, 1, "暂停不能生成新的播放请求")
        // 第二句与第一句时间重叠，必须保留原始索引，不能经毫秒反查退回第一句。
        LessonPlayerControls.selectSentence(1, model: model, lookAhead: false, autoNext: true)
        XCTAssertEqual(model.currentSentenceIndex, 1)
        XCTAssertEqual(model.highlightedSentenceIndex, 1)
        XCTAssertTrue(model.audio.wantsPlayback, "选句保留模型既有自动播放语义")
        controls.perform(.nextSentence)
        XCTAssertEqual(model.currentSentenceIndex, 2)
        XCTAssertEqual(model.highlightedSentenceIndex, 2)
        XCTAssertFalse(model.audio.wantsPlayback, "无时间轴目标先停止旧播放")
        XCTAssertEqual(starts, 1, "无时间轴句应取消尚未完成的开播请求")
    }

    func testLessonButtonsStopOldModelAndRespectDirectoryBoundaries() async throws {
        let (model, navigation) = try await fixture()
        await navigation.load()
        let controls = controls(model, navigation)
        var changes: [String] = []
        let observation = navigation.$lessonId.dropFirst().sink { changes.append($0) }
        defer { observation.cancel() }
        XCTAssertFalse(controls.isEnabled(.previousLesson))
        controls.perform(.previousLesson)
        XCTAssertTrue(changes.isEmpty)
        controls.perform(.nextLesson)
        XCTAssertEqual(changes, ["90"])
        XCTAssertFalse(model.isActive, "切课动作必须立即停用旧课模型")
        XCTAssertFalse(controls.isEnabled(.nextLesson))
        controls.perform(.nextLesson)
        XCTAssertEqual(changes, ["90"], "末课不能回绕")
        controls.perform(.previousLesson)
        XCTAssertEqual(changes, ["90", "10"])
    }

    private func controls(_ model: LessonModel, _ navigation: LessonNavigationModel,
                          showSentences: @escaping () -> Void = {}, showSpeed: @escaping () -> Void = {},
                          onLoopChange: @escaping (LessonLoopMode) -> Void = { _ in }) -> LessonPlayerControls {
        LessonPlayerControls(model: model, navigation: navigation, audio: model.audio,
                             lookAhead: false, autoNext: true, showSentences: showSentences,
                             showSpeed: showSpeed, onLoopChange: onLoopChange)
    }

    private static let measuredNames = ["container", "topRow", "sentenceCount", "loadingSlot", "sentences",
                                        "loop", "rate", "progress", "transportRow", "previousLesson",
                                        "previousSentence", "playPause", "playColumn", "nextSentence", "nextLesson"]

    private func assertGeometry(_ frames: [String: CGRect], width: CGFloat) throws {
        let container = try XCTUnwrap(frames["container"])
        let top = try XCTUnwrap(frames["topRow"])
        let slider = try XCTUnwrap(frames["progress"])
        let row = try XCTUnwrap(frames["transportRow"])
        XCTAssertEqual(container.width, width, accuracy: 1)
        XCTAssertEqual(top.minX - container.minX, 14, accuracy: 1)
        XCTAssertEqual(top.minY - container.minY, 2, accuracy: 1)
        XCTAssertEqual(top.height, 44, accuracy: 1)
        XCTAssertEqual(slider.minY - top.maxY, 3, accuracy: 1)
        XCTAssertEqual(row.minY - slider.maxY, 8, accuracy: 1, "滑条下间距 3 加按钮行上间距 5")
        XCTAssertEqual(container.maxY - row.maxY, 2, accuracy: 1)
        XCTAssertEqual(slider.width, width - 28, accuracy: 1)
        XCTAssertEqual(row.width, width - 28, accuracy: 1)
        let topNames = ["sentenceCount", "sentences", "loop", "rate"]
        for pair in zip(topNames, topNames.dropFirst()) {
            XCTAssertLessThanOrEqual(try XCTUnwrap(frames[pair.0]).maxX, try XCTUnwrap(frames[pair.1]).minX)
        }
        for name in ["sentences", "loop", "rate"] {
            let frame = try XCTUnwrap(frames[name])
            XCTAssertGreaterThanOrEqual(frame.width, 44 - 0.5, name)
            XCTAssertGreaterThanOrEqual(frame.height, 44 - 0.5, name)
            XCTAssertEqual(frame.midY, top.midY, accuracy: 1, name)
        }
        for (index, name) in ["previousLesson", "previousSentence", "playColumn", "nextSentence", "nextLesson"].enumerated() {
            let frame = try XCTUnwrap(frames[name])
            XCTAssertEqual(frame.width, row.width / 5, accuracy: 1, name)
            XCTAssertEqual(frame.minX, row.minX + CGFloat(index) * row.width / 5, accuracy: 1, name)
            XCTAssertGreaterThanOrEqual(frame.height, 52, name)
            XCTAssertEqual(frame.midY, row.midY, accuracy: 1, name)
        }
        let play = try XCTUnwrap(frames["playPause"])
        XCTAssertEqual(play.width, 54, accuracy: 1)
        XCTAssertEqual(play.height, 54, accuracy: 1)
        XCTAssertEqual(play.midX, row.midX, accuracy: 1)
    }

    private func measure(_ controls: LessonPlayerControls, width: CGFloat,
                         scheme: ColorScheme) async throws -> [String: CGRect] {
        let content = controls.dynamicTypeSize(.large).environment(\.colorScheme, scheme)
            .frame(width: width).fixedSize(horizontal: false, vertical: true)
        let controller = UIHostingController(rootView: content)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 1_000)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        // 透明 UIView 只提供实际坐标；它不替换 SwiftUI 按钮，也不参与排版。
        for _ in 0..<30 {
            window.layoutIfNeeded()
            let frames = measurementFrames(in: controller.view, relativeTo: window)
            if Self.measuredNames.allSatisfy({ (frames[$0]?.width ?? 0) > 0 }) { return frames }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("播放器具体控件未完成布局")
        return [:]
    }

    private func measurementFrames(in view: UIView, relativeTo window: UIWindow) -> [String: CGRect] {
        var frames: [String: CGRect] = [:]
        let prefix = "lesson.player.measure."
        if let identifier = view.accessibilityIdentifier, identifier.hasPrefix(prefix) {
            frames[String(identifier.dropFirst(prefix.count))] = view.convert(view.bounds, to: window)
        }
        for child in view.subviews {
            frames.merge(measurementFrames(in: child, relativeTo: window)) { first, _ in first }
        }
        return frames
    }

    private func fixture(json: String? = nil, withAudio: Bool = false) async throws -> (LessonModel, LessonNavigationModel) {
        let lesson = json ?? Self.lessonJSON
        let data = withAudio ? try silentAudioData() : Data()
        let mime = try XCTUnwrap(UTType.wav.preferredMIMEType)
        let harness = try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/lessons/10": return MockHTTPResponse(chunks: [Data(lesson.utf8)])
            case "/api/v1/lessons/10/media":
                return withAudio
                    ? MockHTTPResponse(chunks: [Data(#"{"id":"99","lessonId":"10","originalName":"lesson.wav","contentType":"audio/wav"}"#.utf8)])
                    : MockHTTPResponse(statusCode: 204)
            case "/api/v1/media/99/content": return MockHTTPResponse(headers: ["Content-Type": mime], chunks: [data])
            case "/api/v1/me/lessons/10/progress": return MockHTTPResponse(statusCode: 204)
            case "/api/v1/courses/7/lessons":
                return MockHTTPResponse(chunks: [Data(#"{"items":[{"id":"10","courseId":"7","title":"第一课","currentVersion":1,"updatedAt":"2026-12-08T00:00:00Z"},{"id":"90","courseId":"7","title":"第二课","currentVersion":1,"updatedAt":"2026-12-08T00:00:00Z"}],"nextAfterId":null}"#.utf8)])
            default:
                XCTFail("播放器夹具收到未预期请求")
                return MockHTTPResponse(statusCode: 404)
            }
        }
        let service = lessonsTestService(harness)
        let model = LessonModel(lessonId: "10", service: service)
        let navigation = LessonNavigationModel(lessonId: "10", courseId: "7", service: service)
        addTeardownBlock { @MainActor in
            model.deactivate()
            await service.progressSaver(lessonId: "10").flush()
            withExtendedLifetime(harness) {}
        }
        await model.activate()
        if withAudio {
            let ready = expectation(description: "静音音频准备就绪")
            let observation = model.audio.$isReady.filter { $0 }.prefix(1).sink { _ in ready.fulfill() }
            await fulfillment(of: [ready], timeout: 5)
            observation.cancel()
            XCTAssertTrue(model.audio.isReady)
        }
        return (model, navigation)
    }

    private func silentAudioData() throws -> Data {
        // 两秒标准 WAV 让生产下载和播放器准备路径真实执行，内容全部是静音采样。
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200))
        buffer.frameLength = buffer.frameCapacity
        try XCTUnwrap(buffer.floatChannelData?[0]).initialize(repeating: 0, count: Int(buffer.frameLength))
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        return try Data(contentsOf: url)
    }

    private static let sentencesJSON = #"[{"text":"One","translation":"一","startMs":100,"endMs":1500},{"text":"Two","translation":"二","startMs":500,"endMs":900},{"text":"Untimed","translation":"无时间轴"}]"#
    private static let lessonJSON = #"{"id":"10","courseId":"7","title":"A very long lesson title","version":1,"sentences":\#(sentencesJSON),"progress":null}"#
}
