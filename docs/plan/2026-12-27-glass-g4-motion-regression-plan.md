# G4｜玻璃动效形变与回归计划（2026-12-27）

## Context｜为什么更新

基线为 `main@8fe5c29`，不是旧稿的 `7eaab81`。主线已依次合入 G2 气泡（#101 `654d249`）、底栏底距修正（#102 `b4b1e33`）、G3 内容玻璃（#103 `1841777`）和离线课文音频清理测试修正（#104 `8fe5c29`，非产品动效改动）。**不再等 G2/G3 开发交接。** G4 只调整到达既有终态的过程：消除重复弹簧参数，让消息和折叠卡片可中断地形变，验证滚动、命中、材质和性能没有回退。

依据 `docs/plan/2026-12-27-glass-g2-chat-bubbles-plan.md` 和 `docs/plan/2026-12-27-glass-g3-sitewide-plan.md`，G1+ 底栏效果已有用户确认；这不是 #102 后几何、G2/G3 全路径或 G4 性能的验收证明。以下以合入代码为准。设计参考沿用 `docs/design/v2/telegram-ios-design-inspiration-20261224.md:168–199`、`docs/design/telegram-design-merge-version-20261225.md:202–237`，只取跟手、松手、重定目标的分工，不移植实现，不拿参考阻尼覆盖项目令牌。

**交付与归档**：本轮仅只读核对仓库、更新本地计划，不覆盖旧稿。计划获批、退出计划模式后唯一待办是先复核基线和目标，再将本计划原样归档到 `docs/plan/2026-12-27-glass-g4-motion-regression-plan.md`。目标不存在才新建，已相同则不重写，不同则停下核对。核对仅此文档后停止；不修改产品、测试、脚本、工程或工作流，不提交、推送、发 PR、触发构建或发布。**归档不授权实施**；下列开发及实测须另获授权。

## A｜盘点与冻结基线

| 已核实的实现 | G4 的范围与约束 |
|---|---|
| `Core/DesignSystem/Tokens.swift:128–205`、`Core/DesignSystem/AppMotion.swift:9–171` | 七个语义入口、六组不同的弹簧参数。`SpringSpec.animation` 已集中构造；重复在配置层，不需要改造所有调用方。 |
| `Tokens.TabBar`、`App/RootTabView.swift:376–441,526–570`、`App/RootTabLayout.swift:67–183` | 常规项高/胶囊/Dock 为 **54/62/69pt**，顶距 3、底距 **4pt**；`capsuleDrop(safeBottom:)` 在 0/21/30/34pt 下为 0/0/8/12pt，上下抵消，不再加进避让。大字号按实测高度。保留 `TabSelectionShape` 单指示器逐帧限位、切页 `invalidateContent()`、可取消的图标任务和 UIKit/SwiftUI 二选一避让。 |
| `Features/Chat/{ChatCompactLayout,ChatBubbleSurface,ChatHistoryView}.swift` | G2 已有分组、镜像短尾、静态光泽和失败边框。`ChatGlassChrome`、输入模式按钮、短输入框用 `.appGlassCapsule(interactive: false)`；详情显式 `.environment(\.glassBackdrop, nil)`。顶底 `safeAreaInset`、输入最小 45pt、高度 ≤72pt 胶囊、超过改 20pt 圆角实底，与气泡形变分开。 |
| `Core/DesignSystem/AppGlassContentSurface.swift:6–55,96–204` | G3 是九种 `GlassContentRole` 的背景系统。`glassContentBackground` 只画底，`glassCard` 另加一次 `Spacing.md`，`glassStateCard` 去旧底再换底。不是全站浮层引擎。C3 只接真实折叠卡，其他角色做回归。 |
| `Core/DesignSystem/{AppGlassSurface,GlassSurfaceRepresentable,GlassBackdropSource,GlassSurfaceView}.swift` | `GlassSurfacePolicy.resolve` 选档；根布局只给底栏传采样源，`source.surface` 是单弱引用。`GlassExperiment` 兼容档 Release 默认准入、DEBUG 默认关闭；`generation` 拦迟到帧。G2 气泡、G3 内容自绘采样均为零，G4 不新增来源、时钟或采样桥。 |
| `Features/Study/{StudyCardChrome,StudyFlashcardView,SpellingCardView}.swift`、`Core/DesignSystem/AppUndoToastView.swift`、`Features/Chat/ChatRecordingOverlay.swift` | 手势卡已有跟手、回位、翻面与换卡；Toast 已按 ID 入退，录音已有进度和模式切换。三者不是待接入的 G3 浮层，只做 B/D 回归。 |

