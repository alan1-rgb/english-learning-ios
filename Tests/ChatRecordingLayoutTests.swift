import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 真实挂载输入栏和覆盖层，检查 UIKit 控件的身份、坐标和命中结果。
/// 这里直接驱动模型模拟手势状态，不伪造 UITouch；真机长按及系统取消仍需设备验收。
@MainActor
final class ChatRecordingLayoutTests: XCTestCase {
    func testOverlayKeepsOriginalControlAndPassesThroughAllRecordingStates() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let service = ChatVoiceTestService()
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        let (window, _) = try host(model, width: 390)
        defer { model.cancelHold(); window.isHidden = true }
        let control = try await waitForControl(in: window, title: "按住 说话")
        let initialFrame = control.convert(control.bounds, to: window)
        XCTAssertEqual(initialFrame.height, 45, accuracy: 0.5)
        XCTAssertEqual(control.layer.cornerRadius, 22.5, accuracy: 0.01)
        XCTAssertEqual(control.intrinsicContentSize.height, 45)

        await model.beginPress()?.value
        recorder.tick(3.25, 0.8)
        // 先左右移动，再滑回中间和按钮内；展示切换不能重建最初收到手指的控件。
        let positions: [(Double, Double, ChatRecordingPresentation.Mode)] = [
            (100, 0, .voice), (0, -40, .cancel), (200, -40, .text),
            (100, -40, .voice), (200, 0, .voice)
        ]
        for (x, y, expectedMode) in positions {
            model.move(x: x, y: y, width: 200)
            let current = try await waitForControl(in: window, title: "松开 结束")
            XCTAssertTrue(current === control, "覆盖层切态后必须仍是同一个 UIKit 控件")
            XCTAssertTrue(current.isEnabled, "录音中 canRecord 为 false，但原触摸必须继续有效")
            let frame = current.convert(current.bounds, to: window)
            XCTAssertEqual(frame.minX, initialFrame.minX, accuracy: 0.5)
            XCTAssertEqual(frame.minY, initialFrame.minY, accuracy: 0.5)
            XCTAssertEqual(frame.size.width, initialFrame.size.width, accuracy: 0.5)
            XCTAssertEqual(frame.size.height, initialFrame.size.height, accuracy: 0.5)
            let hit = window.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil)
            XCTAssertTrue(hit === control, "全屏渐变和圆形目标都不能截获输入按钮上的触摸")
            XCTAssertEqual(presentation(model).mode, expectedMode)
            XCTAssertEqual(presentation(model).durationText, "3″")
        }
        XCTAssertTrue(service.calls.isEmpty, "滑动和展示更新不能提前上传录音")
    }

    func testPreviousStatusDisappearingDoesNotMoveOrReplaceButton() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let service = ChatVoiceTestService()
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        // 上一轮取消会留下提示。本次长按收起提示时，也不能把原按钮抬起或向下移动。
        await model.beginPress()?.value
        model.cancelHold()
        XCTAssertNotNil(model.message)
        let (window, _) = try host(model, width: 320)
        defer { model.cancelHold(); window.isHidden = true }
        let control = try await waitForControl(in: window, title: "按住 说话")
        let before = control.convert(control.bounds, to: window)
        await model.beginPress()?.value
        let after = try await waitForControl(in: window, title: "松开 结束")
        XCTAssertTrue(after === control)
        XCTAssertEqual(after.convert(after.bounds, to: window).minY, before.minY, accuracy: 0.5)
        XCTAssertNil(model.message)
        XCTAssertTrue(service.calls.isEmpty)
    }

    func testPermissionOverlayAndLateGrantCannotRestartReleasedRecording() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let gate = ChatVoiceTestGate<Bool>()
        recorder.permissionHandler = { await gate.wait() }
        let service = ChatVoiceTestService()
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        let (window, _) = try host(model, width: 390)
        defer { window.isHidden = true }
        let original = try await waitForControl(in: window, title: "按住 说话")
        let operation = model.beginPress()
        await fulfillment(of: [gate.entered], timeout: 2)
        model.move(x: 200, y: -80, width: 200)
        XCTAssertTrue(presentation(model).isVisible)
        XCTAssertTrue(presentation(model).isWaitingForPermission)
        XCTAssertEqual(presentation(model).mode, .voice, "权限未允许时不能展示正在转文字")
        XCTAssertEqual(presentation(model).releaseHint, "松开 取消")
        let holding = try await waitForControl(in: window, title: "松开 结束")
        XCTAssertTrue(holding === original)
        XCTAssertEqual(holding.accessibilityValue, "等待麦克风权限")
        model.endPress()
        gate.resolve(true)
        await operation?.value
        let released = try await waitForControl(in: window, title: "按住 说话")
        XCTAssertTrue(released === original)
        XCTAssertFalse(presentation(model).isVisible)
        XCTAssertEqual(recorder.starts, 0)
        XCTAssertTrue(service.calls.isEmpty)
    }

    func testReleaseHintsAgreeWithSendCancelAndEditableTextActions() async throws {
        // 用真实业务模型逐一验证四种展示模式（普通语音、左滑取消、右上转文字、上滑锁定免提）的提示文案与松手结果，
        // 防止界面提示和真实业务动作不一致（例如显示“转文字”却误发普通语音，或已锁定时松手误中断录音）。
        for mode in [ChatRecordingPresentation.Mode.voice, .cancel, .text, .locked] {
            let recorder = try ChatVoiceTestRecorder()
            defer { recorder.cleanup() }
            let service = ChatVoiceTestService()
            let model = ChatVoiceInputModel(recorder: recorder, service: service)
            var voiceDeliveries = 0
            var draft: String?
            model.onVoice = { _, _, _ in voiceDeliveries += 1; return true }
            model.onText = { draft = $0 }
            await model.beginPress()?.value
            recorder.tick()
            // 按每种展示模式驱动对应的手势位置，同时明确记录该模式下界面应展示的提示文案。
            let expectedHint: String
            switch mode {
            case .voice:
                expectedHint = "松开 结束"
            case .cancel:
                model.move(x: 0, y: -40, width: 200)
                expectedHint = "松开 取消"
            case .text:
                model.move(x: 200, y: -40, width: 200)
                expectedHint = "松开 转文字"
            case .locked:
                // 垂直上滑超过锁定阈值（dy <= -68pt 且水平偏移在容差内），进入免提锁定态。
                model.move(x: 100, y: -72, width: 200, dx: 0, dy: -72)
                expectedHint = "已锁定录音"
            }
            let state = presentation(model)
            XCTAssertEqual(state.mode, mode)
            XCTAssertEqual(state.releaseHint, expectedHint)
            if mode == .locked {
                // 锁定免提态的真实语义：用户松开手指（endPress）不会结束录音、也不会上传，
                // 录音浮层必须继续保持锁定显示，直到用户点击显式控制栏按钮才结束。
                XCTAssertTrue(state.isLocked)
                let releaseTask = model.endPress()
                XCTAssertNil(releaseTask, "锁定态下松开手指应保持免提录音，不应提前结束或上传")
                XCTAssertTrue(presentation(model).isVisible)
                XCTAssertTrue(presentation(model).isLocked)
                XCTAssertEqual(presentation(model).mode, .locked)
                XCTAssertEqual(model.phase, .recording)
                XCTAssertEqual(voiceDeliveries, 0)
                XCTAssertNil(draft)
                XCTAssertTrue(service.calls.isEmpty)
                // 测试收尾：通过显式取消按钮结束锁定录音，验证浮层关闭且状态归零，避免残留活跃录音。
                model.cancelLockedRecording()
                XCTAssertFalse(presentation(model).isVisible)
                XCTAssertFalse(model.isLocked)
                XCTAssertEqual(model.phase, .idle)
                continue
            }
            await model.endPress()?.value
            XCTAssertFalse(presentation(model).isVisible)
            XCTAssertEqual(voiceDeliveries, mode == .voice ? 1 : 0)
            XCTAssertNil(draft, "右上松手只展示确认，不直接回填或发送")
            if mode == .text {
                XCTAssertTrue(model.showsTextConfirmation)
                model.editConfirmedText()
                XCTAssertEqual(draft, "I like coffee.")
            }
            XCTAssertEqual(service.calls.count, mode == .cancel ? 0 : 1)
            if mode != .cancel {
                XCTAssertEqual(service.calls.first?.1, mode == .text ? .text : .voice)
            }
        }
    }

    func testProcessingAndFailureHideOverlayAndKeepRetryAvailable() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let service = ChatVoiceTestService()
        let gate = ChatVoiceTestGate<ChatTranscription>()
        service.handler = { await gate.wait() }
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        await model.beginPress()?.value
        recorder.tick()
        model.move(x: 200, y: -80, width: 200)
        let operation = model.endPress()
        await fulfillment(of: [gate.entered], timeout: 2)
        XCTAssertEqual(model.phase, .processing)
        XCTAssertFalse(presentation(model).isVisible, "松手后覆盖层应立即消失，让上传和重试状态回到输入栏")
        gate.resolve(try chatTranscriptionValue(status: "UNAVAILABLE", text: nil))
        await operation?.value
        XCTAssertEqual(model.phase, .failed)
        XCTAssertFalse(presentation(model).isVisible)
        XCTAssertTrue(model.canRetry)
        XCTAssertEqual(model.mode, .text)
        model.discard()
    }

    func testBubbleWidthsAndSecondsStayBoundedOnSmallScreens() {
        // 校验不同屏宽下的层级关系和边距；取消态必须明显小于普通态，文字态留最多空间。
        for width in [CGFloat(240), 320, 390, 430] {
            let voice = ChatRecordingPresentation(phase: .recording, state: .pressing, durationMs: 999)
            let cancel = ChatRecordingPresentation(phase: .recording, state: .cancelZone, durationMs: 1_999)
            let text = ChatRecordingPresentation(phase: .recording, state: .transcribeZone, durationMs: 120_000)
            XCTAssertLessThan(cancel.bubbleWidth(availableWidth: width), voice.bubbleWidth(availableWidth: width))
            XCTAssertLessThan(voice.bubbleWidth(availableWidth: width), text.bubbleWidth(availableWidth: width))
            XCTAssertLessThanOrEqual(text.bubbleWidth(availableWidth: width), width - 48)
            XCTAssertEqual(voice.durationText, "0″")
            XCTAssertEqual(cancel.durationText, "1″")
            XCTAssertEqual(text.durationText, "120″")
        }
        XCTAssertEqual(ChatRecordingPresentation(phase: .idle, state: .idle, durationMs: -1).durationText, "0″")
        XCTAssertEqual(ChatRecordingPresentation(phase: .recording, state: .pressing, durationMs: Int.max).durationText, "120″")
    }

    func testCapsuleRemains45PointsWithDarkModeAndLargeText() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let model = ChatVoiceInputModel(recorder: recorder, service: ChatVoiceTestService())
        let (window, controller) = try host(model, width: 320, largeText: true)
        defer { model.cancelHold(); window.isHidden = true }
        controller.overrideUserInterfaceStyle = .dark
        let control = try await waitForControl(in: window, title: "按住 说话")
        await model.beginPress()?.value
        model.move(x: 0, y: -60, width: 200)
        let held = try await waitForControl(in: window, title: "松开 结束")
        XCTAssertTrue(held === control)
        XCTAssertEqual(held.bounds.height, 45, accuracy: 0.5)
        XCTAssertEqual(held.layer.cornerRadius, 22.5, accuracy: 0.01)
        XCTAssertTrue(held.titleLabel.adjustsFontSizeToFitWidth, "固定高度胶囊在辅助大字号下仍须保留完整的操作文案")
    }

    func testProcessingAndBackendFailureNeverIncreaseInputBarHeight() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let service = ChatVoiceTestService()
        let gate = ChatVoiceTestGate<ChatTranscription>()
        service.handler = { await gate.wait() }
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        let (window, _) = try host(model, width: 320)
        defer { model.discard(); window.isHidden = true }
        let control = try await waitForControl(in: window, title: "按住 说话")
        let initial = control.convert(control.bounds, to: window)
        await model.beginPress()?.value
        recorder.tick()
        let operation = model.endPress()
        await fulfillment(of: [gate.entered], timeout: 2)
        let processing = try await waitForControl(in: window, title: "按住 说话")
        XCTAssertEqual(processing.convert(processing.bounds, to: window), initial)
        gate.resolve(try chatTranscriptionValue(status: "UNAVAILABLE", text: nil))
        await operation?.value
        let failed = try await waitForControl(in: window, title: "按住 说话")
        XCTAssertEqual(failed.convert(failed.bounds, to: window), initial)
        XCTAssertEqual(failed.bounds.height, 45, accuracy: 0.5)
        XCTAssertNotNil(model.message, "模型仍保留完整错误，只是不在输入栏绘制")
    }

    func testLockedPresentationShowsExplicitControlsAndEnablesOverlayHitTesting() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let service = ChatVoiceTestService()
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        let (window, _) = try host(model, width: 390)
        defer { model.cancelLockedRecording(); window.isHidden = true }

        let control = try await waitForControl(in: window, title: "按住 说话")
        await model.beginPress()?.value
        recorder.tick(2.0, 0.6)
        // 上滑进入锁定免提态
        model.move(x: 100, y: -72, width: 200, dx: 0, dy: -72)
        XCTAssertTrue(model.isLocked)
        XCTAssertTrue(model.showsOverlay)
        let lockedState = presentation(model)
        XCTAssertTrue(lockedState.isVisible)
        XCTAssertTrue(lockedState.isLocked)
        XCTAssertEqual(lockedState.mode, .locked)
        XCTAssertEqual(lockedState.releaseHint, "已锁定录音")

        let lockedControl = try await waitForControl(in: window, title: "录音已锁定")
        XCTAssertTrue(lockedControl === control, "进入免提锁定态仍不能重建原 UIKit 录音按钮")
        XCTAssertEqual(lockedControl.bounds.height, 45, accuracy: 0.5)
    }

    private func presentation(_ model: ChatVoiceInputModel) -> ChatRecordingPresentation {
        ChatRecordingPresentation(phase: model.phase, state: model.gesture.state, durationMs: model.durationMs)
    }

    private func host(_ model: ChatVoiceInputModel, width: CGFloat, largeText: Bool = false) throws
        -> (UIWindow, UIHostingController<AnyView>) {
        // 模拟正式输入栏的底边对齐方式，同时在整页根部挂载覆盖层。
        // 事务禁用测试动画，避免断言依赖动画时长；系统减少动态效果是只读环境值，不强行写入。
        let content = VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(alignment: .bottom) {
                ChatVoiceInputView(model: model)
            }
            .padding(12)
        }
        .overlay { ChatRecordingOverlay(model: model) }
        .transaction { $0.disablesAnimations = true }
        .dynamicTypeSize(largeText ? .accessibility3 : .large)
        let controller = UIHostingController(rootView: AnyView(content))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 700)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        return (window, controller)
    }

    private func waitForControl(in window: UIWindow, title: String) async throws -> ChatHoldToTalkButton.HoldControl {
        // 每次先让主运行循环处理一帧，左右切态时按钮文字相同，也要等覆盖层更新后再测命中。
        // 随后按实际控件状态轮询，不能仅靠固定延迟就宣称布局完成。
        for _ in 0..<100 {
            try await Task.sleep(nanoseconds: 20_000_000)
            window.layoutIfNeeded()
            if let control = findControl(in: window), control.titleLabel.text == title, control.bounds.height > 0 {
                return control
            }
        }
        XCTFail("录音按钮未在时限内完成布局或更新文案")
        return try XCTUnwrap(findControl(in: window))
    }

    private func findControl(in view: UIView) -> ChatHoldToTalkButton.HoldControl? {
        if let control = view as? ChatHoldToTalkButton.HoldControl { return control }
        for child in view.subviews {
            if let control = findControl(in: child) { return control }
        }
        return nil
    }
}
