import AVFoundation
import XCTest
@testable import EnglishLearning

/// 全部测试注入假的设备能力和权限结果，不接触相机硬件，也不弹真实系统权限框。
@MainActor
final class ChatCameraTests: XCTestCase {
    /// 首次允许后应结束等待并展示相机；成功路径不应该残留权限提示。
    func testFirstAuthorizationPresentsCamera() async {
        var requests = 0
        let model = ChatCameraModel(available: { true }, status: { .notDetermined }, request: {
            requests += 1
            return true
        })
        let task = model.requestCamera()
        XCTAssertNotNil(task)
        XCTAssertTrue(model.isRequestingPermission)
        XCTAssertFalse(model.showsCamera)
        await task?.value
        XCTAssertEqual(requests, 1)
        XCTAssertTrue(model.showsCamera)
        XCTAssertFalse(model.isRequestingPermission)
        XCTAssertNil(model.message)
        XCTAssertFalse(model.canOpenSettings)
    }

    /// 首次拒绝会提供设置入口，但不能打开拍照界面。
    func testFirstDenialOffersSettings() async {
        var requests = 0
        let model = ChatCameraModel(available: { true }, status: { .notDetermined }, request: {
            requests += 1
            return false
        })
        await model.requestCamera()?.value
        XCTAssertEqual(requests, 1)
        XCTAssertFalse(model.showsCamera)
        XCTAssertFalse(model.isRequestingPermission)
        XCTAssertTrue(model.canOpenSettings)
        XCTAssertTrue(model.message?.contains("系统设置") == true)
    }

    /// 已拒绝时 iOS 不会再次弹首次授权框，应直接提示用户到设置修改权限。
    func testPreviouslyDeniedDoesNotRequestAgain() {
        let model = ChatCameraModel(available: { true }, status: { .denied }, request: {
            XCTFail("已拒绝权限不应再次发起系统授权请求")
            return true
        })
        XCTAssertNil(model.requestCamera())
        XCTAssertFalse(model.showsCamera)
        XCTAssertFalse(model.isRequestingPermission)
        XCTAssertTrue(model.canOpenSettings)
        XCTAssertNotNil(model.message)
    }

    /// 无相机时应在读取权限前结束，模拟器和不支持相机的设备都走这条分支。
    func testUnavailableCameraDoesNotReadOrRequestPermission() {
        let model = ChatCameraModel(available: { false }, status: {
            XCTFail("无相机时无需读取权限")
            return .notDetermined
        }, request: {
            XCTFail("无相机时不能申请权限")
            return true
        })
        XCTAssertNil(model.requestCamera())
        XCTAssertFalse(model.showsCamera)
        XCTAssertFalse(model.isRequestingPermission)
        XCTAssertFalse(model.canOpenSettings)
        XCTAssertTrue(model.message?.contains("无法使用相机") == true)
    }

    /// 受限与普通拒绝不同：应用设置无法直接解除设备管理或家长控制限制。
    func testRestrictedPermissionExplainsRestrictionWithoutSettingsButton() {
        let model = ChatCameraModel(available: { true }, status: { .restricted }, request: {
            XCTFail("受限权限不能通过再次请求来解除")
            return true
        })
        XCTAssertNil(model.requestCamera())
        XCTAssertFalse(model.showsCamera)
        XCTAssertFalse(model.isRequestingPermission)
        XCTAssertFalse(model.canOpenSettings)
        XCTAssertTrue(model.message?.contains("系统限制") == true)
    }

    /// 已授权立即展示；展示期间重复点击不能发起请求，暂停后也不能自动再次弹出。
    func testAuthorizedCameraOnlyPresentsOnExplicitRequest() {
        let model = ChatCameraModel(available: { true }, status: { .authorized }, request: {
            XCTFail("已授权时无需申请权限")
            return false
        })
        XCTAssertFalse(model.showsCamera)
        XCTAssertNil(model.requestCamera())
        XCTAssertTrue(model.showsCamera)
        XCTAssertNil(model.requestCamera())
        model.suspend()
        XCTAssertFalse(model.showsCamera)
        XCTAssertFalse(model.isRequestingPermission)
        XCTAssertNil(model.requestCamera())
        XCTAssertTrue(model.showsCamera, "暂停后只有主动点击才重新展示")
    }

    /// 用可手动恢复的等待点模拟系统弹窗，确保连续点击最多产生一次权限请求。
    func testDuplicateRequestsWhileWaitingAreIgnored() async {
        let gate = ChatCameraPermissionGate()
        var requests = 0
        let model = ChatCameraModel(available: { true }, status: { .notDetermined }, request: {
            requests += 1
            return await gate.wait()
        })
        let task = model.requestCamera()
        XCTAssertNil(model.requestCamera(), "任务尚未启动时也必须阻止重复点击")
        await fulfillment(of: [gate.entered], timeout: 2)
        XCTAssertNil(model.requestCamera(), "系统权限结果返回前不能重复申请")
        XCTAssertEqual(requests, 1)
        XCTAssertTrue(model.isRequestingPermission)
        gate.resolve(true)
        await task?.value
        XCTAssertTrue(model.showsCamera)
        XCTAssertFalse(model.isRequestingPermission)
        XCTAssertNil(model.requestCamera(), "相机已展示时不能重复申请")
        XCTAssertEqual(requests, 1)
    }

