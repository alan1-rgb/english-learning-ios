# Phase 2.2：课文紧凑句行与三档语言偏好

## 基线与边界

- 基线为 `ab5c354df302a05f82b08cf5f33277590652e569`，已包含 PR #31（`f154f83`）和 PR #30（`ab5c354`）。从更新后的 `main` 创建 `feature/lesson-compact-rows`。
- 实施前检查了 `TTSReadingPreferences` 和 `SettingsModel`：前者已有按 API origin + 登录用户名隔离的本机偏好，后者管理服务端时区。因此语言只写入前者的 `lessonLanguage` 字段，默认双语。
- `LessonView.audioArea`、`LessonPlayerControls`、`LessonAudioPlayer` 与 `LessonModel` 保持基线原样，不涉及 Phase 2.1 播放器。
- 纯听力／隐藏全文属于 Phase 2.3 盲听模式，本阶段不实现。语言切换不包含全文隐藏、播放揭示或揭示记录。

## 紧凑呈现与参数来源

- 移除每句圆角卡片、卡片内边距和常驻的两块操作区。英文与译文拼为一个 `Text`，译文同行小字；每句之间使用系统 `Divider`，句行间距为零。当前句使用既有 `surfaceBlue` 背景及辅助功能选中状态。
- 英文使用 `Typography.bodyTextMedium`（字号 16、目标行高 20、字距 -0.3），译文使用 `bodyTextSmall`（字号 14、目标行高 20、字距 -0.3）。最小文字行高来自 `bodyTextMedium.lineHeight`，通过 `ScaledMetric` 跟随 Dynamic Type。实际字体需要更大空间时允许增高，不把整行目标高度误当额外 `lineSpacing`。
- **Speaker Table Views（nodeId `101:759`）未读到。** 上述参数全部回退现有 Typography 令牌，没有 Table Views 行高或字号实测依据，也没有新增视觉数值。排版来源为本机 `figma-read2/speaker-values-20261208.md` 的 Typography 记录。
- 英文使用 `textPrimary`，小字译文使用已有 `textTertiary`；后者是原 iOS 补充色，不声称是 Speaker 新实测值。
- 每句是一个列表条目。普通短句为一行，长句与辅助大字体自然折行，不截断正文或缩小用户设置的字体。
- 句尾操作按钮按需展开原有“AI 例句”和“跟读”，复用原始 lesson ID、版本、零基句索引和能力门控。收起或切换面板会取消例句操作、停止跟读并保留已有草稿。正文播放与操作按钮分离。

## 三档语义与持久化

| 档位 | 正文显示 |
| --- | --- |
| 双语 | 英文 + 同行小字译文 |
| 仅英文 | 仅英文，不显示译文 |
| 仅译文 | 仅译文；缺失时显示“暂无译文”，不回退英文 |

- 菜单严格只有三档，选中句子、播放、切换 Tab 均不改变所选语言的显示范围。未选中的语言不进入正文 `Text` 或辅助功能文本。
- 课文页直接观察 `TTSReadingPreferences`，不依赖外层 `AuthSession` 转发子对象更新，也不另建一份页面存储。
- 旧 JSON 缺字段、null 或未知档位回退双语，保留朗读前瞻和口音；退出、重新登录、token 恢复与 origin 隔离沿用已有机制。
- 本分支早期若已保存 `hidden`，兼容恢复为 `english`，表示仅英文；下次保存任一本机偏好时写回规范值。此兼容不在枚举或菜单中保留第四档。
- 本机无 Web 副本，不声称直接读取或逐行复刻 `LessonReader.vue`。当前语义以任务方最终三档要求为准。

## 验证记录

- `validate_scaffold`：工程配置、资源、颜色令牌和图标校验通过。
- 相对基线的 7 个 Swift 文件经 tree-sitter Swift 语法解析通过；这不等同于 Swift 类型检查。
- `git diff --check` 通过。
- 与 `ab5c354` 比对：`audioArea` 至 `LessonView.swift` 文件结尾完全一致；播放器模型、`Tokens.swift`、`SettingsModel`、`project.yml`、workflow 均未修改。
- 当前新增 6 个 XCTest：2 个三档展示／缺译文测试，4 个偏好回归测试（含旧 `hidden` 值兼容）。现有 XcodeGen 源目录和 scheme 自动收录。
- 首次 CI `48014556162` 被基线已有的 `FeedbackComponentsPreview.swift:49` 编译错误阻塞（`Generic parameter 'R' could not be inferred`），XCTest 总计 0。本 PR 局部移除预览对只读 `accessibilityReduceMotion` 的写入，减弱动态效果改由 Simulator 系统设置控制。最新三档提交的 CI 链接与结果见 PR。

尚未完成的真实运行验收：

- 本机为 Linux，没有 Swift、Xcode 或 iOS Simulator，无法在本机执行依赖 SwiftUI/UIKit 的 XCTest 或实际 App。真实 XCTest 通过现有 macOS workflow 执行，结果以对应提交的 `.xcresult` 和计数摘要为准。
- 尚无同一 NCE 课的 iOS / Web 移动端三档并排截图；未使用 HTML 模拟图、设计稿或组件预览充当真实截图，未标记复测通过。
- 本次只更新 PR，不合入。由复测方完成验收后决定合入，不以等待 CI 为合入前置。

## 复测步骤

1. 在 macOS/iPhone 与 Web 移动端打开同一 NCE 课，核对课文版本和句子顺序一致。
2. 按双语、仅英文、仅译文切换，每档保存一张真实并排截图。截图呈现两端档位、课名和相同句段，文件名建议为 `nce-bilingual.png`、`nce-english.png`、`nce-translation.png`。
3. 点选下一句、重复点选、整篇播放、跳播、TTS 播放及切换 Tab，核对所选语言始终保持，不出现全文隐藏或自动揭示。
4. 检查例句和跟读的展开／收起、能力不可用、录音中收起与切档，确认没有不可见的声音继续播放，正文点按与句尾操作不串触。
5. 退出重进、重启、切换账号，检查三档偏好；旧 `hidden` 值恢复为仅英文，旧前瞻和口音保持。额外覆盖缺译文、长句、小屏、辅助大字号、浅深色和 VoiceOver。
6. 对照播放器基线检查底栏及列表后部句子的自动滚动定位；检查最新提交的 XCTest 执行数非零、失败数为零，并保留 `.xcresult`。