**执行依赖**：A → B → C2、C3（同一 B 基础上独立实施、独立回退）→ D（两项集成后合验）。A 代码盘点现在完成；进入实施前记录未改版 `R0=8fe5c29` 的静态图、动态样例、构建号、实际渲染档和已知问题。B 输出 `R1=仅归一`，先对比 R0/R1；C2、C3 各对比 R1；D 对比 `R2=R1+C2+C3` 与 R1 隔离形变成本，R0/R2 看累计回归。逐版记录实际 SHA；若主线前进，标明差异并重定受影响的参考，不能把旧 G1 包当 R0。没有匹配样本就标未测，不阻塞只读设计、不冻结金图、不签收。

## B｜弹簧归一，不重调手感

只改 `Core/DesignSystem/Tokens.swift` 的 `Motion` 配置和 `Tests/MotionTokensTests.swift`；复用 `AppMotion.swift`，不新建动画框架。物理参数只声明一次，角色名和使用方式保留。

| 角色 | response（秒）/ dampingFraction | 边界 |
|---|---|---|
| `snappy` | 0.28 / 1.00 | 按压、分段、筛选、保存反馈 |
| `standard` | 0.35 / 0.85 | 开关、建议展开时的主动定位 |
| `tracking` | 0.08 / 0.85，交互 | 手势跟随、录音进度 |
| `interactive` | 0.30 / 0.85，交互 | 未达阈值或取消后的回位 |
| `tabSelection`、`cardExpand` | **共享 0.40 / 0.88** | 前者只动指示器，后者用于 Toast、C3 开合；不共享状态或几何 |
| `contextMorph` | 0.38 / 0.86 | 录音模式、C2 局部轮廓 |

1. 把 `tabSelectionSpec` 的直接定义和 `cardExpandSpec` 的 `SpringSpec.fromDurationBounce(duration: 0.40, bounce: 0.12)` 换算改为引用同一私有 `SpringSpec`，不让两个角色互相依赖。`standardSpec` 直接持值，旧 `springResponse` / `springDampingFraction` 由其派生。保留 `fromDurationBounce` 的换算与越界测试。全部 `blendDuration = 0`，仅表中两项 `isInteractive = true`；response 不是结算计时器。
2. 显式更新走 `withAppAnimation`，局部值驱动走 `.appAnimation`，降级沿用 `AppMotionPolicy`，同一属性不用两套事务。保留非弹簧 `slide`、渐隐/高亮、数字过渡、图标 0.10/0.14s、翻面/换卡 0.30s、加载、Toast 时钟和录音光晕 2s。`RootTabLayout.updateKeyboard` 当前裸用通知时长的 `.easeOut`，不是重复弹簧；零时长直达、阅读页恢复防抖 50ms 不改，减弱动态表现单列验收，若有问题另立修复，不混入零差异 B。
3. 独立常量断言七角色、共享规格相等、交互标志、blend、非弹簧时长和减弱动态事务。静查新增裸弹簧与重复定义；R0/R1 终态、重抓、反选与既有操作一致才进入 C。未来代码改动须补面向初学者的中文注释，解释身份、事务边界和降级原因。

## C2｜在 G2 现有气泡上做局部形变

**实施位置**：`Features/Chat/ChatHistoryView.swift:60–161,532–730,736–864` 与 `ChatCompactLayout.swift:39–184`。复用 `ChatBubbleSurface.swift` 的前景和边光，`ChatTurnState.swift`、`ChatHistoryModel.swift` 作为身份与事件依据；不改发送、同步、录音、媒体生命周期或数据协议。