    /// 分别验证迟到的允许和拒绝：暂停后既不能弹相机，也不能突然显示权限错误。
    func testSuspendIgnoresLatePermissionResults() async {
        for granted in [true, false] {
            let gate = ChatCameraPermissionGate()
            let model = ChatCameraModel(available: { true }, status: { .notDetermined }, request: {
                await gate.wait()
            })
            let task = model.requestCamera()
            await fulfillment(of: [gate.entered], timeout: 2)
            model.suspend()
            XCTAssertFalse(model.isRequestingPermission)
            gate.resolve(granted)
            await task?.value
            XCTAssertFalse(model.showsCamera)
            XCTAssertFalse(model.isRequestingPermission)
            XCTAssertNil(model.message)
            XCTAssertFalse(model.canOpenSettings)
        }
    }

    /// 如果在任务调度前就离开页面，甚至不应该发起系统权限请求。
    func testSuspendBeforeTaskStartsSkipsPermissionRequest() async {
        let model = ChatCameraModel(available: { true }, status: { .notDetermined }, request: {
            XCTFail("已暂停的任务不能再调用系统授权")
            return true
        })
        let task = model.requestCamera()
        model.suspend()
        await task?.value
        XCTAssertFalse(model.showsCamera)
        XCTAssertFalse(model.isRequestingPermission)
        XCTAssertNil(model.message)
    }

    /// 旧请求被暂停后用户可以主动重试；旧结果不能清除新请求的等待状态或弹出界面。
    func testLateOldResultDoesNotOverwriteNewRequest() async {
        let firstGate = ChatCameraPermissionGate()
        let secondGate = ChatCameraPermissionGate()
        var requests = 0
        let model = ChatCameraModel(available: { true }, status: { .notDetermined }, request: {
            requests += 1
            if requests == 1 { return await firstGate.wait() }
            return await secondGate.wait()
        })
        let firstTask = model.requestCamera()
        await fulfillment(of: [firstGate.entered], timeout: 2)
        model.suspend()
        let secondTask = model.requestCamera()
        await fulfillment(of: [secondGate.entered], timeout: 2)
        firstGate.resolve(true)
        await firstTask?.value
        XCTAssertTrue(model.isRequestingPermission, "旧回调不能结束新请求的等待状态")
        XCTAssertFalse(model.showsCamera)
        XCTAssertNil(model.message)
        XCTAssertNil(model.requestCamera())
        secondGate.resolve(false)
        await secondTask?.value
        XCTAssertEqual(requests, 2)
        XCTAssertFalse(model.isRequestingPermission)
        XCTAssertFalse(model.showsCamera)
        XCTAssertTrue(model.canOpenSettings)
    }

    /// 设置中授权不会触发自动展示；下一次主动点击会重新读取权限并清除旧错误。
    func testExplicitRetryAfterSettingsClearsDenialMessage() {
        var permission: AVAuthorizationStatus = .denied
        let model = ChatCameraModel(available: { true }, status: { permission }, request: {
            XCTFail("两次都是已确定的权限，不应重新申请")
            return false
        })
        model.requestCamera()
        XCTAssertTrue(model.canOpenSettings)
        permission = .authorized
        XCTAssertFalse(model.showsCamera)
        model.requestCamera()
        XCTAssertTrue(model.showsCamera)
        XCTAssertNil(model.message)
        XCTAssertFalse(model.canOpenSettings)
    }

    /// 等待期间设备变为不可用时，即使授权成功也不能创建相机控制器。
    func testCameraAvailabilityIsCheckedAgainAfterPermission() async {
        let gate = ChatCameraPermissionGate()
        var available = true
        let model = ChatCameraModel(available: { available }, status: { .notDetermined }, request: {
            await gate.wait()
        })
        let task = model.requestCamera()
        await fulfillment(of: [gate.entered], timeout: 2)
        available = false
        gate.resolve(true)
        await task?.value
        XCTAssertFalse(model.showsCamera)
        XCTAssertFalse(model.isRequestingPermission)
        XCTAssertFalse(model.canOpenSettings)
        XCTAssertTrue(model.message?.contains("无法使用相机") == true)
    }

    /// 弹窗等待期间权限变为受限，应显示受限原因，而不是误导用户去应用设置授权。
    func testPermissionBecomingRestrictedDuringRequest() async {
        let gate = ChatCameraPermissionGate()
        var permission: AVAuthorizationStatus = .notDetermined
        let model = ChatCameraModel(available: { true }, status: { permission }, request: {
            await gate.wait()
        })
        let task = model.requestCamera()
        await fulfillment(of: [gate.entered], timeout: 2)
        permission = .restricted
        gate.resolve(false)
        await task?.value
        XCTAssertFalse(model.showsCamera)
        XCTAssertFalse(model.isRequestingPermission)
        XCTAssertFalse(model.canOpenSettings)
        XCTAssertTrue(model.message?.contains("系统限制") == true)
    }
}

/// 只在测试中使用：保存异步等待点，让测试精确决定“系统权限回调”何时返回。
/// 所有操作都在主线程进行，因此无需锁，也不依赖 sleep 猜测任务完成时间。
@MainActor
private final class ChatCameraPermissionGate {
    let entered = XCTestExpectation(description: "已进入相机权限请求")
    private var continuation: CheckedContinuation<Bool, Never>?

    /// 先保存恢复句柄再通知测试；收到 entered 后即可安全调用 resolve。
    func wait() async -> Bool {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            entered.fulfill()
        }
    }

    /// 每个等待点只能恢复一次；清空句柄可防止误操作重复恢复导致运行时崩溃。
    func resolve(_ granted: Bool) {
        guard let continuation = continuation else {
            XCTFail("必须先等待权限请求进入，再提供结果")
            return
        }
        self.continuation = nil
        continuation.resume(returning: granted)
    }
}
