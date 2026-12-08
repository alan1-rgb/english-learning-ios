# Phase 2.1：课文页常驻播放器

## 基线与范围

- 基线：`ab5c354`（main，包含 PR #30 与 PR #31）。
- 分支：`feature/lesson-permanent-player`。
- `LessonView` 继续使用根 `VStack` 分配正文与底部播放器高度，保持与根 TabBar 的避让。
- 有媒体：蓝色播放卡片、播放/暂停、拖动进度和时间；底部提供上一句/下一句、上一课/下一课、整篇循环、0.5/0.75/1/1.25/1.5/2 倍速。
- 无媒体：常驻显示“暂无音频，可整篇朗读”、整篇朗读/停止按钮，以及前往 Web 上传本课音频的提示。未配置 TTS 时按钮禁用并展示既有服务说明；不提供 iOS 上传。
- 查询中、查询失败和确认无媒体分别呈现，媒体失败不回退 TTS。
- 句操作行接入现有 `selectSentence`、`DictationView` 与 `LessonSpeakingView`；听写入口选中对应的零基索引。保留正文行样式及原有例句入口，不新增“详解”。
- 相邻课文按完整分页目录的服务端顺序确定；首尾禁用越界按钮，目录失败可重试。切课立即停音、保存旧课，再以新 ID 重建内页。

## 设计依据

- Figma：Speaker 文件 `Vo6obE6JlEeJIfA3sSJEMD`，Player 节点 `138:4494`。
- 已读取本机 `/data/workspace/figma-read2/speaker-values-20261208.md` 和 `player-node-138-4494.png`：Audio Message 蓝色圆角背景、描边播放/暂停键、水平进度线与圆形拖动点、时间。
- 精确高度与圆角未读到；使用既有 `Tokens.Radius.card/button`、`Tokens.Spacing`、最小 44pt 触摸区域，不将适配值声称为 Figma 实测值。文字使用 `bodyTextSmall` / `labelSmall`，不改全局令牌。
- Web 对照：`frontend/src/clients/mobile/components/LessonTouchPlayer.vue`。Web 当前提供单句循环，本次 iOS 提供明确标注的整篇循环；听写仍按原单句区间结束，不被整篇循环设置影响。

## 已完成的检查

- `python3 Scripts/validate_scaffold.py .`：通过工程配置、Speaker 色值、资源、图标检查。
- 7 个变更/新增 Swift 文件经 tree-sitter Swift 解析：通过；这不等于 Swift 类型检查或 iOS 编译通过。
- `git diff --check`：通过。
- 新增 7 个 XCTest：目录跨页相邻导航与重叠去重、首尾边界、异常游标、失败重试与课程隔离；暂停时调整倍速不自动开播、非法倍速拒绝、重试保留偏好及听写播放器默认隔离。另用本地生成的静音 CAF 驱动真实 AVPlayer，检查文件结束循环、主动暂停后不重启、开启循环偏好时听写仍在单句终点停止。这些测试已加入 scheme，执行结果以 macOS CI 为准。

## CI 编译阻塞修复

首轮 CI `48015412588` 在 XCTest 启动前失败：基线已有的 `Core/DesignSystem/FeedbackComponentsPreview.swift` 试图通过 `.environment` 写入只读的 `accessibilityReduceMotion`，编译器在外层 `Group` 报 `generic parameter 'R' could not be inferred`。已移除该无效预览覆盖；减弱动态效果改为通过 Simulator 系统设置验证。此修复仅涉及 DEBUG 预览，不改变业务页面或运行时动画判断。首轮没有执行 XCTest，不能计为测试通过。

## 真实运行验收限制

当前机器是 Linux，没有 Xcode、iOS Simulator 或已确认可用的远端 Mac；本机未执行 XCTest，也未取得原生 App 截图。现有 macOS workflow 含真实 XCTest 和结果包上传，但不含课文登录截图流程。

已用浏览器打开 `http://127.0.0.1:8080/lessons/259?client=mobile`，实际重定向至登录页。当前浏览器无登录会话，未取得 `259 / 02.Spare That Spider` 的 Web 页面截图，也未核实该本地后端与 iOS 配置的部署后端是否为同一数据源。未用模拟图、设计稿或 mock 页面代替验收截图。

以下仍需在可用的登录会话及 iPhone Simulator/真机上复测：

1. 确认 iOS 与 Web 是同一账号/后端的 `259 / 02.Spare That Spider`，核对内容版本与媒体，获取相同窗口位置的并排截图。
2. 确认无音频课的提示、整篇朗读按钮和 Web 上传提示可见；配置 TTS 后验证整篇开始、停止，无配置时说明可见。
3. 有媒体：播放/暂停、拖动跳转、逐句跳转、跨页上一课/下一课、循环至文件末尾、暂停/后台不重启循环、倍速暂停后恢复。
4. 句操作：听原句沿用原音频/TTS 分流；听写选中对应句且句尾停止；跟读沿用已有面板。
5. 课文滚动到底部、窄屏、辅助大字号、深色外观、VoiceOver、媒体加载失败、快速切课与切 Tab。
6. 查看当前提交的 CI `xctest-results`，确认 XCTest 实际执行数量非零且失败为零；CI 状态不作为本 PR 自动合入条件，本 PR 不由本次执行者合入。
