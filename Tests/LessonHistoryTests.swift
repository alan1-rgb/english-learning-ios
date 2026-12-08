import Foundation
import XCTest
@testable import EnglishLearning

/// 历史仓库属于主线程状态；测试直接调用真实仓库，使用临时 suite 隔离账号和磁盘数据。
@MainActor
final class LessonHistoryTests: XCTestCase {
    private let origin = "https://history.example.invalid"

    func testUnboundStoreDoesNotRecordWithoutVerifiedIdentity() throws {
        let defaults = try isolatedDefaults()
        let store = LessonHistoryStore(defaults: defaults, origin: origin)
        // 没有登录身份时，即使代次正确，也不能把打开的课文归到任意账号。
        store.record(lesson("unbound"), generation: store.generation)
        XCTAssertTrue(store.entries.isEmpty)
        store.restore(token: "unknown-token")
        store.record(lesson("unverified"), generation: store.generation)
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("english-learning:lesson-history:") })
    }

    func testReopeningMovesEntryToFrontAndReplacesTitleVersionAndStatus() throws {
        let defaults = try isolatedDefaults()
        let store = LessonHistoryStore(defaults: defaults, origin: origin)
        store.activate(username: "alice", token: "token")
        store.record(lesson("first", title: "旧标题"), generation: store.generation)
        store.record(lesson("second"), generation: store.generation)
        let updated = lesson("first", title: "新标题", version: 2,
                             progress: progress(version: 2, completed: true))
        // 重开同一 ID 应替换整个快照，而不是留下重复行或只改变显示顺序。
        store.record(updated, generation: store.generation)
        XCTAssertEqual(store.entries.map(\.id), ["first", "second"])
        XCTAssertEqual(store.entries.first, LessonHistoryEntry(lesson: updated))
        XCTAssertEqual(store.entries.first?.title, "新标题")
        XCTAssertEqual(store.entries.first?.version, 2)
        XCTAssertEqual(store.entries.first?.status, .completed)
    }

    func testHistoryKeepsLatestHundredAndReopeningDoesNotEvictAnotherEntry() throws {
        let defaults = try isolatedDefaults()
        let store = LessonHistoryStore(defaults: defaults, origin: origin)
        store.activate(username: "alice", token: "token")
        for index in 1...105 {
            store.record(lesson(String(index)), generation: store.generation)
        }
        // 超过上限后只淘汰最久未打开的五条，并完整比较顺序以发现截取方向错误。
        XCTAssertEqual(store.entries.map(\.id), (6...105).reversed().map { String($0) })
        store.record(lesson("6", title: "再次打开"), generation: store.generation)
        XCTAssertEqual(store.entries.map(\.id), ["6"] + (7...105).reversed().map { String($0) })
        XCTAssertEqual(store.entries.count, 100)
        let restarted = LessonHistoryStore(defaults: defaults, origin: origin)
        restarted.restore(token: "token")
        XCTAssertEqual(restarted.entries, store.entries, "磁盘中的历史也必须遵守上限和最新顺序")
    }

    func testRecreatedStoreRestoresSnapshotsAndCanPersistFurtherRecords() throws {
        let defaults = try isolatedDefaults()
        let first = LessonHistoryStore(defaults: defaults, origin: origin)
        first.activate(username: "alice", token: "token")
        first.record(lesson("one", progress: progress(completed: false)), generation: first.generation)
        first.record(lesson("two", progress: progress(completed: true)), generation: first.generation)
        let restored = LessonHistoryStore(defaults: defaults, origin: origin)
        XCTAssertTrue(restored.entries.isEmpty, "构造对象还没有验证 token，不能立即展示账号数据")
        restored.restore(token: "token")
        XCTAssertEqual(restored.entries, first.entries)
        // 恢复不仅要读出数据，还必须恢复写入归属；再次重建才能证明新记录确实持久化。
        restored.record(lesson("three"), generation: restored.generation)
        let again = LessonHistoryStore(defaults: defaults, origin: origin)
        again.restore(token: "token")
        XCTAssertEqual(again.entries, restored.entries)
        XCTAssertEqual(again.entries.map(\.id), ["three", "two", "one"])
    }

    func testAccountsKeepSeparateSnapshotsEvenForSameLessonID() throws {
        let defaults = try isolatedDefaults()
        let store = LessonHistoryStore(defaults: defaults, origin: origin)
        store.activate(username: "alice", token: "alice-token")
        let aliceLesson = lesson("shared", title: "A 的快照", progress: progress(completed: true))
        store.record(aliceLesson, generation: store.generation)
        store.activate(username: "bob", token: "bob-token")
        XCTAssertTrue(store.entries.isEmpty)
        let bobLesson = lesson("shared", title: "B 的快照", progress: progress(completed: false))
        store.record(bobLesson, generation: store.generation)
        // 故意使用相同课文 ID，防止测试只靠不同 ID 掩盖跨账号覆盖问题。
        store.activate(username: "alice", token: "alice-new-token")
        XCTAssertEqual(store.entries, [LessonHistoryEntry(lesson: aliceLesson)])
        store.activate(username: "bob", token: "bob-new-token")
        XCTAssertEqual(store.entries, [LessonHistoryEntry(lesson: bobLesson)])
    }

    func testChangingTokenForSameUsernameRestoresHistoryAndRebindsIdentity() throws {
        let defaults = try isolatedDefaults()
        let store = LessonHistoryStore(defaults: defaults, origin: origin)
        store.activate(username: "alice", token: "old-token")
        store.record(lesson("one"), generation: store.generation)
        let expected = store.entries
        let relogin = LessonHistoryStore(defaults: defaults, origin: origin)
        relogin.activate(username: "alice", token: "new-token")
        XCTAssertEqual(relogin.entries, expected, "历史跟随用户名，不能跟随每次变化的 token")
        let restarted = LessonHistoryStore(defaults: defaults, origin: origin)
        restarted.restore(token: "old-token")
        XCTAssertTrue(restarted.entries.isEmpty, "旧 token 不再匹配最新的登录身份")
        restarted.restore(token: "new-token")
        XCTAssertEqual(restarted.entries, expected)
    }

    func testWrongTokenClearsActiveHistoryAndCannotOverwriteAccount() throws {
        let defaults = try isolatedDefaults()
        let store = LessonHistoryStore(defaults: defaults, origin: origin)
        store.activate(username: "alice", token: "correct-token")
        store.record(lesson("saved"), generation: store.generation)
        let expected = store.entries
        store.restore(token: "wrong-token")
        XCTAssertTrue(store.entries.isEmpty)
        // 使用失配后的新代次，专门验证账号归属也已解除，而不只是依赖旧代次拦截。
        store.record(lesson("must-not-save"), generation: store.generation)
        XCTAssertTrue(store.entries.isEmpty)
        store.restore(token: "correct-token")
        XCTAssertEqual(store.entries, expected)
    }

    func testOriginsIsolateHistoryIdentityAndReset() throws {
        let defaults = try isolatedDefaults()
        let first = LessonHistoryStore(defaults: defaults, origin: origin)
        first.activate(username: "alice", token: "same-token")
        first.record(lesson("first-origin"), generation: first.generation)
        let secondOrigin = "https://other.example.invalid"
        let second = LessonHistoryStore(defaults: defaults, origin: secondOrigin)
        second.restore(token: "same-token")
        XCTAssertTrue(second.entries.isEmpty, "相同 token 不能跨服务器恢复身份")
        second.activate(username: "alice", token: "same-token")
        XCTAssertTrue(second.entries.isEmpty, "相同用户名在不同服务器有各自的历史")
        second.record(lesson("second-origin"), generation: second.generation)
        let restoredSecond = LessonHistoryStore(defaults: defaults, origin: secondOrigin)
        restoredSecond.restore(token: "same-token")
        XCTAssertEqual(restoredSecond.entries.map(\.id), ["second-origin"])
        second.reset()
        let restoredFirst = LessonHistoryStore(defaults: defaults, origin: origin)
        restoredFirst.restore(token: "same-token")
        XCTAssertEqual(restoredFirst.entries.map(\.id), ["first-origin"], "退出另一服务器不能删除当前服务器身份")
    }

    func testResetUnbindsIdentityRejectsLateWritesAndPreservesAccountHistory() throws {
        let defaults = try isolatedDefaults()
        let store = LessonHistoryStore(defaults: defaults, origin: origin)
        store.activate(username: "alice", token: "token")
        store.record(lesson("saved"), generation: store.generation)
        let oldGeneration = store.generation
        store.reset()
        XCTAssertNotEqual(store.generation, oldGeneration)
        XCTAssertTrue(store.entries.isEmpty)
        // 退出前的请求和退出后新发起的请求都不能写；重新登录仍应保留此前的有效记录。
        store.record(lesson("late"), generation: oldGeneration)
        store.record(lesson("unbound"), generation: store.generation)
        XCTAssertTrue(store.entries.isEmpty)
        let restarted = LessonHistoryStore(defaults: defaults, origin: origin)
        restarted.restore(token: "token")
        XCTAssertTrue(restarted.entries.isEmpty)
        restarted.activate(username: "alice", token: "new-token")
        XCTAssertEqual(restarted.entries.map(\.id), ["saved"])
    }

    func testPreviousAccountGenerationCannotWriteIntoNewAccount() throws {
        let defaults = try isolatedDefaults()
        let store = LessonHistoryStore(defaults: defaults, origin: origin)
        store.activate(username: "alice", token: "alice-token")
        let aliceGeneration = store.generation
        store.record(lesson("alice"), generation: aliceGeneration)
        store.activate(username: "bob", token: "bob-token")
        XCTAssertNotEqual(store.generation, aliceGeneration)
        // 模拟 A 的网络请求在 B 登录后才返回；迟到内容不能混入 B 的本机历史。
        store.record(lesson("late-alice"), generation: aliceGeneration)
        XCTAssertTrue(store.entries.isEmpty)
        store.record(lesson("bob"), generation: store.generation)
        let restarted = LessonHistoryStore(defaults: defaults, origin: origin)
        restarted.restore(token: "bob-token")
        XCTAssertEqual(restarted.entries.map(\.id), ["bob"])
        store.activate(username: "alice", token: "alice-new-token")
        XCTAssertEqual(store.entries.map(\.id), ["alice"])
    }

    func testRestoreInvalidatesPreviouslyCapturedGeneration() throws {
        let defaults = try isolatedDefaults()
        let store = LessonHistoryStore(defaults: defaults, origin: origin)
        store.activate(username: "alice", token: "token")
        let beforeRestore = store.generation
        store.restore(token: "token")
        // 即使恢复的仍是同一账号，恢复前持有的请求代次也不能继续写入。
        XCTAssertNotEqual(store.generation, beforeRestore)
        store.record(lesson("stale"), generation: beforeRestore)
        XCTAssertTrue(store.entries.isEmpty)
        store.record(lesson("current"), generation: store.generation)
        XCTAssertEqual(store.entries.map(\.id), ["current"])
    }

    func testFailedHistoryWriteStillUpdatesMemoryWithoutThrowing() throws {
        let defaults = try isolatedDefaults()
        var rejectWrites = false
        var failedWrites = 0
        let store = LessonHistoryStore(defaults: defaults, origin: origin) { data, key in
            if rejectWrites {
                failedWrites += 1
                throw CocoaError(.fileWriteNoPermission)
            }
            defaults.set(data, forKey: key)
        }
        store.activate(username: "alice", token: "token")
        store.record(lesson("saved"), generation: store.generation)
        rejectWrites = true
        // 写入器确实抛错，但仓库的非抛出 API 应吞掉错误，保证页面立即看见新快照。
        XCTAssertNoThrow(store.record(lesson("memory-only"), generation: store.generation))
        XCTAssertEqual(failedWrites, 1)
        XCTAssertEqual(store.entries.map(\.id), ["memory-only", "saved"])
        let restarted = LessonHistoryStore(defaults: defaults, origin: origin)
        restarted.restore(token: "token")
        XCTAssertEqual(restarted.entries.map(\.id), ["saved"], "失败的持久化不能被误认为已成功写盘")
    }

    func testFailedIdentityWriteDoesNotRestorePreviousAccount() throws {
        let defaults = try isolatedDefaults()
        let previous = LessonHistoryStore(defaults: defaults, origin: origin)
        previous.activate(username: "alice", token: "alice-token")
        previous.record(lesson("alice"), generation: previous.generation)
        var attempts = 0
        let failing = LessonHistoryStore(defaults: defaults, origin: origin) { _, _ in
            attempts += 1
            throw CocoaError(.fileWriteNoPermission)
        }
        // B 登录时身份写入失败也不能残留 A 的可恢复映射；当前会话仍可在内存记录 B。
        XCTAssertNoThrow(failing.activate(username: "bob", token: "bob-token"))
        XCTAssertNoThrow(failing.record(lesson("bob"), generation: failing.generation))
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(failing.entries.map(\.id), ["bob"])
        let restarted = LessonHistoryStore(defaults: defaults, origin: origin)
        restarted.restore(token: "alice-token")
        XCTAssertTrue(restarted.entries.isEmpty)
        restarted.activate(username: "alice", token: "new-token")
        XCTAssertEqual(restarted.entries.map(\.id), ["alice"], "身份失效不代表删除账号历史")
    }

    func testMissingAndNullProgressDecodeToUnknownHistoryStatus() throws {
        // 缺少字段与显式 null 是不同 JSON 输入；两者都不能被默认进度误标为 learning。
        let fixtures = [
            #"{"id":"one","courseId":"course","title":"课文","version":2,"sentences":[]}"#,
            #"{"id":"one","courseId":"course","title":"课文","version":2,"sentences":[],"progress":null}"#
        ]
        for json in fixtures {
            let detail = try JSONDecoder().decode(LessonDetail.self, from: Data(json.utf8))
            XCTAssertNil(detail.progress)
            XCTAssertNil(LessonHistoryEntry(lesson: detail).status)
        }
    }

    func testOldProgressVersionDoesNotProduceCompletedOrLearningStatus() {
        // 旧版 completed 为 true 或 false 都必须失效，不能只清除已完成这一种状态。
        for completed in [true, false] {
            let detail = lesson("one", version: 2, progress: progress(version: 1, completed: completed))
            XCTAssertNil(LessonHistoryEntry(lesson: detail).status)
        }
    }

    func testMatchingProgressVersionProducesCompletedAndLearningStatus() {
        let completed = lesson("done", version: 2, progress: progress(version: 2, completed: true))
        let learning = lesson("learning", version: 2, progress: progress(version: 2, completed: false))
        // 只有正文版本相同，服务端完成标记才可转换成历史中的两种已知状态。
        XCTAssertEqual(LessonHistoryEntry(lesson: completed).status, .completed)
        XCTAssertEqual(LessonHistoryEntry(lesson: learning).status, .learning)
    }

    func testEncodingContainsExactlyFiveFieldsAndExplicitNullStatus() throws {
        let entry = LessonHistoryEntry(lesson: lesson("one", title: "快照", version: 3))
        let data = try JSONEncoder().encode(entry)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        // 可选值默认可能被编码器省略；显式检查 key 和 NSNull，保证五字段格式及正文不外泄。
        XCTAssertEqual(Set(json.keys), Set(["id", "courseId", "title", "version", "status"]))
        XCTAssertEqual(json["id"] as? String, "one")
        XCTAssertEqual(json["courseId"] as? String, "course")
        XCTAssertEqual(json["title"] as? String, "快照")
        XCTAssertEqual(json["version"] as? Int, 3)
        XCTAssertTrue(json["status"] is NSNull)
        XCTAssertEqual(try JSONDecoder().decode(LessonHistoryEntry.self, from: data), entry)
    }

    func testUpgradeMigratesReadingIdentityAndKeepsHistoryAfterTokenChange() throws {
        let defaults = try isolatedDefaults()
        let preferences = TTSReadingPreferences(defaults: defaults, origin: origin)
        preferences.activate(username: "alice", token: "existing-token")
        let upgraded = LessonHistoryStore(defaults: defaults, origin: origin)
        // 旧版仅保存朗读身份；首次升级必须在没有 history.activate 的情况下恢复写入归属。
        upgraded.restore(token: "existing-token")
        upgraded.record(lesson("after-upgrade"), generation: upgraded.generation)
        XCTAssertEqual(upgraded.entries.map(\.id), ["after-upgrade"])
        preferences.reset()
        let restarted = LessonHistoryStore(defaults: defaults, origin: origin)
        restarted.restore(token: "existing-token")
        XCTAssertEqual(restarted.entries, upgraded.entries, "迁移后应有独立历史身份，不再依赖朗读映射")
        restarted.activate(username: "alice", token: "new-token")
        XCTAssertEqual(restarted.entries, upgraded.entries, "迁移生成的账号空间应与正常登录完全一致")
        let relaunch = LessonHistoryStore(defaults: defaults, origin: origin)
        relaunch.restore(token: "new-token")
        XCTAssertEqual(relaunch.entries, upgraded.entries)
    }

    func testUpgradeRejectsWrongTokenWithoutCreatingWritableHistory() throws {
        let defaults = try isolatedDefaults()
        let preferences = TTSReadingPreferences(defaults: defaults, origin: origin)
        preferences.activate(username: "alice", token: "correct-token")
        let upgraded = LessonHistoryStore(defaults: defaults, origin: origin)
        upgraded.restore(token: "wrong-token")
        upgraded.record(lesson("rejected"), generation: upgraded.generation)
        XCTAssertTrue(upgraded.entries.isEmpty)
        // 随后用正确 token 才允许写入，证明失配尝试没有污染迁移后的账号历史。
        upgraded.restore(token: "correct-token")
        XCTAssertTrue(upgraded.entries.isEmpty)
        upgraded.record(lesson("accepted"), generation: upgraded.generation)
        XCTAssertEqual(upgraded.entries.map(\.id), ["accepted"])
    }

    func testUpgradeRejectsReadingIdentityFromDifferentOrigin() throws {
        let defaults = try isolatedDefaults()
        let preferences = TTSReadingPreferences(defaults: defaults, origin: origin)
        preferences.activate(username: "alice", token: "same-token")
        let other = LessonHistoryStore(defaults: defaults, origin: "https://other.example.invalid")
        // 两个仓库共享 suite 和 token，但 origin 不同，不能借用另一服务器的朗读身份。
        other.restore(token: "same-token")
        other.record(lesson("rejected"), generation: other.generation)
        XCTAssertTrue(other.entries.isEmpty)
        let matching = LessonHistoryStore(defaults: defaults, origin: origin)
        matching.restore(token: "same-token")
        matching.record(lesson("accepted"), generation: matching.generation)
        XCTAssertEqual(matching.entries.map(\.id), ["accepted"])
        other.activate(username: "alice", token: "same-token")
        XCTAssertTrue(other.entries.isEmpty)
    }

    /// 随机 suite 使并行测试互不覆盖；teardown 即使断言失败也会清理，不碰用户的 standard。
    private func isolatedDefaults() throws -> UserDefaults {
        let name = "LessonHistoryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    /// 默认没有进度，避免夹具无意中把所有“打开过”的课文都标成 learning。
    private func lesson(_ id: String, title: String = "课文", version: Int = 1,
                        progress: LessonProgress? = nil) -> LessonDetail {
        LessonDetail(id: id, courseId: "course", title: title, version: version,
                     sentences: [LessonSentence(text: "Hello", translation: "你好", startMs: nil, endMs: nil)],
                     progress: progress)
    }

    /// 为需要进度的测试显式指定完成标记，正文版本可单独调整以构造过期快照。
    private func progress(version: Int = 1, completed: Bool) -> LessonProgress {
        LessonProgress(contentVersion: version, sentenceIndex: 0, positionMs: 0, completed: completed)
    }
}
