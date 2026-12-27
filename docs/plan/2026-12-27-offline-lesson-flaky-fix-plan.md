# 离线课文音频清理 XCTest 抖动修复计划

## Context（背景）

`main` 基线 `1841777`。IPA CI [run 52086580751](https://github.com/alan1-rgb/english-learning-ios/actions/runs/52086580751) 的 1,326 项 XCTest 中，唯一失败是 `OfflineLessonReadListenTests.testClearGenerationPreventsInFlightTextAndAudioWriteBack`：在 `Tests/OfflineLessonReadListenTests.swift:818` 断言「独占临时文件应在播放器 reset 后删除」失败，4.865 秒是整条用例的耗时，不是删除耗时。

`LessonsService` 拒绝跨 `clearGeneration` 写回时，会交出 `.ownedTemporary` 文件（`Features/Lessons/LessonsService.swift:473–506`）。`LessonAudioPlayer.reset()` 同步拆掉音源，但真正的 `removeItem` 排入后台 `.utility` 队列，`onRelease` 不代表删除完成（`Features/Lessons/LessonAudioPlayer.swift:54–70`、`470–495`）。测试已按文件状态等待，但当前用 `Date` 和 20 毫秒间隔轮询，最多等 3 秒。失败现场只证明断言时文件还在，不能确定是调度延迟还是删除失败。参照 PR #98/#100 按真实状态推进测试的做法，改为等文件删除事件，同时保留实际文件路径的断言。无需改生产代码。

## 实施

1. 在 `Tests/OfflineLessonReadListenTests.swift:813` 把 `waitUntilFileRemoved` 换成测试专用的「监听后 reset 并验证删除」辅助函数，接收 `LessonAudioPlayer` 和目标文件 URL。先确认播放器持有 `.ownedTemporary`，用 `Darwin.open` 的 `O_EVTONLY` 打开文件，也由此确认 `reset()` 前文件存在；再用 `DispatchSource.makeFileSystemObjectSource` 监听该文件的 `.delete`。参考同文件 `waitUntilAudioReady`（805–811 行）的异步等待模式，分别创建注册和删除的 `XCTestExpectation`。先启动监听，用 `XCTWaiter.fulfillment` 确认注册成功后才在 `MainActor` 调用真实 `reset()`，避免漏掉立即发生的删除。注册和删除各设 20 秒防挂上限；正常收到事件立即继续，不固定等待、不轮询。
2. 删除通知仅用于唤醒。事件到达或等待超时后，仍用 `XCTAssertFalse(FileManager.default.fileExists(atPath: …))` 检查原路径。文件残留时提供路径和等待结果；若超时但路径已不存在，不因通知迟到额外报错。打开失败和注册失败单独报告，打开失败附 `errno`。回调只履行期望，不访问播放器，删除期望只履行一次；用 `defer` 取消 DispatchSource，由取消回调关闭文件描述符。补充中文注释解释监听顺序及为何最后仍须检查路径。
3. 两条现有调用都改用新辅助函数：主失败用例（365–370 行）和 `testPlayerOwnershipOwnedTemporaryAndBorrowedCachedAcrossAllThreeCallers` 的独占文件对照（547–554 行）。用 `defer { withExtendedLifetime(player) {} }` 将播放器保留到断言结束，避免把 `deinit` 的清理误认作 `reset()` 的结果。保留正文和音频的在途请求闸门、清空后缓存条目及字节数为零、服务回退所有权、三条借用缓存不删除及归还 pin 的原断言。辅助函数不自行删除文件，不更改产品、共享夹具或 CI 配置。
4. 本轮只写计划。实施时在独立分支上先核对目标路径，再将本计划复制到 `docs/plan/2026-12-27-offline-lesson-flaky-fix-plan.md`，与测试修复一起提交。不推 tag，不触发 IPA 打包或发布。

## 验证

- 实施后运行 `git diff --check` 和 `python3 -I Scripts/validate_scaffold.py .`（按现有 CI 准备 PyYAML）。Linux 不运行 iOS XCTest。
- 在 macOS/iOS Simulator 上复测整个 `OfflineLessonReadListenTests`，覆盖两处调用。可使用 `.github/workflows/ios-tests.yml` 的 `scope=custom`、`only_testing=OfflineLessonReadListenTests`，或复用 `Scripts/run_xctest.sh` 的构建与运行参数。对原失败方法用一次带 `-test-iterations 10` 的 Xcode 调用做重复验证，不使用失败重试。条件允许时在本地做一次不提交的负向验证：临时跳过 `reset()`，保持播放器存活，确认辅助函数仍会因文件残留而失败；随后恢复正常测试。
- 单类绿色不代表覆盖全量负载。若获准做全量，在修复提交上使用 `iOS XCTest` 工作流的 `scope=full`、`shards=1`、`parallel_workers=1`，尽量匹配失败 run 的 runner、Xcode 和 Simulator。全量应无失败；若没跑，明确标记未验证，不用重跑未修的旧 IPA run 代替。
- 长输出重定向到文件，终端只回计数。每个结果包结束后只从 `.xcresult` 提取一次汇总，不循环解析日志；完成后一次性汇总通过、失败和跳过计数及未执行项目。如需联网查询，不使用 WebSearch。
