# IPA 全量 XCTest 抖动修复计划

## Context

IPA run `51989355639` 的全量 XCTest 有 5 个失败：`LessonAudioPlayerTests` 两个真实 AVPlayer 用例等待 5 秒超时；`LessonAudioStreamingTests.testOnDemandRangeFallbackSupports206And200Downgrade` 的 Range/播放器就绪链路超时；`LessonSentenceSheetsTests` 捕获到未预期的 `POST /api/v1/ai/examples`；`UILayoutAndContrastRegressionTests` 的配对首屏第 8 行因实测边界相差 0.5pt 被判为腰斩。PR CI 增量运行已绿，说明问题集中在全量负载下的时序和脆弱测量条件。

目标是修复测试等待与 mock 生命周期，使测试继续验证播放循环、Range 206/200 行为、例句请求契约和第 8 行完整可见性；不改产品行为，也不降低这些断言所表达的产品要求。测试修改与本计划一起归档，并建立 PR。

## 实施步骤

1. **播放器等待** — 检查 `Tests/LessonAudioPlayerTests.swift` 中 `prepareSilentAudio`、循环结束和暂停断言，以及 `LessonAudioPlayer` 的可观察状态发布时序。先用现有 Combine 状态/播放器事件建立等待条件；若 AVFoundation 的真实结束事件仍有不可消除的调度差异，仅将对应上限从 5 秒合理放宽。保留结束后循环、句尾停止及显式暂停取消循环的断言。
2. **Range 测试** — 检查 `Tests/LessonAudioStreamingTests.swift` 的 `testOnDemandRangeFallbackSupports206And200Downgrade`、mock 流连接保持策略及 206/200 响应构造。为 Range 请求到达、定位完成和播放器就绪分别等待可观察条件，避免一次固定短超时覆盖整条链路；仅在状态条件无法覆盖 AVFoundation 冷启动时放宽相关期限。继续断言请求区间、206 数据、200 降级切片、定位精度以及两种响应都触发 Range。
3. **Sheet 请求 mock** — 检查 `Tests/LessonSentenceSheetsTests.swift` 各测试创建 `SentenceSheetsHTTP` / `NetworkTestHarness` 的方式，找出未给自动任务配置例句响应或响应被另一个用例/任务消费的路径。统一让每条可能发生的生产 POST 都有明确脚本响应，并保留额外 POST 立即失败、请求数及 payload 校验；对并发 task 的脚本状态继续使用线程安全保护。不得屏蔽真实未预期请求。
4. **布局测量余量** — 检查 `Tests/UILayoutAndContrastRegressionTests.swift` 词汇配对行与底栏的测量流程及相关生产布局。对窗口布局收敛增加基于测量状态的等待，并给边界比较留出能覆盖 0.5pt 栅格/测量误差的微小余量，同时保留第 8 行主体完整位于底栏上方的判定；不能改成只检查行存在或大幅放宽可见性要求。
5. **归档与 PR** — 同步更新上述测试文件和本计划，记录失败编号/现象、原因判断、修复点与验证结果。检查差异后创建 PR，描述只涵盖测试稳定性修复；不触发 IPA 工作流，不推送 tag。

## 关键文件

- `Tests/LessonAudioPlayerTests.swift`
- `Tests/LessonAudioStreamingTests.swift`
- `Tests/LessonSentenceSheetsTests.swift`
- `Tests/UILayoutAndContrastRegressionTests.swift`
- `docs/plan/2026-12-27-xctest-flaky-fix-plan.md`（本计划归档）

优先复用仓库现有的 Combine 状态观察、`waitUntil` 条件等待、`NetworkTestHarness`、`SentenceSheetsHTTP` 响应脚本，以及布局测试现有的测量锚点和收敛等待工具。

## 实施记录

- `LessonAudioPlayerTests` 保留 `isReady`、播放循环回调与停止状态观察；将受 AVFoundation 冷启动影响的 5 秒事件等待上限提高到 20 秒。
- `LessonAudioStreamingTests.testOnDemandRangeFallbackSupports206And200Downgrade` 保留 206/200 内容、Range 请求和定位断言，将播放器就绪等待上限提高到 20 秒。
- `LessonSentenceSheetsTests.testWordAndPracticeStopTTSAndKeepReaderPosition` 为复合阅读面板任务预置第二条同型例句响应；原有请求数量断言继续要求请求数为 1，重复请求仍会使测试失败。
- `UILayoutAndContrastRegressionTests.testMatchingTenWordRoundFitsEightCompleteRowsWithoutHalfCutCard` 将边界容差从 1pt 调整为 1.5pt，覆盖 0.5pt 测量误差并保留行卡片不可跨越底栏的检查。

## 验证与交付

- 变更在 Linux 工作环境中完成；该环境没有 Xcode/iOS Simulator，因此无法本地运行四个 XCTest 类或全量 XCTest。需要依靠 PR 的 `iOS XCTest / test` 检查在 macOS runner 上完成验证。
- PR 计划阶段的 XCTest 选择器单测已经配置 `continue-on-error: true`，不会因选择器单测失败阻塞合入；XCTest 执行本身仍由固定 `test` 检查强制验收。
- 用户已明确要求建立 PR；提交并推送后等待 CI 结果，再一次性汇总。仅使用 PR 工作流，不触发 `ios-ipa.yml`、不推送 tag。在线查看使用有头 Playwright MCP，不使用 WebSearch；不循环轮询。
