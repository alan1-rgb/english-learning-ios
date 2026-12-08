# Phase 2.2：课文紧凑句行与语言偏好

## 基线与边界

- 从远端更新本地 `main`，核对为 `ab5c354df302a05f82b08cf5f33277590652e569`；已包含 PR #31（`f154f83`）和 PR #30（`ab5c354`）。随后创建 `feature/lesson-compact-rows`。
- 实施前检查了 `TTSReadingPreferences` 和 `SettingsModel`：前者已有按 API origin + 登录用户名隔离的本机偏好，后者管理服务端时区设置。因此语言只写入前者的 `lessonLanguage` 字段，默认双语，不修改账号设置接口。
- `LessonView.audioArea`、`LessonPlayerControls`、`LessonAudioPlayer` 与 `LessonModel` 保持基线原样，不涉及 Phase 2.1 播放器。

## 紧凑呈现与参数来源

- 移除每句的圆角卡片、卡片内边距和常驻的两块操作区。英文与译文拼为一个 `Text`，译文同行小字；每句之间使用系统 `Divider`，句行间距为零。当前句使用既有 `surfaceBlue` 背景及辅助功能选中状态。
- 英文使用 `Typography.bodyTextMedium`（字号 16、目标行高 20、字距 -0.3），译文使用 `bodyTextSmall`（字号 14、目标行高 20、字距 -0.3）。最小文字行高来自 `bodyTextMedium.lineHeight`，通过 `ScaledMetric` 跟随 Dynamic Type。实际字体需要更大空间时允许增高，不把整行目标高度误当额外 `lineSpacing`。
- **Speaker 的 Table Views（nodeId `101:759`）未读到。** 上述参数是现有 Typography 令牌回退，没有 Table Views 行高或字号实测依据，没有新增视觉数值。排版来源为本机 `figma-read2/speaker-values-20261208.md` 的 Typography 记录。
- 英文使用 `textPrimary`，小字译文使用已有的 `textTertiary`，以保持可读性；后者是原 iOS 补充色，不声称是 Speaker 新实测值。
- 每句是一个列表条目。普通短句为一行，长句与辅助大字体自然折行，不截断正文、不缩小用户设置的字体。
- 句尾操作按钮按需展开原有“AI 例句”和“跟读”，复用原始 lesson ID、版本、零基句索引和能力门控。收起或切换面板会取消例句操作、停止跟读并保留已有跟读草稿。正文播放与操作按钮分离。

## 四档语义

| 档位 | 未揭示时的正文 | 选中／播放后的正文 |
| --- | --- | --- |
| 双语 | 英文 + 同行小字译文 | 相同 |
| 仅英文 | 仅英文 | 相同，不显示译文 |
| 仅译文 | 仅译文；缺失时显示“暂无译文” | 相同，不回退英文 |
| 隐藏译文 | 两种语言均隐藏，只显示句号与揭示提示 | 揭示该句英文与译文 |

“隐藏译文”的纯听力含义由任务方补充确认，依据 Web `frontend/src/clients/mobile/components/LessonReader.vue` 的 `hidden(index)`、`revealActive()` 及抽屉条件（第 18、138、153、169–170、181 行）。本机无 Web 副本，本次没有直接读取这份 Web 文件，不声称逐行复刻。

- 选中、原音频高亮和 TTS 高亮均可揭示句子，重复选中同一句也可揭示。
- 本次阅读中已揭示的句子保持可见；切换档位、课文或版本时清除旧揭示记录，并揭示有效当前句。揭示记录不持久化，只有档位写入账号本机偏好。
- 隐藏内容不创建 `Text`，因此 VoiceOver 也不会读出尚未揭示的英文或译文。未揭示行不开放可能显示原句的操作面板。本页没有查词抽屉，本次没有添加该入口。
- 课文页直接观察 `TTSReadingPreferences`，不依赖外层 `AuthSession` 转发子对象更新。旧 JSON 缺字段或遇到未知档位时回退双语，仍保留朗读前瞻和口音；退出、重新登录、token 恢复与 origin 隔离沿用已有机制。

## 验证记录

已完成：

- `validate_scaffold`：工程配置、资源、颜色令牌和图标校验全部通过。
- 本次 7 个 Swift 文件经 tree-sitter Swift 语法解析通过；这不等同于 Swift 类型检查。
- 独立复核后修复切 Tab 返回时重置揭示记录的问题：临时重新出现只追加当前句，保留本次已揭示内容，避免正文重新隐藏而跟读面板仍有原文。
- 首次 CI `48014556162` 在基线已有的 `FeedbackComponentsPreview.swift:49` 编译失败（`Generic parameter 'R' could not be inferred`），XCTest 总计 0。局部修复预览对只读 `accessibilityReduceMotion` 环境值的写入；减弱动态效果改由 Simulator 系统设置控制，不改变运行时组件。后续 CI 结果见 PR。
- `git diff --check` 通过。
- 与 `ab5c354` 比对：`audioArea` 至 `LessonView.swift` 文件结尾完全一致；播放器模型、`Tokens.swift`、`SettingsModel`、`project.yml`、workflow 均未修改。
- 新增 8 个 XCTest：5 个展示／揭示状态测试，3 个账号偏好回归测试。现有 XcodeGen 源目录和 scheme 自动收录。

尚未完成的真实运行验收：

- 本机为 Linux，未安装 `swift`、`xcodebuild`、`xcrun` 或 `xcodegen`，无法在本机执行依赖 SwiftUI/UIKit 的 XCTest 或启动 iOS Simulator。将使用现有手动 workflow 对本分支运行真实 XCTest；结果以对应 Actions run 的 `.xcresult` 和计数摘要为准。
- 尚无同一 NCE 课的 iOS / Web 移动端四档并排截图。没有使用 HTML 模拟图、设计稿或组件预览充当真实应用截图，也没有将本次验收标记为通过。
- 本次只创建 PR，不合入。按任务约定，由复测方完成验收后决定合入，不以等待 CI 作为合入前置。

## 复测步骤

1. 在 macOS/iPhone 与 Web 移动端打开同一 NCE 课，核对课文版本和句子顺序一致。
2. 按双语、仅英文、仅译文、隐藏译文顺序切换，每档保存一张真实并排截图。截图同时呈现两端档位、课名和相同句段；建议文件名为 `nce-bilingual.png`、`nce-english.png`、`nce-translation.png`、`nce-hidden.png`。
3. 纯听力档截图保留当前已揭示句及相邻未揭示句；点选下一句、重复点选、整篇播放、跳播与 TTS 播放，核对只揭示对应句，句间空隙不清除历史揭示。
4. 检查 AI 例句和跟读的展开／收起、能力不可用、录音中收起与切档，确认没有不可见的声音继续播放。核对正文点按与句尾操作不串触。
5. 退出重进、重启、切换账号，再检查四档偏好；旧版偏好升级不影响前瞻和英美音。额外覆盖缺译文、长句、小屏、辅助大字号、浅深色和 VoiceOver。
6. 对照播放器基线检查底栏与滚动定位，特别是自动定位到列表后部句子；检查真实 XCTest 的执行数非零及失败数为零，并保留 `.xcresult`。