1. **先锁定身份，再动轮廓。** 当前外层 `ForEach(model.turns.indices, id: \.self)`，行另有 `.id(turn.id)`。让迭代身份随 `ChatTurnState.id` 而非下标；保留索引供 `ChatBubbleGrouping.position` 查邻居，保留 `turn.id` 供 `scrollTo`。展示键用会话 + `turn.id` + 用户/助手侧；本地 `id` 在 `restore` 后仍保留，不换成 `serverID`、幂等键、正文或数组位置。避免为每条流式 delta 重扫整段历史。
2. **只消费两种动作。** ① 当前可见会话本端新发、首次追加的可见用户气泡，沿发送侧以 `contextMorph` 从轻微内收恢复到 G2 外形。页面以已有轮次初始化基线，仅在新追加、本地待发、正发送、非占位且身份可确认时发一次呈现信号；离屏、过期或来源不明就放弃，不靠 `onAppear`、`isSending` 或 ID 前缀单独推断。② 用户点 `toggleSuggestions(id:)` 时，助手气泡沿接收侧开合，`showsSuggestions` 决定终态。快速反向从当前呈现位置改目标，不等完成回调。首次载入、刷新、远端同步、重用、流式 delta/reset、图片补高、朗读、失败及原轮重试不触发。`onRecordingSaved` 的转写占位和 `enqueueVoice` 同 ID 回填不重复入场；`onText` 只写草稿，`onConfirmText` 和编辑后显式新发按新轮次判定。
3. **几何以实际路径为准。** `ChatBubbleGrouping` 按同轮及直接相邻可见说话方决定 `single/first/middle/last`，失败、转写断组，隐藏用户不画幽灵气泡。仅 `single/last` 有尾并在尾侧扣 6pt，不能对所有组位统一扣宽。保留主角/辅角/尾 **18/8/6pt**、左右/上下内距 15/13pt、收发上限 90%/80%、短句自然宽、80pt 图片换行和 RTL 镜像。复用 `ChatBubbleShape.inset(by:)` 与 `path(in:)`，给同拓扑形状一个有界插值进度，填充、渐变、内缘和失败单圈 1pt 描边使用同一帧几何。空框为空、缩进后短边不足 `4 × tail` 走小圆角；跨有尾/无尾、方向改变或源消失直达新终态。不要裁整行、拉伸文字或改变负边距操作行的命中区。
4. **形变不负责滚动。** 现有末条 ID、发送中 reply、图片数量三条自动定位与建议展开的 `standard` 定位分开；展开保留一次触觉和一次主动定位，收起不追加定位。`ChatPinnedDraftStack` 短会话吸底、长会话自然流动，保留编辑焦点和草稿锚点。先在 R0 复现贴底、离底读历史、甩动重抓和同轮多请求；当前代码没有离底保护，不把既有抢滚动算成已解决。形变不得增加 `scrollTo` 或拖动拦截；若证实需改跟底策略，单列获准后只在详情合并同轮最后有效锚点、离底暂停自动跟随、回底恢复，不改系统惯性或全局代理。

**通过条件**：同一轮至多一次入场，建议可连续开合，重排不串行状态，末帧与 G2 一致；发送、重试、复制、播放、图片、建议和编辑动作次数不变。无新增按气泡采样、布局循环或逐字弹簧。

## C3｜只接 G3 已有折叠卡片

**实施位置**：先做 `Features/Dictionary/DictionaryWordDetailView.swift:301–379` 的 `WordDetailFormsCard`、`WordDetailMoreCard`，再复用到 `Features/Notebook/NotebookWordDetailView.swift:48–73` 的词条信息。生词详情已复用 `WordDetailFormsCard`，不能再包一层。`Features/Dictation/DictationView.swift:461–510` 的历史长卡作为异步补高、超长内容回归样本，不默认铺到所有卡片。

