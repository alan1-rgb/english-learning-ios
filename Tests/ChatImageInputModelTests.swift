import Foundation
import XCTest
@testable import EnglishLearning

@MainActor
final class ChatImageInputModelTests: XCTestCase {
    func testFiveImageLimitAppliesAcrossImportBatchesAndRemovalReopensSlot() async throws {
        // 分两批导入，第二批只能占用剩余名额；删除后新增应放在队尾，不改变其他项身份。
        let harness = try NetworkTestHarness { _ in
            XCTFail("导入阶段不应自动上传")
            return MockHTTPResponse(statusCode: 500)
        }
        let model = ChatImageInputModel(service: chatTestService(harness))
        await model.importImages(count: 3) { index in ChatImagePayload(data: chatImageTestData(UInt8(index))) }
        let originalIDs = model.items.map(\.id)
        var loaded: [Int] = []
        await model.importImages(count: 4) { index in
            loaded.append(index)
            return ChatImagePayload(data: chatImageTestData(UInt8(index + 3)))
        }
        XCTAssertEqual(loaded, [0, 1], "超出总上限的项连读取都不应发生")
        XCTAssertEqual(model.items.count, 5)
        XCTAssertEqual(Array(model.items.prefix(3)).map(\.id), originalIDs)
        XCTAssertEqual(model.remainingCount, 0)
        XCTAssertEqual(model.message, "每轮最多选择 5 张图片，超出的图片未添加。")
        let retainedIDs = model.items.filter { $0.id != originalIDs[1] }.map(\.id)
        model.remove(id: originalIDs[1])
        XCTAssertEqual(model.remainingCount, 1)
        XCTAssertTrue(model.add(ChatImagePayload(data: chatImageTestData(9))))
        XCTAssertEqual(Array(model.items.dropLast()).map(\.id), retainedIDs)
        XCTAssertEqual(model.items.last?.payload.data, chatImageTestData(9))
        XCTAssertEqual(model.remainingCount, 0)
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testDirectAddAndFullImportReportLimitWithoutDiscardingExistingItems() async throws {
        // 相机直接添加和相册批量导入都必须提示超限，不能悄悄挤掉已选图片。
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: 500) }
        let model = ChatImageInputModel(service: chatTestService(harness))
        for marker in UInt8(0)..<5 { XCTAssertTrue(model.add(ChatImagePayload(data: chatImageTestData(marker)))) }
        let ids = model.items.map(\.id)
        XCTAssertFalse(model.add(ChatImagePayload(data: chatImageTestData(9))))
        XCTAssertEqual(model.message, "每轮最多选择 5 张图片，请先删除一张再添加。")
        await model.importImages(count: 1) { _ in
            XCTFail("没有剩余名额时不能读取新图片")
            return ChatImagePayload(data: chatImageTestData(9))
        }
        XCTAssertEqual(model.message, "每轮最多选择 5 张图片，超出的图片未添加。")
        XCTAssertEqual(model.items.map(\.id), ids)
        XCTAssertFalse(model.isImporting)
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testEmptyAndOversizedPayloadsDoNotConsumeSlots() throws {
        // 本地输入校验也需要挡住坏数据，避免无效图片占据五张图片的名额。
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: 500) }
        let model = ChatImageInputModel(service: chatTestService(harness))
        for bytes in [Data(), Data(repeating: 0, count: ChatImageMultipart.maximumBytes + 1)] {
            XCTAssertFalse(model.add(ChatImagePayload(data: bytes)))
            XCTAssertEqual(model.message, "图片为空或处理后超过 5 MiB，请重新选择。")
        }
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertEqual(model.remainingCount, 5)
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testImportFailurePreservesEarlierImagesAndContinuesInSelectionOrder() async throws {
        // 中间读取失败后仍继续读取后续项，原有图片和已读取项都必须留下。
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: 500) }
        let model = ChatImageInputModel(service: chatTestService(harness))
        XCTAssertTrue(model.add(ChatImagePayload(data: chatImageTestData(9))))
        let existingID = try XCTUnwrap(model.items.first?.id)
        var loaded: [Int] = []
        await model.importImages(count: 3) { index in
            loaded.append(index)
            if index == 1 { throw URLError(.cannotDecodeContentData) }
            return ChatImagePayload(data: chatImageTestData(UInt8(index)))
        }
        XCTAssertEqual(loaded, [0, 1, 2])
        XCTAssertEqual(model.items.first?.id, existingID)
        XCTAssertEqual(model.items.map { $0.payload.data }, [chatImageTestData(9), chatImageTestData(0), chatImageTestData(2)])
        XCTAssertEqual(model.items.map(\.phase), [.queued, .queued, .queued])
        XCTAssertTrue(model.message?.hasPrefix("部分图片读取失败，已读取的图片仍保留。") == true)
        XCTAssertFalse(model.isImporting)
        XCTAssertFalse(model.isBusy)
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testTakeReadyAndUploadAreBlockedWhileImportIsPending() async throws {
        // continuation 明确控制读取何时完成，不靠 sleep 猜测 isImporting 的观察时机。
        let harness = try NetworkTestHarness { _ in
            XCTFail("正在导入时不能开始上传")
            return MockHTTPResponse(statusCode: 500)
        }
        let model = ChatImageInputModel(service: chatTestService(harness))
        let entered = expectation(description: "导入已进入等待")
        var continuation: CheckedContinuation<ChatImagePayload, Never>?
        let operation = Task {
            await model.importImages(count: 1) { _ in
                await withCheckedContinuation { pending in
                    continuation = pending
                    entered.fulfill()
                }
            }
        }
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertTrue(model.isImporting)
        XCTAssertTrue(model.isBusy)
        XCTAssertFalse(model.isReady)
        XCTAssertNil(model.takeReady())
        await model.uploadPending()
        await model.importImages(count: 1) { _ in
            XCTFail("忙碌时重复导入必须直接返回")
            return ChatImagePayload(data: chatImageTestData(9))
        }
        continuation?.resume(returning: ChatImagePayload(data: chatImageTestData()))
        await operation.value
        XCTAssertFalse(model.isImporting)
        XCTAssertEqual(model.items.count, 1)
        XCTAssertNil(model.takeReady(), "已导入但未上传的图片不能交给回合")
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testRetryUploadsOnlyFailedItemAndPreservesReferencesOrderAndOriginalData() async throws {
        // 第一次按 A、B、C 上传，仅 B 失败；重试只允许重传 B，最终顺序仍为 A、B、C。
        let payloads = [chatImageTestData(1), chatImageTestData(2), chatImageTestData(3)]
        let calls = ChatImageTestLog<Data>()
        let harness = try NetworkTestHarness { request in
            let bytes = try chatImageTestUploadedData(request)
            let attempt = calls.append(bytes)
            if attempt == 2 { return MockHTTPResponse(statusCode: 503) }
            let index = try XCTUnwrap(payloads.firstIndex(of: bytes))
            return try chatJSON(chatImageTestFixture(id: chatImageTestIDs[index]))
        }
        let model = ChatImageInputModel(service: chatTestService(harness))
        for data in payloads { XCTAssertTrue(model.add(ChatImagePayload(data: data))) }
        let localIDs = model.items.map(\.id)
        await model.uploadPending()
        XCTAssertFalse(model.isUploading, "必须等 uploadPending 返回后再检查终态")
        XCTAssertEqual(model.items.map(\.phase), [.uploaded, .failed, .uploaded])
        XCTAssertEqual(model.items.map { $0.reference?.id }, [chatImageTestIDs[0], nil, chatImageTestIDs[2]])
        XCTAssertNotNil(model.items[1].errorMessage)
        XCTAssertFalse(model.isReady)
        XCTAssertNil(model.takeReady())
        XCTAssertEqual(model.items.map(\.id), localIDs)
        let successfulURLs = [model.items[0].reference?.url, model.items[2].reference?.url]
        await model.uploadPending()
        XCTAssertFalse(model.isUploading)
        XCTAssertEqual(calls.snapshot, payloads + [payloads[1]])
        XCTAssertEqual(model.items.map(\.id), localIDs)
        XCTAssertEqual(model.items.map { $0.payload.data }, payloads)
        XCTAssertEqual(model.items.map { $0.reference?.id }, Array(chatImageTestIDs.prefix(3)).map(Optional.some))
        XCTAssertEqual([model.items[0].reference?.url, model.items[2].reference?.url], successfulURLs)
        XCTAssertEqual(model.items.map(\.phase), [.uploaded, .uploaded, .uploaded])
        XCTAssertEqual(model.items.map(\.progress), [1, 1, 1], "这里只检查成功终态，不要求 mock 产生中间进度")
        XCTAssertTrue(model.items.allSatisfy { $0.errorMessage == nil })
        XCTAssertTrue(model.isReady)
        await model.uploadPending()
        XCTAssertEqual(harness.requests.count, 4, "全部成功后的重复调用不能再上传")
        model.message = "旧提示"
        let ready = try XCTUnwrap(model.takeReady())
        XCTAssertEqual(ready.map(\.id), localIDs)
        XCTAssertEqual(ready.map { $0.payload.data }, payloads)
        XCTAssertEqual(ready.map { $0.reference?.id }, Array(chatImageTestIDs.prefix(3)).map(Optional.some))
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertNil(model.message)
        XCTAssertEqual(model.remainingCount, 5)
    }

    func testDuplicateServerReferenceLeavesSecondItemFailedAndNotReady() async throws {
        // 两次上传异常返回同一服务端 ID 时，不能形成 sendTurn 必然拒绝的重复引用数组。
        let harness = try NetworkTestHarness { _ in try chatJSON(chatImageTestFixture()) }
        let model = ChatImageInputModel(service: chatTestService(harness))
        XCTAssertTrue(model.add(ChatImagePayload(data: chatImageTestData(1))))
        XCTAssertTrue(model.add(ChatImagePayload(data: chatImageTestData(2))))
        await model.uploadPending()
        XCTAssertFalse(model.isUploading)
        XCTAssertEqual(model.items.map(\.phase), [.uploaded, .failed])
        XCTAssertEqual(model.items.first?.reference?.id, chatImageTestIDs[0])
        XCTAssertNil(model.items.last?.reference)
        XCTAssertNotNil(model.items.last?.errorMessage)
        XCTAssertFalse(model.isReady)
        XCTAssertNil(model.takeReady())
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testRepeatedUploadWhilePendingDoesNotStartAnotherRequest() async throws {
        // 保持响应连接打开，保证第二次调用发生在第一次真正结束之前。
        let entered = expectation(description: "上传请求已到达")
        let stopped = expectation(description: "挂起上传连接已取消")
        let harness = try NetworkTestHarness { _ in
            entered.fulfill()
            return MockHTTPResponse(keepsConnectionOpen: true, onStop: { stopped.fulfill() })
        }
        let model = ChatImageInputModel(service: chatTestService(harness))
        XCTAssertTrue(model.add(ChatImagePayload(data: chatImageTestData())))
        let operation = Task { await model.uploadPending() }
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertTrue(model.isUploading)
        XCTAssertTrue(model.isBusy)
        XCTAssertEqual(model.items.first?.phase, .uploading)
        XCTAssertFalse(model.isReady)
        XCTAssertNil(model.takeReady())
        await model.uploadPending()
        XCTAssertEqual(harness.requests.count, 1)
        model.suspend()
        await operation.value
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertFalse(model.isUploading)
        XCTAssertEqual(model.items.first?.phase, .failed)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testSuspendPreservesUploadedFailedAndQueuedItemsThenRetriesRemainingOnly() async throws {
        // A 已成功、B 正上传、C 尚未开始；暂停只取消 B，恢复后不能重传 A 或丢掉 C。
        let payloads = [chatImageTestData(1), chatImageTestData(2), chatImageTestData(3)]
        let calls = ChatImageTestLog<Data>()
        let entered = expectation(description: "第二张图片上传挂起")
        let stopped = expectation(description: "暂停已关闭第二张图片连接")
        let harness = try NetworkTestHarness { request in
            let bytes = try chatImageTestUploadedData(request)
            let attempt = calls.append(bytes)
            if attempt == 2 {
                entered.fulfill()
                return MockHTTPResponse(keepsConnectionOpen: true, onStop: { stopped.fulfill() })
            }
            let index = try XCTUnwrap(payloads.firstIndex(of: bytes))
            return try chatJSON(chatImageTestFixture(id: chatImageTestIDs[index]))
        }
        let model = ChatImageInputModel(service: chatTestService(harness))
        for data in payloads { XCTAssertTrue(model.add(ChatImagePayload(data: data))) }
        let ids = model.items.map(\.id)
        let operation = Task { await model.uploadPending() }
        await fulfillment(of: [entered], timeout: 2)
        model.suspend()
        model.suspend()
        await operation.value
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertFalse(model.isUploading)
        XCTAssertFalse(model.isBusy)
        XCTAssertEqual(model.items.map(\.id), ids)
        XCTAssertEqual(model.items.map { $0.payload.data }, payloads)
        XCTAssertEqual(model.items.map(\.phase), [.uploaded, .failed, .queued])
        XCTAssertEqual(model.items.first?.reference?.id, chatImageTestIDs[0])
        XCTAssertEqual(model.items[1].errorMessage, "上传已暂停，图片已保留，请重试。")
        XCTAssertNil(model.takeReady())
        await model.uploadPending()
        XCTAssertFalse(model.isUploading)
        XCTAssertTrue(model.isReady)
        XCTAssertEqual(calls.snapshot, [payloads[0], payloads[1], payloads[1], payloads[2]])
        XCTAssertEqual(model.items.map(\.id), ids)
        XCTAssertEqual(model.items.map { $0.reference?.id }, Array(chatImageTestIDs.prefix(3)).map(Optional.some))
    }

    func testCancellingUploadCallerKeepsOriginalDataForExplicitRetry() async throws {
        // 调用方 Task 取消也必须传给内部上传 Task；不能只把 suspend 路径测通。
        let calls = ChatImageTestLog<Data>()
        let entered = expectation(description: "调用方取消前请求已开始")
        let stopped = expectation(description: "调用方取消已关闭网络连接")
        let harness = try NetworkTestHarness { request in
            let attempt = calls.append(try chatImageTestUploadedData(request))
            if attempt == 1 {
                entered.fulfill()
                return MockHTTPResponse(keepsConnectionOpen: true, onStop: { stopped.fulfill() })
            }
            return try chatJSON(chatImageTestFixture())
        }
        let model = ChatImageInputModel(service: chatTestService(harness))
        let data = chatImageTestData(7)
        XCTAssertTrue(model.add(ChatImagePayload(data: data)))
        let id = try XCTUnwrap(model.items.first?.id)
        let operation = Task { await model.uploadPending() }
        await fulfillment(of: [entered], timeout: 2)
        operation.cancel()
        await operation.value
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertFalse(model.isUploading)
        XCTAssertEqual(model.items.first?.id, id)
        XCTAssertEqual(model.items.first?.payload.data, data)
        XCTAssertEqual(model.items.first?.phase, .failed)
        XCTAssertNil(model.items.first?.reference)
        XCTAssertNotNil(model.items.first?.errorMessage)
        XCTAssertNil(model.takeReady())
        await model.uploadPending()
        XCTAssertFalse(model.isUploading)
        XCTAssertEqual(calls.snapshot, [data, data])
        XCTAssertEqual(model.items.first?.id, id)
        XCTAssertTrue(model.isReady)
    }

    func testRemovingUploadingItemDoesNotReviveItWhenCancellationArrivesLate() async throws {
        // 先交付合法 JSON 但不结束连接，删除后再取消；迟到的完成/失败不能按数组下标误写新项。
        let entered = expectation(description: "被删除图片的响应仍在等待结束")
        let stopped = expectation(description: "被删除图片的连接已关闭")
        let calls = ChatImageTestLog<Data>()
        let response = try chatJSON(chatImageTestFixture())
        let harness = try NetworkTestHarness { request in
            let attempt = calls.append(try chatImageTestUploadedData(request))
            if attempt == 1 {
                entered.fulfill()
                var pending = response
                pending.keepsConnectionOpen = true
                pending.onStop = { stopped.fulfill() }
                return pending
            }
            return try chatJSON(chatImageTestFixture(id: chatImageTestIDs[1]))
        }
        let model = ChatImageInputModel(service: chatTestService(harness))
        XCTAssertTrue(model.add(ChatImagePayload(data: chatImageTestData(1))))
        let deletedID = try XCTUnwrap(model.items.first?.id)
        let operation = Task { await model.uploadPending() }
        await fulfillment(of: [entered], timeout: 2)
        model.remove(id: deletedID)
        model.remove(id: deletedID)
        XCTAssertFalse(model.isBusy, "删除全部图片立即释放上传槽，不等待慢网响应")
        XCTAssertTrue(model.isReady, "此时空图片列表已就绪，调用方可以发送纯文字")
        XCTAssertTrue(model.add(ChatImagePayload(data: chatImageTestData(2))))
        let replacementID = try XCTUnwrap(model.items.first?.id)
        XCTAssertNil(model.takeReady(), "替换的新图片尚未上传，不能随回合发送")
        operation.cancel()
        await operation.value
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertFalse(model.isUploading)
        XCTAssertEqual(model.items.map(\.id), [replacementID])
        XCTAssertEqual(model.items.first?.phase, .queued)
        XCTAssertNil(model.items.first?.reference)
        XCTAssertNil(model.items.first?.errorMessage)
        XCTAssertEqual(model.items.first?.payload.data, chatImageTestData(2))
        await model.uploadPending()
        XCTAssertFalse(model.isUploading)
        XCTAssertEqual(model.items.map(\.id), [replacementID])
        XCTAssertEqual(model.items.first?.reference?.id, chatImageTestIDs[1])
        XCTAssertTrue(model.isReady)
        XCTAssertEqual(calls.snapshot, [chatImageTestData(1), chatImageTestData(2)])
    }

    func testRemovingUploadingItemIgnoresLateSuccessAndKeepsReplacementQueued() async throws {
        // URLProtocol 的同步 handler 在后台等待信号，让主 actor 先完成删除，再交付成功响应。
        // 信号量有超时兜底，测试失败也不会永久占住 URLSession 的回调线程。
        let entered = expectation(description: "成功响应暂缓交付")
        let releaseResponse = DispatchSemaphore(value: 0)
        let calls = ChatImageTestLog<Data>()
        let harness = try NetworkTestHarness { request in
            let attempt = calls.append(try chatImageTestUploadedData(request))
            if attempt == 1 {
                entered.fulfill()
                XCTAssertEqual(releaseResponse.wait(timeout: .now() + 5), .success)
            }
            return try chatJSON(chatImageTestFixture(id: chatImageTestIDs[attempt - 1]))
        }
        let model = ChatImageInputModel(service: chatTestService(harness))
        XCTAssertTrue(model.add(ChatImagePayload(data: chatImageTestData(1))))
        XCTAssertTrue(model.add(ChatImagePayload(data: chatImageTestData(2))))
        let deletedID = try XCTUnwrap(model.items.first?.id)
        let retainedID = try XCTUnwrap(model.items.last?.id)
        let operation = Task { await model.uploadPending() }
        await fulfillment(of: [entered], timeout: 2)
        model.remove(id: deletedID)
        // 还有第二张图片时继续原上传任务，才能实际验证被删除项的迟到成功被忽略。
        XCTAssertTrue(model.add(ChatImagePayload(data: chatImageTestData(3))))
        let replacementID = try XCTUnwrap(model.items.last?.id)
        releaseResponse.signal()
        await operation.value
        XCTAssertFalse(model.isUploading)
        XCTAssertEqual(model.items.map(\.id), [retainedID, replacementID])
        XCTAssertEqual(model.items.first?.reference?.id, chatImageTestIDs[1])
        XCTAssertEqual(model.items.last?.payload.data, chatImageTestData(3))
        XCTAssertEqual(model.items.last?.phase, .queued)
        XCTAssertNil(model.items.last?.reference)
        XCTAssertNil(model.takeReady())
        XCTAssertEqual(harness.requests.count, 2, "本次开始后新增的图片应留给下一次显式上传")
    }

    func testSuspendedImportCannotStartUploadWhenLateImageArrives() async throws {
        // 已有图片 + 正在从 iCloud 读取的新图片：退后台后迟到读取不能自动上传任何一张。
        let harness = try NetworkTestHarness { _ in
            XCTFail("失效导入不得自动恢复上传")
            return MockHTTPResponse(statusCode: 500)
        }
        let model = ChatImageInputModel(service: chatTestService(harness))
        model.add(ChatImagePayload(data: chatImageTestData(1)))
        let entered = expectation(description: "导入正在等待")
        var continuation: CheckedContinuation<ChatImagePayload, Never>?
        let operation = Task {
            let imported = await model.importImages(count: 1) { _ in
                await withCheckedContinuation { pending in
                    continuation = pending
                    entered.fulfill()
                }
            }
            if imported { await model.uploadPending() }
            return imported
        }
        await fulfillment(of: [entered], timeout: 2)
        model.suspend()
        continuation?.resume(returning: ChatImagePayload(data: chatImageTestData(2)))
        let imported = await operation.value
        XCTAssertFalse(imported)
        XCTAssertEqual(model.items.count, 1)
        XCTAssertEqual(model.items.first?.payload.data, chatImageTestData(1))
        XCTAssertFalse(model.isBusy)
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testEmptyDraftTakeReadyReturnsEmptySnapshotWithoutNetwork() async throws {
        // 当前 API 把空集合视作就绪；调用方可用空快照发送纯文字，但不能凭空发起图片上传。
        let harness = try NetworkTestHarness { _ in
            XCTFail("空草稿不得上传")
            return MockHTTPResponse(statusCode: 500)
        }
        let model = ChatImageInputModel(service: chatTestService(harness))
        XCTAssertTrue(model.isReady)
        await model.uploadPending()
        XCTAssertFalse(model.isUploading)
        XCTAssertEqual(try XCTUnwrap(model.takeReady()).count, 0)
        XCTAssertEqual(try XCTUnwrap(model.takeReady()).count, 0, "重复接管空草稿仍应无副作用")
        XCTAssertTrue(harness.requests.isEmpty)
    }
}
