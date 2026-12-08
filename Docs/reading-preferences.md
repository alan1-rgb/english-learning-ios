# Phase 2.3 阅读偏好与课文完成状态

## 基线与合并约定

- 从 `ab5c354df302a05f82b08cf5f33277590652e569` 新建 `feature/reading-preferences`；包含 PR #31 与 PR #30。
- 已核对并行 Phase 2.2 `feature/lesson-compact-rows` 的 `8144685`：唯一持久化字段为 `lessonLanguage`，值为 `bilingual / english / translation / hidden`。本分支使用同名枚举与字段，`showTranslation` 只是绑定到该字段的计算属性，不写入 JSON，也不增加语言选择器。开关主动切换映射为双语/仅英文；未改变布尔值时保留仅译文/隐藏模式。合入时三路合并保留一份枚举和字段，2.2 的行展示和语言选择界面归 2.2 所有。
- 本分支仅开 PR，不合入；复测和合入由合入方负责，不以等待 CI 为前置条件。

## 行为

课文页与设置页「阅读偏好（本机）」使用同一个 `LessonReadingPreferenceControls`，全部复用 `AppToggleStyle`。`TTSReadingPreferences` 在原有账号 JSON 内保存以下字段；按 API origin 与登录用户名隔离，修改立即落盘，退出不删除账号记录。

| 字段 | 默认 | 行为 |
| --- | --- | --- |
| `largeText` | `false` | 课文原文与译文使用 `designFont` 和 Dynamic Type；开启后至少采用 `.xxxLarge`，更大的系统辅助功能字号仍有效。 |
| `lessonLanguage` | `bilingual` | 通过计算属性 `showTranslation` 供开关绑定，与 2.2 共用唯一持久化键；关闭译文时不构建译文视图。 |
| `autoNext` | `true` | 从选中句连续播放至末尾；关闭后只播放当前句。修改时停止当前队列，下次播放采用新值。 |
| `blindMode` | `false` | 隐藏正文、译文、跟读和例句区域，保留标题、偏好、完成按钮、播放和不含正文的换句操作。不会改写 `showTranslation`。当前没有视频画面。 |

旧 JSON 缺少新字段时使用默认值，保留原有 `lookAhead` 与 `pronunciationAccent`。这些偏好不进入服务端时区 PATCH 请求。

有原音频时复用 `LessonAudioPlayer` 已有的 `forwardPlaybackEndTime` 句末边界；没有原音频时使用现有 TTS 队列并保留原始句子索引。单句原音频需要合法时间轴；缺失时提示开启自动下一句播放整段，不假装知道句末。盲听中仍可用上一句、下一句切换，单句模式不会因正文隐藏而失去入口。

## 完成保存契约

实施前核对了 iOS `LessonsService`、`LessonProgressSaver` 与本机可用的后端 `ContentController`、`ContentService`、`ContentDtos`、`ContentMapper` 源码；没有使用真实账号写入线上进度。

按钮使用现有 `PUT /api/v1/me/lessons/{id}/progress`，四字段保持为 `contentVersion`、`sentenceIndex`、`positionMs`、`completed`。后端允许任何合法句子索引标记完成，不要求位于最后一句；空课文没有合法索引，按钮禁用。保存保留当前位置，只把 `completed` 置为 `true`。

`LessonProgressSaver.flush()` 增加可忽略的布尔结果，原有自动补存调用无需处理。手动操作通过 `flushCompletion()` 立即排入同一串行队列，等待旧请求结束再保存完成快照；完成快照确认后立即结束操作，不追赶持续播放的新位置，后续 tick 继续走原节流。界面区分保存中、已完成和待重试；失败保留完成意图并明确提示尚未同步。409 仍停止旧版本写入，提供刷新课文入口；新正文版本不继承旧完成态。

## 验证与复测

已添加 XCTest 覆盖：偏好重建/重新登录/账号与 origin 隔离、旧 JSON 迁移、盲听不改写译文键、TTS 自动下一句/单句/停止后的迟到回调、手动完成恢复/换句后保留/无媒体与空课文、保存队列旧请求顺序、失败重试和 409 恢复。

Linux 本地使用以下静态校验；它们不能证明 Swift 类型检查、XCTest、AVPlayer 或 SwiftUI 实际运行通过：

```sh
.venv/bin/python -I Scripts/validate_scaffold.py .
git diff --check
```

另外用虚拟环境内已有的 `tree-sitter-swift` 解析全部 Swift 文件。实际 XCTest 由现有 `ios-ipa.yml` 的 macOS 模拟器任务运行；该 workflow 不监听 PR，因此在推送分支后手动 dispatch 分支。

设备或模拟器复测步骤：

1. 在设置页修改四个开关，进入课文核对一致；返回重进、重启 App、退出后重新登录同账号，值保持。另一账号使用独立默认值。
2. 显示译文关闭时不显示中文；开启盲听后不显示原文、译文、跟读原句或例句，VoiceOver 不可访问隐藏内容。关闭盲听后恢复原译文选择。
3. 系统普通字号下开启大字号，正文放大；系统辅助功能字号高于 `.xxxLarge` 时仍按系统字号显示。检查小屏、深色与长译文。
4. 有时间轴原音频和无媒体 TTS 各检查自动下一句开/关、点击第二句、句末停止、最后一句、暂停恢复、拖动和返回重进；盲听时通过换句按钮操作。缺失时间轴时核对提示。
5. 在中间句点击「标记本课完成」，看到保存中及「本课已完成」，返回重进后保留。断网保存出现重试提示；恢复网络后可重试。正文版本变更时刷新再标记，不上传旧索引。

尚需真实 iOS 复测的部分包括 SwiftUI 即时刷新、Dynamic Type 布局、VoiceOver 和 AVPlayer 精确句末停止；本机没有 Xcode 或 iOS Simulator。