1. 以外层 `DisclosureGroup` 已有 `isExpanded` / `showsMetadata` 为唯一真值。保留系统控件和可访问性语义，只在用户切换该绑定时指定一次局部 `cardExpand` 事务，替换而不叠加默认开合动画。让卡片上沿稳定，背景随同一次布局向下展开或收回；复用 `glassCard()` → `AppGlassContentSurface` 的同一连续圆角、填充与 `GlassContentRim`，每帧按 `radius(in:)` 限制半径。无需新增全局进度、按帧回写尺寸或给所有 `GeometryReader` 挂动画。若系统控件无法隔离第二段运动，保留系统开合并暂停推广，不叠第二层缩放。
2. 连点、收起中重开从当前呈现位置改目标。内层原始词形、加入词书、加载结果、文本选择、口音切换、字号、配色、电量及温度切档不触发外层二次弹跳。保留滚动位置、焦点、标识和正文可读性；不重建子树，不按动画完成时机触发保存、加载、评分或导航。
3. **保持 G3 资格不变**：`.card/.login` 16pt，`.compactGroup/.settingsGroup/.searchEntry` 14pt，`.fixedSearch/.embeddedSearch` 12pt，`.study/.overview` 24pt。仅词典/目录 `.fixedSearch` 和我的 `.overview` 可申请完整材质，须正尺寸、宽 ≤768pt、高 ≤360pt、面积 ≤160,000pt²，低电量或热态 serious/critical 退轻量。兼容用 `.regularMaterial` 加着墨和矢量边光，原生只用系统效果；重复卡、设置组、手势卡、嵌入搜索保持轻量，登录强制实底。不因形变提升档位、叠光、加内距或启用 G1 采样。
4. **仅回归**：设置组和倍速面板、时区系统搜索、查词和目录固定槽、首页搜索入口、我的概览、长列表、状态卡、学习 `.study` 的裁剪及原手势。`PracticeEntryGrid.expanded` 是不同页面的配置，不是同卡开合。原生 `List` 行、Sheet、阅读面板、播放器、聊天输入区、Toast、录音、底栏均不接 C3；不做跨窗快照、全站匹配动画或新菜单。

**通过条件**：折叠/展开两端与 R1 同尺寸同边光；无双弹、双线、截字、点击错位、异步重播或底栏采样源被替换。C2、C3 均须在离页、换会话/词条、进入后台、方向或尺寸突变、开启减弱动态时丢弃旧呈现任务，业务状态不回滚。

## D｜集成合验与关闭条件

### D1. 自动验证（仅未来实施）

按 `git diff --check`、`python3 -I Scripts/validate_scaffold.py .` → macOS `xcodegen generate --spec project.yml` → `EnglishLearning` scheme、可用 iOS Simulator 执行受影响套件 → 集成候选完整 `EnglishLearningTests` → 截图、真机和性能的顺序。遵循 `Scripts/select_xctest_targets.py` 与 `.github/workflows/ios-tests.yml`：B 改 `Core/` 走全量；仅 Feature 的选择结果核对跨模块覆盖，缺的显式补测；纯文档跳过 XCTest 不算通过。

| 范围 | 复用或补强 `Tests/` 套件及断言 |
|---|---|
| B、底栏 | `MotionTokensTests`、`GlassTabBarBehaviorTests`、`RootTabLayoutTests`、`RootTabNavigationContainerTests`：七角色、反选限位、4pt 底距/69pt Dock、动态字高、键盘零/非零时长、快速隐藏恢复、跨页迟到帧与取消返回。 |
| C2 | `ChatCompactLayoutTests`、`ThemeTokensContrastTests`：保留 G2 镜像采样点、失败/转写断组、渐变端点和中点；补 0/中间/1、反向、过冲钳制、极小尺寸、内描边与填充一致。`ChatHistoryTests`、`ChatSyncHistoryTests`、`ChatStreamTests`、`ChatImageHistoryTests`、`ChatVoiceHistoryTests`、`ChatVoiceConfirmationTests`、`ChatComposerTextViewTests`：追加/恢复/重试次数、建议、草稿、输入和锚点。 |
| C3 | `DictionaryDetailTests`、`NotebookModelTests`、`UILayoutAndContrastRegressionTests` 验折叠身份、开合中断及终态布局；`GlassContentSurfaceTests` 复用 `testContentLayoutDoesNotReplaceTabSurface`，补开合前后来源不变、尺寸阈值与降级；保留 `AppStateViewTests`、`ThemeTokensContrastTests`、`StudyPageLayoutTests`、`DictationPresentationTests`。 |
| 联动 | `StudyGestureTests`、`AppUndoToastTests`、`ChatRecordingGestureTests`、`ChatRecordingLayoutTests`、`ChatVoiceInputModelTests`、`LessonSpeakingModelTests`、`ChatAudioDurationTests`、`LessonLookupViewportTests`、`DebugSeedTests`。用可控输入、布局或完成事件及有界超时，不靠固定睡眠；保留 #104 `OfflineLessonReadListenTests` 删除事件和最终路径断言，不将帧率写成模拟器 XCTest 断言。 |

