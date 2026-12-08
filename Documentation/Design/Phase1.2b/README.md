# Phase 1.2b：气泡与反馈组件

基线为 `8f6e88d966bd288b6033cf146454201d2432bab5`（Phase 1.1 / PR #29 合入），工作分支 `refactor/global-components-b`。本分支未引入 Phase 1.2a，按要求并行开发、在 1.2a 之后合入。发生冲突时基于共同祖先做三路合并，不能整文件覆盖另一阶段结果。本次不修改 `Tokens.swift`、资源色板、业务模型、接口、工程配置或 workflow。

## 来源与读取边界

唯一颜色来源是 `/data/workspace/figma-read2/speaker-values-20261208.md`，组件来源包括同目录 `speaker-components-20261208.md`。另外复核了 Speak Up、Parlo、English Tree、Shirley、Cosmo 五份 `*-values-20261208.md`，只借用形态，不引入其配色。2026-12-08 通过 Figma 画布补读本阶段缺失的组件，截图在本目录；这些是设计证据，不是 App 运行截图。

| 项目 | 来源与可确认内容 | 落地与边界 |
| --- | --- | --- |
| 聊天 | Speaker Player `138:4494` 的蓝色音频消息面；聊天页 `298:22491` 为 Chat Screen - 2，邻近 Chat Screen - 1 展示练习卡与音频消息 | 没有读到用户/AI 双边对话气泡的独立精确属性。保留既有左右结构和 `bubble = 18`，用户使用 `primary/onPrimary`，AI 使用 `card/textPrimary`。不是宣称复制了未读到的气泡规格。 |
| Progress Bar | English Tree `WYXmRhWhWuu2yWP1v4eSxV` / Design System `0:1`；组件集 `0:8112`，轨道 `0:8131` | 组件包含 Left/Right 百分比位置、Active/Disabled，以及 0/20/40/60/80/100% 样例。选中轨道读到 W 342（Fill）、H 8（Hug）、圆角 8、间距及内边距 0。采用圆端横轨，高度复用 `Spacing.xs = 8`，宽度响应页面；保留各页面原计数和上传百分比文案，不额外重复数字。 |
| Loader | English Tree 组件集 `0:838`，5 个尺寸变体 | 可见带缺口圆环；本次没有读取到单个圆环尺寸、弧段比例或动画时长。24pt 尺寸、4pt 笔画复用已有间距，3/4 圆弧与一圈 4 个既有转场时长是 iOS 绘制适配，不能记作 Figma 实测。 |
| Toggle | English Tree `0:8280` | 可见 Off/On、Default/Hover/Focus/Disabled 样例，胶囊轨道与圆形滑块。单体尺寸未读到，使用既有 32/24/4 间距阶梯和 44pt 最小触摸尺寸，保留设置原 Binding。 |
| Badge & Chip | English Tree `0:592`，60 个变体 | 可见 Medium/Small/Tiny、Default/Success/Info/Warning/Error、Outline/Filled、图标加文字/纯图标、左右图标开关。此次实现填充身份 Badge 和描边筛选 Chip，未读取到精确尺寸，复用现有字号、间距、按钮圆角。关闭入口使用 44pt 触摸区域。 |

- [Speaker 聊天页](speaker-chat-screen-20261208.png)
- [English Tree 进度条](englishtree-progress-detail-20261208.png)
- [English Tree 加载圆环](englishtree-loader-detail-20261208.png)
- [English Tree 开关](englishtree-toggle-detail-20261208.png)
- [English Tree 标签](englishtree-badge-detail-20261208.png)

## 接入与语义

`AppProgressViewStyle` 在 `EnglishLearningApp` 根部应用，统一现有 `ProgressView`。有 `fractionCompleted` 时绘制横轨，否则绘制圆环；保留业务标签、当前值标签和百分比无障碍值。定量进度限制在 0…1，非有限数按 0 处理。圆环在非活跃场景或减弱动态效果开启时暂停刷新。登录按钮和用户气泡显式传入 `onPrimary`，防止主色背景上出现主色加载圈。

`ChatWaitingView` 改用同一圆环；录音音量波形仍表达真实音量。气泡继续保留图片、语音、正文、时间、朗读、流式状态、失败重试和建议折叠。辅助文字改用 Speaker 主文字色或白色，避免旧 `textTertiary` 配色混入；以文字大小和布局表达信息层次。

`AppToggleStyle` 自绘形态并通过 `accessibilityRepresentation` 保留原生 Toggle 的名称、值和动作，支持禁用及减弱动态效果。仅接入设置的朗读前瞻开关，不改变本机偏好保存逻辑。`AppTag` 支持 Filled/Outline；词书筛选的关闭动作仍调用原 `applyTag("")`，保留禁用和重载语义，长文字允许换行。

后续模块直接使用现有颜色、排版、间距及本次组件，不在模块会话中修改令牌。

## 验证记录

- 通过：`Scripts/validate_scaffold.py` 工程/资源静态检查。
- 通过：全仓 207 个 Swift 文件的 Tree-sitter 语法解析，无语法错误。
- 通过：`git diff --check`。
- 完成：限定范围的独立静态代码复核，没有发现可确认的功能缺陷。
- 未执行：Swift 类型检查、XCTest、XcodeGen、模拟器、真机和 Release archive。Linux 环境没有 Swift/Xcode；以上静态通过不能代替 iOS 编译或视觉验收。

现有可访问文档未给出独立的 Phase 1.2a 验收清单，以下列出本阶段可操作的复测项。`FeedbackComponentsPreview.swift` 提供浅色、深色、大字体及减弱动态效果预览；预览已写入代码，但本环境未运行。

## iOS 复测清单（待执行）

- 浅色/深色：聊天用户蓝底白字、AI 灰色 Surface，图片与语音错误提示可读；输入栏与 TabBar 无遮挡。
- 聊天状态：纯文字、纯图片、多图、语音转写；等待、逐段回复、完成、失败和重试；朗读按钮、建议折叠、时间展示行为保持正常。
- 进度：今日额度、学习完成度、图片上传 0/中间值/100%；进入页面、加载完成、失败重试后圆环正确出现和消失。
- 主色背景：登录提交与用户媒体加载的圆环为白色，文案可读。
- 开关：开启/关闭、本机偏好持久化、账号隔离；禁用不响应；VoiceOver 读取名称与状态并能切换。
- 标签：长标签、大字体、小屏换行；清除重载；禁用清除；VoiceOver 读出标签名称和清除操作。
- 减弱动态效果与前后台：加载圆环静态保留状态文案；开关无位移动画；恢复前台后正常显示。

PR 保持未合并；合入顺序为 1.2a → 1.2b。按用户要求由负责复测的助理确认后合入，不等待 CI，本会话不执行合并。
