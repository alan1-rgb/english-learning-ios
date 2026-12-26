# 聊天播放时长缓存 XCTest 抖动修复计划

## 失败现场与范围

PR #99 的 [iOS XCTest run 52002225375](https://github.com/alan1-rgb/english-learning-ios/actions/runs/52002225375) 全量执行 1,315 个测试，唯一失败是 `ChatAudioDurationTests.testActualPlaybackSeedsDurationCacheForLaterHistoryRendering`。原测试在 `Tests/ChatAudioDurationTests.swift:122` 等待「正式播放路径已写入时长」超过 5 秒，XCTest 报告该用例总耗时 25.497 秒。总耗时不等于 AVFoundation 准备耗时；日志不足以确定具体哪一步慢。

只修改该用例和本归档，不修改产品、共享夹具或 CI。保留真实的 `toggleAudio`、鉴权下载 mock、半秒静音 WAV 和 AVFoundation 准备流程。

## 方案与实施

1. 原测试已订阅缓存，但只在成功写入时收到信号，加载失败也会等到超时。参照 PR #98 中 `LessonAudioPlayerTests` 的状态观察方式，在触发播放前订阅 `isLoadingAudio`，跳过订阅和清理旧播放产生的 `false`，只等待本次 `true → false`。状态到达即继续，不固定休眠，不轮询。考虑到失败用例的总耗时，设 30 秒为防挂上限。
2. `ChatHistoryModel.toggleAudio` 在成功写入缓存或记录加载错误后，通过 `defer` 结束加载。此时就检查错误为空、`audio-1` 已缓存 `500 ± 1 ms`，不等待与缓存写入无关的播放结束事件。先断言再调用 `stopAudio()`，避免清空错误或让后续元数据读取补写缓存。
3. 停止播放后调用 `loadAudioDuration` 模拟历史行渲染，要求缓存值与播放阶段完全一致，且整个过程只有一次请求。

## 验证与交付

- 本地 `validate_scaffold.py` 静态校验、`git diff --check` 通过。按两条变更路径运行 `select_xctest_targets.py`，增量范围只选中 `ChatAudioDurationTests`。
- Linux 环境没有 Xcode 和 iOS 模拟器。通过独立 PR 的 `iOS XCTest` 检查验证该类；增量通过不等于已复现全量负载。不触发 IPA 打包。