### D2. 截图与中间帧

- 复用 `App/DebugSeed/{DebugSeedLaunch,DebugRouteHostView,DebugSeedFixtures}.swift`、`Scripts/capture_simulator_screenshots.py:27–67`、`.github/workflows/ios-simulator-screenshot.yml`。R0 与 R2 每版每运行时 `routes=all`、`appearance=both`，**35 路由 × 2 = 70 张**，保留 `manifest.json` 和原 PNG。R1 和分项候选补对应配对样本。先验缺图、空图、错页和实际主题，再查视觉差异。
- 重点 `chat-list`、`chat-detail`、`word-detail`、`notebook-word-detail`、`dictation`；连带 `home`、`dictionary`、`lessons`、`me`、`settings`、`offline-content`、`study-flashcard` 正反面与 `study-spelling`。人工补五个根页和关键详情的 `darkTinted`，系统深色不等于第三主题。补气泡四组位、收发短长句/图片/语音/失败/建议、折叠卡内外层、长草稿/键盘、录音及 Toast；不把这些状态算作现成路由。
- 同机型、倍率、系统、种子、主题、档位与辅助设置配对。留完整录屏及起点、最大形变、中断、终点帧；静态几何非预期偏移 >1 物理 px 必须解释，指示器内框外有效填充为零（仅容 1px 抗锯齿）。不得遮掉尾角、文字、光边或整批覆盖参考图。正文与必要说明 ≥4.5:1，必要图标/轮廓 ≥3:1；G3 黑白底和 OLED 边光复核沿用其归档第 4 节。

### D3. IPA 与真机操作单

1. 只接收获准的 `.github/workflows/ios-ipa.yml` 产物，核 SHA、版本、构建号、Xcode、测试摘要及归档状态。`unsigned-ipa` 仅解外层 ZIP，使用 SideStore 重签 `unsigned.ipa`。用专用测试账号与可丢弃数据，证据脱敏。首验 iPhone 13 / iOS 18 兼容档，补 iOS 16 下限及编译器 ≥6.2、iOS 26+ 原生真机。缺机、缺构建、无法证实采样时明确标注；不拿模拟器代签。
2. 三主题 `light/darkOLED/darkTinted`；正常、仅减弱动态、仅降低透明度、双开，再抽查增强对比度、VoiceOver、大字号、RTL、320/375/390/430pt、@2x/@3x。减弱动态取消自定义弹簧、缩放、翻面、数字滚变、呼吸与兼容采样，保留直接手势、文字和低幅波形。降低透明度、禁模糊或 tint ≥0.95 按原策略走实底与 1pt 内框，不吞语义反馈。后台、低电量、音频中断和恢复不串帧；严重热态用注入测试，不人为加热。
3. 底栏首末往返 10 次、半途反选、重选、快速进详情；会话/课程正反滚动、甩动重抓、横滑收回再显式删除撤销、交互返回取消/完成。检查唯一指示器、页面不跟滑、页尾可点、无旧纹理。诊断环境可用 `--debug-seed --debug-route home -G1Fixture` 分别配 `-G1Grid/-G1Empty/-G1Reference`；兼容 `-G1Sample` 对照叠加 `-G1NoDisplacement`、原生对照 `-G1NoNativeRim`，不假设 IPA 有调试菜单。网格距边 4–6pt 法线位移中位兼容 ≥2pt、原生 ≥1pt，中心 ≤0.5pt，仅用于 G1 底栏，不要求静态卡或气泡折射。
4. 聊天短长草稿、中文组词、粘图、离底接收和回底、流式中切页、建议快速反选、失败重试；分测按住、左滑滑回/取消、上滑锁定松手后停止、右上转文字确认、权限迟到/拒绝和超时。保持 12pt 死区、84/120pt 取消、68pt 且横向 ±48pt 锁定、1s/120s 边界。核 `App/RootTabView.swift:175–214,343–355` 的内容 → Toast → 录音层级，聊天可见时上报 72pt 额外避让只加一次，键盘出现有效底栏归零；原 UIKit 按钮不丢松手，确认只发送一次，历史音频不造假波形。
5. 词典、生词详情反复开合、嵌套展开、加载中收起再返回；设置切主题/倍速/时区、搜索清空取消；闪卡翻面、横拖回抓、换卡、拼写纵滑、课文跟读与阅读 → 听写 → 返回。不得丢焦、误评分、重复结算、重叠避让或底栏闪现。

