import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 用真实播放器视图测高，网络由进程内夹具暂停，不访问服务端或生成任何 IPA。
@MainActor
final class LessonCompactPlayerTests: XCTestCase {
    func testAudioLoadingKeepsPlayerHeightAtPhoneWidthsInBothAppearances() async throws {
        let loading = expectation(description: "媒体查询保持加载中")
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/media") == true {
                loading.fulfill()
                return MockHTTPResponse(keepsConnectionOpen: true)
            }
            if request.url?.path.hasSuffix("/progress") == true { return MockHTTPResponse(statusCode: 204) }
            return MockHTTPResponse(chunks: [Data(#"{"id":"10","courseId":"7","title":"Lesson 2 A very long lesson title that must stay on one line","version":1,"sentences":[{"text":"Hello.","translation":"你好。"}],"progress":null}"#.utf8)])
        }
        let service = lessonsTestService(harness)
        let model = LessonModel(lessonId: "10", service: service)
        let navigation = LessonNavigationModel(lessonId: "10", courseId: "7", service: service)
        let widths: [CGFloat] = [304, 359, 414]
        let schemes: [ColorScheme] = [.light, .dark]
        let before = schemes.flatMap { scheme in
            widths.map { measure(model: model, navigation: navigation, width: $0, scheme: scheme) }
        }

        // activate 等待媒体请求结束；把它放进独立任务，测试才能在请求未结束时检查加载布局。
        let activation = Task { await model.activate() }
        await fulfillment(of: [loading], timeout: 3)
        XCTAssertTrue(model.isLoadingAudio)
        for (schemeIndex, scheme) in schemes.enumerated() {
            for (widthIndex, width) in widths.enumerated() {
                let size = measure(model: model, navigation: navigation, width: width, scheme: scheme)
                XCTAssertEqual(size.height, before[schemeIndex * widths.count + widthIndex].height, accuracy: 1,
                               "小转圈只能替换标题旁固定格内的内容，不能额外增加播放器高度")
                XCTAssertLessThanOrEqual(size.width, width + 1)
                XCTAssertLessThanOrEqual(size.height, 112, "默认字号的三行播放器应保持紧凑")
                XCTAssertGreaterThanOrEqual(size.height, 44, "七个按钮必须保留完整点击高度")
            }
        }
        // 取消未完成响应后等待进度队列收尾，不能在异步任务仍使用 URLSession 时销毁夹具。
        model.deactivate()
        await activation.value
        await service.progressSaver(lessonId: "10").flush()
        withExtendedLifetime(harness) {}
    }

    private func measure(model: LessonModel, navigation: LessonNavigationModel,
                         width: CGFloat, scheme: ColorScheme) -> CGSize {
        let view = LessonPlayerControls(model: model, navigation: navigation, audio: model.audio,
                                        lookAhead: false, autoNext: true)
            .dynamicTypeSize(.large)
            .environment(\.colorScheme, scheme)
            .fixedSize(horizontal: false, vertical: true)
        let controller = UIHostingController(rootView: view)
        return controller.sizeThatFits(in: CGSize(width: width, height: 1_000))
    }
}