### D4. iPhone 13 性能预算与证据

以下是**待测目标**。390×844pt、@3x、60Hz；R1/R2 同机、同 iOS 小版本、优化级别、实际材质档、数据、起点、字体、亮度、电量和热态。每场预热一次，列表/聊天、设置长组/搜索、卡片开合和手势混合各 3×60s，另静置 60s。录屏与 Instruments 分轮；若重签包不可附加，用同 SHA 同开关的可分析 Release 等效包，单列来源。

| 指标 | 验收线 |
|---|---|
| UI | 60Hz 帧预算 16.67ms；滚动主线程工作 P95 ≤12ms，触摸到首个应用反馈 P95 ≤50ms，应用引起的 ≥100ms 停顿为零。按遗漏刷新槽/预期槽计掉帧率，R2 相对 R1 每场增幅 ≤1 个百分点。 |
| G1 兼容底栏 | `GlassFrame` 成功样本 `main_ms` P95 ≤2ms、`ci_ms` P95 ≤8ms；运行时 `GlassFrameBudget` 任一超限连续三帧则 30→15Hz，再连续三帧停采，不用 P95 触发。最多一在途加一最新待处理，旧图从捕获起 ≤100ms，稳定静止、隐藏及后台持续采样 0Hz。零样本不证明达标，原生不套此计数。 |
| G2/G3 与能耗 | 气泡和内容卡新增自绘采样、`CADisplayLink`、位图截图、CI 渲染和滚动观察者均为零；G3 每页完整材质 ≤1、重复行 0。聊天/跟读电平仍约 20Hz，结束无遗留时钟。Animation Hitches、Core Animation、Time Profiler、Allocations、Energy Log 记录样本量、P95、最大停顿、降档/失败、峰值及退出后内存、热态和 trace；无持续增长、热升级或靠关闭 G1 采样换成绩。 |

**一次性汇总**：如后续确需联网查证，只用盒子 Playwright MCP 有头浏览器和持久 profile `~/.config/playwright-mcp-profile`，不用 WebSearch、`/tmp` 或 headless。完成通知后每份结果只读取一次已有 `xctest-summary.json` 与实际执行范围，保留 `.xcresult`，不轮询、不循环解析日志、不自动重跑。统一报告版本/设备/档位、总计/通过/失败/跳过、场景预期与实得、未测项及证据位置。摘要缺失、零有效执行、关键套件或设备档缺失、失败/取消、误操作、跨页残帧、未解释差异或超预算均不放行。

**回退**：优先按 C2/C3 调用点分别撤掉新增形变，恢复 G2/G3 静态终态和系统滚动；若 R0/R1 已有差异，单独回退 B。兼容采样异常仅用 `-G1NoSampling` 做隔离诊断，不擅改 Release 准入位。本轮未运行构建、XCTest、截图、IPA 或性能测试，无实测通过结论。
