# 方案 B 批次 B3（动效弹簧 + 录音交互）实施计划

> **归档路径**：`docs/plan/2026-12-25-telegram-theme-b-b3-plan.md`  
> **规范依据**：`docs/design/telegram-design-merge-version-20261225.md`（方案 B 口径，重点第 3 章「动画系统」、第 4 章「交互模式、触觉分级、Undo 机制与学习场景取舍」含 4.3 语音录制闭环，及第 6 章 C5/6.2/6.3 相关条款）  
> **参考底座**：B1 已合入 `main`（`e6ef9a0`，含 `Core/DesignSystem/ThemePalette.swift`、`Core/DesignSystem/Tokens.swift` 几何增量与 `Tests/ThemeTokensContrastTests.swift`）

---

## 1. Context（背景、代码基线、批次边界与红线）

- **代码基线与分支现状**：
  - `origin/main`：`e6ef9a0`（PR #90 已合入方案 B 批次 B1 `3fcd278`）；
  - 当前工作分支：`feat/telegram-theme-b`，已快进合并 `origin/main` 至 `e6ef9a0`（零冲突）；
  - B1 已就位可供 B3 直接复用的令牌资产：
    - `Core/DesignSystem/Tokens.swift`：`Tokens.Radius.floating = 24`、`Tokens.Radius.cornerStyle = .continuous`、`Tokens.Separator.hairlineWidth(displayScale:)`；
    - `Core/DesignSystem/ThemePalette.swift`：`Tokens.Colors.floatingSurface`、`Tokens.Colors.scrim`、`Tokens.Colors.primaryFill`、`Tokens.Colors.accentText`、`Tokens.Colors.separator`、`AppTheme` / `ThemePalette` 与 `EnvironmentValues.appTheme`。
- **批次定位与边界说明**：
  - B1 计划草案第 6 节曾把“动效/触觉/Undo”暂编为 B4；**按当前迭代排期，方案 B · B3 正式承接「动效弹簧体系 + 转场/Morph + `AppHaptics` + `AppUndoToast` + 4.3 录音交互闭环 + `accessibilityReduceMotion` 降级」**（全站三主题切色、玻璃材质底栏与全仓圆角收口仍在各自独立批次推进，本批不越界改旧色板与既有 `validate_scaffold.py` 10 对颜色断言）。
- **绝对红线**：
  1. **合规红线（合并版 0.2 节）**：严禁搬运 Telegram Swift / ObjC / Metal 源码或使用任何私有 UIKit / CoreAnimation API（如 `UIView.AnimationOptions(rawValue: 7 << 16)`、过滤 `UIVisualEffectView` 私有子层、`kCAMediaTimingFunctionSpring`）；全部使用 SwiftUI / UIKit 公开 API 独立实现，最低部署目标严格兼容 `project.yml:6` 的 **iOS 16.0**。
  2. **既有守卫不回退**：不破坏 `Scripts/validate_scaffold.py`（10 对既有 Speaker 颜色 + 7 组 colorset）、`Tests/ThemeTokensContrastTests.swift`、`Tests/RootTabLayoutTests.swift`、`Tests/RootTabNavigationContainerTests.swift`、`Tests/ChatRecordingLayoutTests.swift`（UIKit 录音控件身份与位置零重建）及 O3 离线评分保护契约（绝不误删 `pending-reviews.json`）。
  3. **CI 与发布红线**：任何新增 `Tests/*Tests.swift` 必须同步登记到 `Scripts/select_xctest_targets.py` 通过零孤儿守卫；**严禁触发 IPA CI**（不改 `.github/workflows/ios-ipa.yml`，不打 `v*` tag，不手动 dispatch IPA）。

---

## 2. 现状只读调研与增量复核结论

### 2.1 动效令牌与全仓动画调用点（基线 `e6ef9a0`）
- **`Core/DesignSystem/Tokens.swift:128-158`**（B1 未改动 `Tokens.Motion`）：
  - `standard`：`Animation.spring(response: 0.35, dampingFraction: 0.85)`
  - `pageTransition`：`Animation.easeInOut(duration: 0.25)`（`AppProgressViewStyle.swift:52` 用 `pageTransitionDuration * 4` 作为旋转周期基数）
  - `tabSelection`：`Animation.easeOut(duration: 0.30)`（旧注释写明来源为旧 Figma `interactive-tab-bar.json`，禁止用通用弹簧替换；经 grep 确认 `tabSelectionDuration` 全仓仅本文件内部引用）
  - `flashcard`：`Animation.easeOut(duration: 0.30)`
  - `recordingPulse`：`Animation.easeInOut(duration: 2.0)`（已定义但全仓尚未消费）
- **现有 15 处动画调用点核查**：
  - `App/RootTabView.swift:350,370`：`CapsuleTabBar` 使用 `.matchedGeometryEffect(id: "selected-tab", in: selectionNamespace)` + `.animation(reduceMotion ? nil : Tokens.Motion.tabSelection, value: selection)`；
  - `App/RootTabLayout.swift:97`：键盘显隐同步使用系统通知时长 `.easeOut(duration: duration)`（必须保留与键盘曲线一致）；
  - `Core/DesignSystem/AppToggleStyle.swift:58`：`Tokens.Motion.standard`；
  - `Core/DesignSystem/AppProgressViewStyle.swift:51-58`：`TimelineView(.animation(paused: reduceMotion || scenePhase != .active))`；
  - `Features/Study/FlashcardView.swift:26`、`StudyFlashcardView.swift:81,136,366`、`StudyView.swift:54,245`、`SpellingCardView.swift:86,358`：闪卡拖拽跟手仍无专用 `.tracking` 弹簧，松手复位/状态切换混用 `standard` 与 `flashcard`；
  - `Features/Hubs/PracticeEntryGrid.swift:67`：硬编码 `.easeInOut(duration: 0.15)`；
  - `Features/Wordbook/WordbookView.swift:102`：保存态误借 `Tokens.Motion.flashcard`；
  - **`Features/Chat/ChatHistoryView.swift:93`**：`withAnimation(Tokens.Motion.standard)` **漏掉了 `accessibilityReduceMotion` 判断**（真实缺陷，B3 必修）；
  - `Features/Chat/ChatRecordingOverlay.swift:136,208,233`：气泡模式、24 柱波形与目标圆均使用 `Tokens.Motion.standard`。
- **校验脚本核查**：`Scripts/validate_scaffold.py` 与 `Tests/ThemeTokensContrastTests.swift` 均未断言旧 `Tokens.Motion.tabSelection` 为 `easeOut`，重签弹簧契约不会触发旧静态脚本误报。

### 2.2 触觉反馈、长按手势与删除/Undo 现状
- **触觉反馈**：全仓 grep 命中 **0 处** `UIImpactFeedbackGenerator` / `UISelectionFeedbackGenerator` / `UINotificationFeedbackGenerator` / `.sensoryFeedback` / `Haptic`。
- **课文长按查词边缘避让缺口**：`Features/Lessons/LessonSentenceText.swift:109-120,171-174` 已设 `hold.minimumPressDuration = 0.2` 与 `allowableMovement = 10`，但 `gestureRecognizer(_:shouldReceive:)` 仅排除了 `LessonSelectionHandle`，**缺少左边缘 `< 8.0pt` 让权检查**，易与系统边缘返回争抢触摸。
- **Undo Toast 与可逆删除现状**：全仓无全局 `AppUndoToast` 宿主；现有关键入口：
  - `Features/Chat/ChatView.swift:373` → `ChatListModel.deleteConversation(id:)`（直接发 `DELETE` 并写 `deletedIDs` tombstone，配合 `rowsProtectedDuringRefresh` 防 GET 竞态）；
  - `Features/Notebook/NotebookModel.swift` / `NotebookView.swift` / `NotebookWordDetailView.swift`（生词移除/状态切换）；
  - `Features/Me/OfflineContentView.swift:108-138`：存在两个 `confirmationDialog`——其一 `store.clearCurrentAccount(preservePendingReviews: true)` 清空可再生只读缓存（适合 5s Undo 延迟清空），其二 `reviewQueue.clearCurrentAccountQueue()` 清空未同步评分（不可再生数据，**必须保留二次确认**）；
  - `Features/Chat/ChatHistoryView.swift:21,99,302`：局部 `transientBanner` 零散实现。

### 2.3 录音入口全量核查
| 入口 | 核心文件 | 录制与电平现状 | 手势与交互缺口 |
| --- | --- | --- | --- |
| **AI 聊天语音输入** | `Features/Chat/ChatHoldToTalkButton.swift`<br>`Features/Chat/ChatRecordingGesture.swift`<br>`Features/Chat/ChatRecordingOverlay.swift`<br>`Features/Chat/ChatVoiceInputModel.swift`<br>`Features/Chat/ChatLiveRecorder.swift` | `AVAudioEngine` 单路 PCM 写 AAC + 本机 `SFSpeechRecognizer` 实时预览；100ms 采样回调 `(elapsed, level)`，24 柱 `levels: [Float]` | UIKit `HoldControl` 0.2s 长按 + 窗口坐标锁定 + 暂停祖先滚动；纯状态机仅 `idle/pressing/cancelZone/transcribeZone/send`（上滑 `y <= -40` 分左右 40%）。缺**上滑锁定免提长录（含显式停止/发送/转文字/取消条）**、缺**左滑取消**水平跟手位移与滞回、缺高频 Canvas 平滑波形与 2.0s 脉冲光晕、全流程 0 触觉。 |
| **课文逐句跟读** | `Features/Lessons/LessonSpeakingView.swift`<br>`Features/Lessons/LessonSpeakingModel.swift`<br>`Features/Lessons/LessonRecorder.swift` | `AVAudioRecorder` + `isMeteringEnabled = true` + 100ms `averagePower`（`-60...0 dBFS → 0...1`）；模型第 63 行**已维护 24 柱 `levels`** | 80×80 单击启停大圆钮，停录自动上传转写并保留草稿；UI 尚未渲染 `levels` 波形与 2.0s 脉冲光晕，也无触觉反馈。 |
| **口语任务详情** | `Features/SpeakingTasks/SpeakingTaskDetailView.swift:3` | 无本地录音（自评复盘，可跳转聊天） | 不涉及录音手势；仅继承全局按钮弹簧与提交成功触觉。 |

---

## 3. `tabSelection` 弹簧契约重签（对齐合并版 C5 & 6.2 方案 B）

1. **旧契约正式退役与新契约签发**：
   - 在 `Core/DesignSystem/Tokens.swift` 中，正式解除旧注释（`Tokens.swift:141-147`）关于旧 Figma `interactive-tab-bar.json` 的 `easeOut(0.30)` 锁定；
   - 按合并版 **C5 与第 6.2 节 `[方案 B 备选]`** 精确签发新契约：
     ```swift
     static let tabSelectionSpec = SpringSpec(response: 0.32, dampingFraction: 0.82)
     static let tabSelection = tabSelectionSpec.animation
     ```
   - 核实无外部调用 `tabSelectionDuration` 后，可在 `Tokens.Motion` 注释中记录契约变更历史（`0.30s easeOut` → 方案 B `spring(0.32, 0.82)`），避免误回退。
2. **`CapsuleTabBar` 动效与图标微压回弹（对齐合并版 3.2 节）**：
   - `App/RootTabView.swift:321-374` 的 `CapsuleTabBar` 继续以 `.matchedGeometryEffect(id: "selected-tab", in: selectionNamespace)` 配合 `.animation(reduceMotion ? nil : Tokens.Motion.tabSelection, value: selection)` 驱动选中胶囊滑移，支持快速连续点击自动打断融合；
   - 选中触发时叠加合并版 3.2 节记录的 Tab 图标微压回弹：**`1.0 → 0.87 (0.10s) → 1.0 (0.14s)`（总 `0.24s`，受 `reduceMotion` 保护）**，并触发 `AppHaptics.impact(.light)`；
   - 严守 `App/RootTabNavigationState.swift:195` 契约：Tab 页面内容切换与导航栈重置仍保持 `Transaction(animation: nil)` 瞬切，不干扰 `UINavigationController` 生命周期，`RootTabLayoutTests` 与 `RootTabNavigationContainerTests` 保持 100% 稳定。

---

## 4. 弹簧参数表与曲线规范（精确对齐合并版第 3.1 / 3.2 / C5 / 6.2 方案 B）

> **iOS 16.0 兼容策略**：`project.yml` 最低版本为 iOS 16.0，而 `Animation.spring(duration:bounce:)` / `.snappy` / `.bouncy` 属于 iOS 17+ API。依据合并版 3.1 节换算关系（`response = duration`，`bounce ∈ [0, 1]` 时 `dampingFraction = bounce == 0 ? 1.0 : 1.0 - bounce`），全部弹簧统一以 iOS 16.0+ 原生公开的 `Animation.spring(response:dampingFraction:blendDuration:)` 与 `Animation.interactiveSpring(response:dampingFraction:blendDuration:)` 实现，并抽离纯值结构体 `Tokens.Motion.SpringSpec: Equatable, Sendable` 供 `MotionTokensTests` 精确断言。

### 4.1 方案 B 弹簧令牌表（`Core/DesignSystem/Tokens.swift` + `Core/DesignSystem/AppMotion.swift`）

| 令牌名 | 精确参数 (`response` / `dampingFraction` / 构造方式) | 合并版来源 | 物理手感与用途 | 目标落点 |
| --- | --- | --- | --- | --- |
| `Tokens.Motion.snappy` | `0.28` / `1.0`（`.spring`） | C5 / 6.2 方案 B（参考 3.1 `.noninteractive`） | **临界阻尼、零过冲**：点击切换、按钮/状态即时反馈、分段控件与筛选切态 | `AppButtonStyle`、`PracticeEntryGrid`、`WordbookView`、`NotebookView` 分段、`StudyView` 模式分段 |
| `Tokens.Motion.interactive` | `0.30` / `0.85`（`.interactiveSpring`） | C5 / 6.2 方案 B + 3.1 `.interactive` | **手势松手续滑**：继承松手惯性、微欠阻尼自然收尾 | `StudyFlashcardView` 横滑松手回弹/切词、可拖拽面板松手落位、`AppUndoToast` 滑走复位 |
| `Tokens.Motion.tracking` | `0.08` / `0.85`（`.interactiveSpring`） | 3.1 `.tracking` / 6.2 | **80ms 极快跟手追踪**：消除手指抖动且几乎零延迟 | `StudyFlashcardView` 拖拽中偏移、聊天录音左滑取消/上滑锁定跟手位移 |
| `Tokens.Motion.tabSelection` | `0.32` / `0.82`（`.spring`） | C5 / 6.2 方案 B 契约重签 | **底栏胶囊专属弹簧**：轻快柔顺、可连续打断融合 | `App/RootTabView.swift` (`CapsuleTabBar`) |
| `Tokens.Motion.standard` | `0.35` / `0.85`（`.spring`） | 既有 `Tokens.swift:130-135` 兼容保留 | **稳重通用状态**：开关、折叠区、建议展开、既有组件平稳过渡 | `AppToggleStyle`、`ChatHistoryView`、`SpellingCardView` |
| `Tokens.Motion.cardExpand` | `0.40` / `0.88`（`.spring`，等效 `duration: 0.40, bounce: 0.12`） | 3.1 大卡片展开回位 | **大面积容器展开/回位**：防止大卡片瞬移生硬 | `AppUndoToastView` 弹入滑出、查词/讲解大面板展开、锁定录音工具条展开 |
| `Tokens.Motion.contextMorph` | `0.38` / `0.86`（`.spring`，近似 `duration: 0.42, damping: 104.0`） | 3.1 长按菜单提取弹出 | **高刚度大阻尼形变**：录音脉冲圆展开、锁头落锁弹跳、预览提取回位 | `ChatRecordingOverlay` 锁定/取消形变、长按预览态 |

### 4.2 非弹簧时序曲线常量（对齐合并版 3.2 节与既有保留令牌）

| 令牌名 | 精确定义 | 合并版来源 | 用途 |
| --- | --- | --- | --- |
| `Tokens.Motion.slide` | `Animation.timingCurve(0.33, 0.52, 0.25, 0.99, duration: 0.30)` | 3.2 标准 `.slide` 曲线 | 前快后极缓停靠（`y2 = 0.99`），用于面板滑入/抽屉滑出 |
| `Tokens.Motion.fastFade` / `portalSwap` | `0.05s` / `0.10s` / `0.12s`（`easeInOut`） | 3.2 极速显隐 & 3.3 阶段 4 | 浮层初始淡入（`0.05s`）、跨层交接（`0.10s`）、Undo 倒计时数字切换（`0.12s`） |
| `Tokens.Motion.highlightIn` / `highlightOut` | `0.16s` / `0.20s`（`easeInOut`） | 3.2 微反馈态 | 菜单/列表/录音目标区进快退慢高亮 |
| `Tokens.Motion.tabIconPressDown` / `PressUp` | `0.10s`（缩至 `0.87`）/ `0.14s`（回 `1.0`） | 3.2 `TabBarNode` 实测 | Tab 点击图标微压回弹（总 `0.24s`） |
| `Tokens.Motion.recordingPulse` | `Animation.easeInOut(duration: 2.0)`（既有保留） | 4.4 明确保留现有 2.0s 光晕 | 聊天与课文录音麦克风呼吸光晕 |
| `Tokens.Motion.flashcard` / `pageTransition` | `0.30s easeOut` / `0.25s easeInOut`（既有保留） | 既有 `Tokens.swift` 兼容 | 3D 翻面基础节奏与 `AppProgressViewStyle` 加载圈周期基数 |

### 4.3 统一动效收口工具（新增 `Core/DesignSystem/AppMotion.swift`）
- 提供 `View.appAnimation(_:value:reduceMotion:)` 与 `withAppAnimation(_:reduceMotion:_:)`：内部统一处理 `reduceMotion ? nil : animation`，从机制上根除裸 `withAnimation(...)`（同步修复 `Features/Chat/ChatHistoryView.swift:93`）。
- 遵守合并版 3.2 节工程防抖纪律：动画触发绑定业务状态值而非派生浮点 `CGRect`，避免 `@3x` 屏幕 `1/3` 像素舍入导致重启动画抖动。

---

## 5. 转场、Morph 与 8pt 手势边缘避让

1. **左边缘 `8.0pt` 长按防误触避让（合并版 3.3 阶段 1 + 4.1 + 4.4 + 6.3 #6）**：
   - 修改 `Features/Lessons/LessonSentenceText.swift` 的 `LessonInteractiveText.Coordinator`：
     - 新增纯函数判断 `static func shouldIgnoreLongPress(windowX: CGFloat) -> Bool { windowX < 8.0 }`（可独立单元测试）；
     - 在 `gestureRecognizer(_:shouldReceive:)` 中对 `gestureRecognizer.name == "lesson.lookup.longPress"` 检查触摸窗口坐标 `touch.location(in: touch.window).x < 8.0` 时直接返回 `false`，把左侧 `8pt` 绝对禁区让权给系统边缘返回手势（`16pt` 热区）；
     - 长按前预热 `AppHaptics.prepareImpact(.light)`，触发选词时调用 `AppHaptics.veryLight()`（`intensity: 0.3`）。
2. **学习场景下的 6 阶段长按 Morph 合规转译（合并版 3.3 & 4.4）**：
   - 普通上下文菜单继续使用系统 `.contextMenu`（符合 4.4 克制原则，不搬运 Telegram 私有 Portal 源码，也不做全屏手势劫持）；
   - 在**录音形态切换（按钮 → 脉冲圆 → 锁头胶囊 → 锁定操作栏）**、**`CapsuleTabBar` 选中胶囊**、**`StudyView` 与 `NotebookView` 胶囊分段控件**中应用统一 Morph 模式：
     - **锚点对齐 + 跨层无缝交接**：录音控件通过 `PreferenceKey` 上报按钮全局 `CGRect` 给根层 `ChatRecordingOverlay`，切换显示层时用 `0.10s` 错峰淡变防止镂空闪烁，原 UIKit `HoldControl` 零重建零位移；
     - **可打断重抓**：`StudyFlashcardView` 拖拽中走 `Tokens.Motion.tracking`（`0.08, 0.85`），松手回弹或切词走 `Tokens.Motion.interactive`（`0.30, 0.85`），打断时由 SwiftUI 物理弹簧自动承接瞬时速度；
     - **数字平滑过渡**：录音时长、学习进度数字、Undo 倒计时秒数使用 `.contentTransition(.numericText())` + `.monospacedDigit()`（iOS 16.0+ 原生支持，`reduceMotion` 时关闭）；
     - **按钮按压微缩放**：`AppButtonStyle` 增加 `scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1.0)` + `Tokens.Motion.snappy`，收编 `PracticeEntryGrid.swift:67` 硬编码 `0.15s` 动画。
   - **iOS 18 Zoom 容器转场**：本批不强行替换原生 `NavigationStack` 推入，以保障 `RootTabLayoutTests` 与 `RootTabNavigationContainerTests` 对 `UINavigationController.transitionCoordinator` 的既有契约零风险（后续若需卡片 Zoom 可在 `#available(iOS 18, *)` + `!reduceMotion` 下渐进增强）。

---

## 6. `AppHaptics` 11 级触觉反馈体系（对齐合并版 4.2 节）

### 6.1 模块架构（新增 `Core/DesignSystem/AppHaptics.swift`）
- **11 级语义事件枚举 `AppHaptics.Kind`**（逐项覆盖合并版 4.2 表）：
  | `AppHaptics.Kind` | 底层 UIKit API（iOS 16.0+ 全兼容） | 强度 | 典型触发场景 |
  | :--- | :--- | :---: | :--- |
  | `.tap` | `UISelectionFeedbackGenerator.selectionChanged()` | 系统默认 | 分段/筛选切换、句子轻点、录音手势越区 |
  | `.veryLight`（别名 `.click05`） | `UIImpactFeedbackGenerator(style: .light)` | **`0.3`** | 课文长按查词高亮、滑块/选项微吸附 |
  | `.click06` | `UIImpactFeedbackGenerator(style: .light)` | **`0.4`** | 折叠/展开区（历史记录、建议区）克制确认 |
  | `.light` | `UIImpactFeedbackGenerator(style: .light)` | `1.0` | Tab 切换、闪卡翻面、收藏/取消收藏、课文停录、松开发送 |
  | `.soft` | `UIImpactFeedbackGenerator(style: .soft)` | `1.0` | 柔和回弹/卡片归位、轻提示出现 |
  | `.medium` | `UIImpactFeedbackGenerator(style: .medium)` | `1.0` | 聊天长按正式开录、**录音上滑锁定**、闪卡划过切词阈值、课文开录 |
  | `.rigid(intensity: CGFloat = 1.0)` | `UIImpactFeedbackGenerator(style: .rigid)` | 可调 | **录音左滑进入取消区**（`0.8`）、达到 120s 上限强制截断（`1.0`） |
  | `.heavy` | `UIImpactFeedbackGenerator(style: .heavy)` | `1.0` | 破坏性确认（如清空待同步评分队列）、关键边界碰撞 |
  | `.success` | `UINotificationFeedbackGenerator` (`.success`) | 系统默认 | 听写/拼写/词汇配对答对、复习提交成功、录音转写完成、Undo 撤销成功 |
  | `.warning` | `UINotificationFeedbackGenerator` (`.warning`) | 系统默认 | 录音不足 1s 短按放弃、可撤销 Undo Toast 弹出、离线评分暂存提醒 |
  | `.error` | `UINotificationFeedbackGenerator` (`.error`) | 系统默认 | 拼写/听写/配对答错、麦克风权限拒绝、录音/网络错误 |
- **两项核心工程机制（合并版 4.2 节明确要求）**：
  1. **主动预热（`prepare(_:)`）**：提供 `prepareTap()`、`prepareImpact(_:)`、`prepareNotification()`，在聊天按住说话 `touchesBegan`、课文长按、闪卡开始拖拽时提前唤醒 Taptic Engine，消除首震延迟；
  2. **1.0 秒延迟释放（Delayed Deallocation）**：触觉引擎封装对象在被释放或回收底层 `UIFeedbackGenerator` 时，通过可注入调度器延迟 `1.0s` 再解除强引用，杜绝触发瞬间实例销毁导致系统截断震动。
- **节流与可测试性**：
  - 抽象 `@MainActor protocol HapticFeedbackProviding: AnyObject`，单元测试注入 `MockHapticFeedbackProvider` 验证触发顺序、强度参数、预热配对、50ms 同类高频边沿节流与 1.0s 延迟释放（无真机依赖、零 `sleep` 确定性断言）。

---

## 7. `AppUndoToast` 撤回吐司架构（对齐合并版 2.2 / 3.2 / 4.3 / 4.4 / 6.2）

### 7.1 新增文件与组件结构
- **`Core/DesignSystem/AppUndoToastStore.swift`**（`@MainActor final class AppUndoToastStore: ObservableObject`）：纯状态机与定时调度，注入可控时钟/调度器以支持无 `sleep` 单元测试；
- **`Core/DesignSystem/AppUndoToastView.swift`**（SwiftUI 视觉条）：
  - **圆角与曲率**：直接使用 B1 令牌 `RoundedRectangle(cornerRadius: Tokens.Radius.floating, style: Tokens.Radius.cornerStyle)`（`24pt` 连续曲率，收口 Telegram `25pt` 至 4pt 网格）；
  - **材质与无障碍降级**：底色取 B1 `Tokens.Colors.floatingSurface` + 条件 `.thinMaterial`；严格执行合并版 2.3 三条件门控，当 `@Environment(\.accessibilityReduceTransparency)` 为 `true` 时退回不透明纯色底（浅 `#F2F2F7` / 深 `#252525`），保障双模文字 AA 可读；
  - **两档时长（对齐合并版 4.3）**：
    - 普通轻提示（无撤销按钮）：默认 **`3.0s`**；
    - 带「撤销」按钮的破坏性操作：默认 **`5.0s`**；
  - **圆环倒计时与数字淡入（对齐合并版 3.2 & 4.3）**：左侧 `24×24pt` 区域展示平滑缩减的环形倒计时进度圈 + 居中剩余秒数（每次秒数跳变 `0.12s` 淡入）；
  - **单槽队列与幂等互斥结算**：
    - 同一时刻屏幕仅展示 1 条 Toast；新 Toast 到来时先结算旧 Toast；
    - 每个可撤销项内部持 `hasSettled: Bool` 互斥锁：**点「撤销」**取消定时器并执行 `onUndo()`（同时触发 `AppHaptics.success()`）；**倒计时到期 / 向下或向左划走 / 新 Toast 顶替 / App 退后台 / 账号登出**均立即单次执行 `onCommit()`，保证 `onUndo` 与 `onCommit` 严格二选一且至多触发一次；
  - **VoiceOver 适配**：展示时发送 `UIAccessibility.post(notification: .announcement, ...)`，在 `UIAccessibility.isVoiceOverRunning` 时把撤销窗口放宽至 `8.0s` 并保留显式按钮。

### 7.2 根层宿主挂载（`App/RootTabView.swift`）
- 将 `AppUndoToastStore` 作为登录会话级 `@StateObject` 持有在 `RootTabView` 并经 `.environmentObject(undoToast)` 注入全部 5 个 Tab（退出登录自动销毁前先调用 `flushPendingCommits()` 结算未到期提交）；
- `AppUndoToastHost` 挂在 `RootTabView` 的 `RootTabLayout` 之上、**`ChatRecordingOverlay` 之下**，根据底栏是否可见（`RootTabBarHiddenKey` / 键盘态）动态计算底部偏移，确保绝不遮挡 `CapsuleTabBar` 或 `ChatComposer`。

### 7.3 首批学习场景接入与数据安全边界（对齐合并版 4.4 & 6.4）
| 接入场景 | 目标文件 | 提交策略 | 安全边界 |
| --- | --- | --- | --- |
| **删除对话历史** | `Features/Chat/ChatView.swift:373`<br>`Features/Chat/ChatListModel.swift:104` | **5s 延迟提交**：点击左滑删除先记入 `pendingDeletionIDs` 隐藏行并暂停该会话订阅；5s 内点撤销立即恢复原位；到期后执行原 `deleteConversation(id:)`，若网络失败则自动恢复行并弹 3s 错误提示 | 完整保留 `deletedIDs` tombstone 与 `rowsProtectedDuringRefresh` 竞态防线 |
| **移出生词本** | `Features/Notebook/NotebookModel.swift`<br>`Features/Notebook/NotebookView.swift`<br>`Features/Notebook/NotebookWordDetailView.swift` | **5s 延迟提交**：先乐观从列表隐藏并弹出 5s Undo Toast；撤销即恢复，到期才调 `NotebookService` 移除接口；失败则回滚列表并提示 | 防止移出后词条笔记/复习关联意外不可恢复 |
| **清空只读离线缓存** | `Features/Me/OfflineContentView.swift:108-124` | **5s 延迟清空**：用 5s Undo Toast 替代只读缓存清空的阻断式 `confirmationDialog`，到期执行 `store.clearCurrentAccount(preservePendingReviews: true)` | **严守 O3 红线**：① 绝不删 `pending-reviews.json`；② `OfflineContentView.swift:130` 的「清空待同步评分队列」属于不可再生学习数据，**必须继续保留二次确认弹窗** |
| **零散轻提示收编** | `Features/Chat/ChatHistoryView.swift:21,99,302` | 将局部 `transientBanner` 统一迁至 `3s` 纯提示 `AppUndoToast` | 消除局部手写深色 `toastBackdrop` 硬编码 |

---

## 8. 第 4.3 节：录音交互闭环（长按 / 上滑锁定 / 左滑取消 / 波形）

### 8.1 聊天录音手势状态机升级（`Features/Chat/ChatRecordingGesture.swift`）
保留纯值类型（不依赖 SwiftUI / 麦克风 / 网络）与既有 **1s 最短（`1_000ms`）/ 120s 最长（`120_000ms`）** 硬守卫，将状态机升级为 **长按 + 左滑取消 + 上滑锁定（同时兼容右上滑转文字）** 完整闭环：

```text
                        长按 0.2s
  [idle] ─────────────────────────────────────────────▶ [pressing]
                                                         │  │  │  │
     左滑主导 dx <= -cancelThreshold (-84pt)             │  │  │  │ 垂直上滑 dy <= -lockThreshold (-68pt) 且 |dx| <= 48pt
  ┌──────────────────────────────────────────────────────┘  │  │  └──────────────────────────────────┐
  ▼                                                         │  │                                     ▼
[cancelZone] (cancelProgress: 0...1 连续跟手)                │  │  右上滑 dy <= -40pt 且 dx > 48pt    [locked] (免提长录，手指可松开！)
  ├─ 退回阈值内 ──▶ [pressing]                              │  │     ▼                                ├─ 显式点「取消」──▶ .discard
  ├─ 松手 ──▶ .discard ──▶ [idle]                           │  │  [transcribeZone]                    ├─ 显式点「转文字」──▶ .transcribe
  └─ 左滑达极限 (-120pt) ──▶ 立即触发自动取消               │  │     └─ 松手 ──▶ .transcribe          └─ 显式点「停止并发送」/120s超时 ──▶ .send
                                                            ▼
                                                直接松手 (>= 1s) ──▶ [send]
                                                短按松手 (< 1s)  ──▶ .discard
```

- **核心状态与数值契约**：
  1. `State` 枚举：`.idle`、`.pressing`、`.cancelZone`、`.transcribeZone`、`.locked`、`.send`；
  2. 新增连续归一化跟手进度（供 UI 走 `Tokens.Motion.tracking` 平滑驱动，非有限值 `NaN/Inf` 一律忽略）：
     - `cancelProgress: Double`（`0...1`）：扣除 `12pt` 死区后按左滑距离 `-dx` 映射到 `84pt`（`cancelThreshold`）；
     - `lockProgress: Double`（`0...1`）：扣除 `12pt` 死区后按垂直上滑距离 `-dy` 映射到 `68pt`（`lockThreshold`）；
  3. **轴向防误触滞回**：起手 `12pt` 死区防止微抖误触发；进入左滑轴需满足 `dx < -12 && abs(dx) > abs(dy) * 1.15`；进入上滑锁定轴需满足 `dy < -12 && abs(dx) <= 48`；右上角 `dy <= -40 && dx > 48` 仍保留快速直达 `.transcribeZone`（兼容原有用户习惯与 `ChatVoiceConfirmationTests`）；
  4. **锁定跃迁单向性**：当 `lockProgress >= 1.0` 且 `phase == .recording`（**绝不能在 `phase == .permission` 权限等待阶段锁定！**），状态立即跃迁为 `.locked`，随后 `move(...)` 不再改变状态，且手指松开触发 `releaseHoldIfNeeded()` 时返回 `nil`（不结束录音），只能由锁定态显式按钮动作 `finishLocked(action:durationMs:)` 或 120s 超时终结；
  5. **最短时长防线一致**：无论普通松手还是锁定态点「停止并发送 / 转文字」，若真实硬件时长 `< 1_000ms` 均判 `.discard` + 提示「说话时间太短，请至少录制 1 秒。」+ `AppHaptics.warning()`。

### 8.2 UIKit `ChatHoldToTalkButton` 与根层 `ChatRecordingOverlay` 协作（零重建铁律）
- **锚点上报与控件身份保护**：
  - `ChatHoldToTalkButton` 通过独立 `PreferenceKey` 上报按钮窗口坐标系 `CGRect`（供根层 `ChatRecordingOverlay` 将呼吸光晕圆与悬浮锁头胶囊精确定位在按钮正上方）；
  - 严守 `ChatRecordingLayoutTests` 黄金断言：按住期间 `HoldControl` 控件实例、frame、圆角（`22.5pt`）与命中状态零变化；
  - `touchesBegan` 立即调用 `AppHaptics.prepareImpact(.medium)`；0.2s 识别成功开录触发 `AppHaptics.medium()`；
  - 监听手势状态进入 `.locked` 时，`HoldControl` 立即安全释放 `activeTouch` 与已暂停的 `UIScrollView.panGestureRecognizer`，**但绝不调用 `model.endPress()` 或 `model.cancelHold()`**。
- **锁定态免提控制栏（对齐合并版 4.3 & 4.4「必须保留显式停止按钮」）**：
  - 根层 `ChatRecordingOverlay` 将命中测试更新为 `.allowsHitTesting(model.showsTextConfirmation || model.isLocked)`；
  - 进入 `.locked` 后，浮层经 `Tokens.Motion.contextMorph`（`0.38, 0.86`）平滑形变为底部锁定控制条：
    - 左侧：**显式「取消」按钮**（垃圾桶/×，点击丢弃当前录音并收起）；
    - 中央：实时时长（`.monospacedDigit()` + `.contentTransition(.numericText())`）+ **`AppVoiceWaveformView` 实时波形** + 可选本机实时转写预览摘要；
    - 右侧：**「转文字」按钮**（停录进入既有 `.confirming` 确认/编辑页）+ **显式「停止并发送」主按钮**（`Tokens.Colors.primaryFill`，最小触控区 ≥ `44×44pt`）；
  - **系统中断 / 退后台 / 蓝牙路由切换保护**：锁定态下发生 `scenePhase != .active`、`AVAudioSession.interruptionNotification` 或 `.AVAudioEngineConfigurationChange` 时，仍走 `ChatVoiceInputModel.suspend()` / `interrupt(message:)`，完整封存 `.m4a` 文件切回失败可重试/丢弃态，绝不静默丢弃或后台发送。

### 8.3 统一实时波形组件与 2.0s 呼吸光晕（双入口复用）
- **新增文件**：`Core/DesignSystem/AppVoiceWaveformView.swift`
  - 使用 SwiftUI **`Canvas`** 绘制等宽圆角竖条（按可用宽度自适应 `24～36` 根，每条宽 `3pt`、间距 `3pt`、静音基底最小高 `4pt`），彻底避免 20Hz 下 30+ 个 `Capsule` 视图节点高频触发 SwiftUI 布局 Diff 掉帧；
  - 在 `ChatVoiceInputModel` 与 `LessonSpeakingModel` 内接入轻量 EMA 电平平滑（`smoothed = prev * 0.35 + raw * 0.65`），并将 `ChatLiveRecorder`（`Features/Chat/ChatLiveRecorder.swift:192`）与 `LessonRecorder`（`Features/Lessons/LessonRecorder.swift:238`）的采样定时器间隔由 `0.1s` 升级为 **`0.05s`（20Hz）**，完整保留 `generation` 代次校验防释放后回调；
  - 新增配套子视图 **`AppRecordingPulseHalo`**，正式消费 `Tokens.Motion.recordingPulse`（`2.0s easeInOut`，满足 4.4 保留既有 2.0s 呼吸光晕的要求），光晕外扩幅度轻微映射实时音量但明确标注不代表识别进度，且在 `reduceMotion || scenePhase != .active` 时自动暂停。
- **课文逐句跟读入口复用（`Features/Lessons/LessonSpeakingView.swift`）**：
  - 保留现有 3 步流程、80×80 显式「开始/停止录音」大按钮与本地草稿留存契约（不强加长按，完全遵守 4.4 节「必须保留显式停止按钮」）；
  - 在录音步骤接入 **`AppVoiceWaveformView(levels: model.levels)`**（直接消费 `LessonSpeakingModel.swift:63` 已有 `levels`！）与 **`AppRecordingPulseHalo`**，并补齐 `AppHaptics`（开录 `.medium` / 停录 `.light` / 转写完成 `.success` / 权限或失败 `.error`）。

---

## 9. `accessibilityReduceMotion` 与 `accessibilityReduceTransparency` 全场景降级矩阵

| 场景 / 组件 | 正常态 | 无障碍降级态（`reduceMotion == true` / `reduceTransparency == true`） |
| --- | --- | --- |
| `CapsuleTabBar` 选中与图标微压 | `Tokens.Motion.tabSelection(0.32, 0.82)` 胶囊滑移 + 图标 `0.24s` 缩至 `0.87` 回弹 | `reduceMotion`：`animation: nil` 即时切换胶囊且跳过图标缩放，保留 `AppHaptics.light()` |
| 按钮按压 / 开关 / 列表与分段 | `snappy(0.28, 1.0)` / `standard(0.35, 0.85)` + 按钮 `0.97` 缩放 | `reduceMotion`：`animation: nil`，取消按压缩放，仅以颜色/描边反馈 |
| 闪卡 3D 翻面与横滑切词 | `tracking(0.08, 0.85)` 跟手 + `interactive(0.30, 0.85)` 回弹 + 3D Y 轴旋转 | `reduceMotion`：3D 角度恒 `0°`、无位移回弹，纯切面/极轻 `.opacity`，严守正面不泄题 |
| `AppUndoToast` 浮层 | `cardExpand(0.40, 0.88)` 底部滑入 + `0.12s` 数字过渡 + 条件 `.thinMaterial` | `reduceMotion`：纯 `.opacity` 淡入淡出、静态秒数；`reduceTransparency`：关闭 `.thinMaterial`，退回不透明纯色表面保 AA 对比度 |
| 聊天录音浮层 / 锁定 / 取消 / 波形 | `2.0s` 呼吸光晕 + `contextMorph` 锁头弹跳 + `tracking` 左滑跟手 + 20Hz Canvas 动态波形 | `reduceMotion`：停播 `2.0s` 呼吸光晕；锁定/取消以高对比色与明确文字切换取消位移动画；波形降级为静态等高/低频阶梯音量指示（不闪烁），秒表与手势/锁定按钮 100% 实时可用；保留显式锁定操作条 |
| 课文跟读录音面板 | `AppRecordingPulseHalo` + 20Hz 实时波形 | `reduceMotion`：停播脉冲光晕、静态低振幅波形条，显式开始/停止按钮与时长不受影响 |
| 聊天建议区展开（历史缺陷修复） | `ChatHistoryView.swift:93` 裸 `withAnimation` | 修复为 `withAppAnimation(Tokens.Motion.standard, reduceMotion: reduceMotion)` |
| `AppProgressViewStyle` 加载圈 | `TimelineView` 旋转 | 保持既有 `paused: reduceMotion || scenePhase != .active` 静止缺口圆环 |

---

## 10. 合并版第 3 / 4 章逐项勾销清单（全量 100% 对齐）

> 以下清单逐条映射 `docs/design/telegram-design-merge-version-20261225.md` 第 3 章（3.1～3.3）、第 4 章（4.1～4.4）及第 6 章关联项（C5 / 6.2 / 6.3 #6），明确每条在 B3 的落地归属或克制取舍，零遗漏。

### 10.1 第 3 章：动画系统（物理弹簧、转场曲线与 6 阶段长按 Morph）

| 编号 | 合并版出处 | 原文规范条目 | B3 处置结论 | 对应代码落点与验证 |
| :-: | :--- | :--- | :---: | :--- |
| **3-01** | `3.1` / `C5` / `6.2` | 方案 B 弹簧体系：`snappy(0.28, 1.0)`（临界阻尼，对照 `.noninteractive 0.30/1.0`）、`interactive(0.30, 0.85)`（手势松手续滑）、`tracking(0.08, 0.85)`（80ms 拖拽跟手），兼顾 `standard(0.35, 0.85)` | **B3 全量落地** | `Core/DesignSystem/Tokens.swift`、`Core/DesignSystem/AppMotion.swift`；新增 `Tests/MotionTokensTests.swift` 精确断言 `SpringSpec` 与 iOS 16 换算 |
| **3-02** | `3.1` | 大卡片展开回位 `duration: 0.40s, bounce: 0.12`（换算 `0.40 / 0.88`）与长按提取弹出 `0.42s, damping: 104.0`（SwiftUI 近似 `0.38 / 0.86`） | **B3 全量落地** | `Tokens.Motion.cardExpand`、`Tokens.Motion.contextMorph` 接入 `AppUndoToast`、录音形变与展开面板；`MotionTokensTests` 校验 |
| **3-03** | `3.1` / `C5` / `6.2` | `Tokens.Motion.tabSelection` 方案 B 契约重签：由旧 Figma `0.30s easeOut` 变更为 `.spring(0.32, 0.82)` | **B3 全量落地** | `Core/DesignSystem/Tokens.swift` 重签注释与常量 + `App/RootTabView.swift`；`RootTabLayoutTests` + `MotionTokensTests` 回归 |
| **3-04** | `3.1` | 通用自定义布局 32 槽采样缓存与 `ItemListRevealSpring(0.50s, 1.0)` | **部分采纳 / 不适用（合规与克制）** | SwiftUI 弹簧由系统原生积分，无需手写 32 槽位私有缓存；双向隐藏滑操按 4.4 不采纳 |
| **3-05** | `3.2` | 时长梯度矩阵：极速显隐 `0.05s~0.14s`（跨层 `0.10s`、Undo 数字 `0.12s`）、微反馈 `0.16s/0.20s`、Tab 图标微压回弹 `1.0→0.87(0.10s)→1.0(0.14s)`、标准 `.slide` 贝塞尔 `(0.33, 0.52, 0.25, 0.99)` | **B3 全量落地** | `Core/DesignSystem/Tokens.swift` + `AppMotion.swift`、`App/RootTabView.swift`（Tab 图标微压）、`AppUndoToastView.swift`（0.12s 倒计时） |
| **3-06** | `3.2` | 导航视差 `0.3`、遮罩 `black@10%`、阴影与自定义导航转场重抓 | **不采纳（原生保护）** | 遵守 4.4 红线与本 App 永久 `NavigationStack` 防双导航栏闪退架构，不接管系统 Push/Pop 转场；闪卡与浮层拖拽落地可打断重抓 |
| **3-07** | `3.2` | 防抖与速度连续性（禁比对派生 `CALayer.frame`、打断继承速度） | **B3 工程纪律落地** | 全站 SwiftUI 动画只绑定稳定状态值，手势追踪/松手统一用 `.interactiveSpring` 继承初速度 |
| **3-08** | `3.3 阶段 1` / `6.3 #6` | 长按左边缘 `< 8.0pt` 直接 `.failed` 让权系统返回 + `0.12s~0.20s` 延迟防误触 | **B3 全量落地** | `Features/Lessons/LessonSentenceText.swift` 补齐 `windowX < 8.0` 避让；新增 `Tests/LessonLongPressEdgeTests.swift`（或扩充 `LessonLookupTests`） |
| **3-09** | `3.3 阶段 2～6` | 蓄力渐进预览、手势夺权、比例补偿、跨层 `0.10s` 无缝交接、`contextMorph` 弹出、滑选与原位归还 | **B3 合规转译落地** | 普通菜单按 4.4 用系统 `.contextMenu`；录音按住→脉冲圆→锁头胶囊→锁定条完整应用跨层锚点 Morph 与 `0.10s` 淡变交接，不碰私有 Portal API |

### 10.2 第 4 章：交互模式、触觉分级、Undo 机制、4.3 录音闭环与学习取舍

| 编号 | 合并版出处 | 原文规范条目 | B3 处置结论 | 对应代码落点与验证 |
| :-: | :--- | :--- | :---: | :--- |
| **4-01** | `4.1` | 边缘返回手势仲裁（`edgeWidth = 16pt` vs 长按禁区 `< 8pt`，三级横向让权） | **B3 落地长按让权 / 导航走原生** | 课文长按落实 `< 8pt` 让权；闪卡横滑已有 `StudyCardGesture` 方向锁；不自研劫持系统全屏返回（守 4.4 红线） |
| **4-02** | `4.1` / `4.4` | 两段式列表滑操（确认阈值 `52.5%` / 破坏 `width - 29` / 武装 `75%` / `0.7` 幂阻尼） | **不采纳（4.4 明确克制）** | 遵守 4.4「学习主动作不藏在纯手势里」，保留原生 `List` 显式滑动操作与可见按钮，以 5s `AppUndoToast` 承接防误删 |
| **4-03** | `4.2` | 11 级触觉反馈体系（`tap`、`veryLight/click05(0.3)`、`click06(0.4)`、`light`、`soft`、`medium`、`rigid(intensity)`、`heavy`、`success`、`warning`、`error`） | **B3 全量落地** | 新增 `Core/DesignSystem/AppHaptics.swift` 并接入 Tab、开关、闪卡、拼写/听写/配对、查词、聊天录音、课文跟读、Undo Toast；新增 `Tests/AppHapticsTests.swift` |
| **4-04** | `4.2` | 触觉 `prepare()` 预热消除首震延迟 + 实例销毁 `1.0s` 延迟释放防截断 | **B3 全量落地** | `AppHaptics.swift` 内置 `prepare*` 与可测试 1.0s 延迟释放调度器；`AppHapticsTests` 断言验证 |
| **4-05** | `4.3` / `4.4` / `6.2` | 底部可撤销 `AppUndoToast`（`24pt` 连续圆角、条件毛玻璃 + `reduceTransparency` 降级、普通 `3s` / 撤销 `5s`、圆环倒计时 + `0.12s` 数字淡入） | **B3 全量落地** | 新增 `Core/DesignSystem/AppUndoToastStore.swift` & `AppUndoToastView.swift`，挂载 `App/RootTabView.swift`；首批接入删除对话、移出生词本、清空只读离线缓存与聊天轻提示；新增 `Tests/AppUndoToastTests.swift` |
| **4-06** | `4.3` / `4.4` | **4.3 语音录制闭环**：长按开录 + `2.0s` 呼吸光晕 + 左滑取消轨 + 上滑进入悬浮锁头胶囊松手免提长录 + 实时波形 + **必须保留显式停止按钮** | **B3 全量落地** | 升级 `ChatRecordingGesture.swift`、`ChatHoldToTalkButton.swift`、`ChatRecordingOverlay.swift`、`ChatVoiceInputModel.swift`、`ChatLiveRecorder.swift`；新增 `Core/DesignSystem/AppVoiceWaveformView.swift`（Canvas 20Hz EMA + `AppRecordingPulseHalo`）并复用到 `LessonSpeakingView.swift` / `LessonRecorder.swift`；扩充 `ChatRecordingGestureTests` / `ChatRecordingLayoutTests` / `ChatVoiceInputModelTests` / `LessonSpeakingModelTests` |
| **4-07** | `4.4` / `2.3` | 无障碍降级（`accessibilityReduceMotion` 全场景覆盖 + `accessibilityReduceTransparency` 条件模糊三条件降级） | **B3 全量落地** | `AppMotion.swift` 统一收口 + 修复 `ChatHistoryView.swift:93` 漏判 + 录音/波形/光晕/Toast/Tab/闪卡全场景降级；新增 `Tests/MotionTokensTests.swift` 涵盖降级策略断言 |
| **4-08** | `4.4` / `0.2` | 明确不采纳项：全屏手势劫持、花哨动态壁纸、下拉隐藏归档、纯隐藏滑操、搬运 Telegram 源码或私有 API | **永久排除** | 作为实施 Review 检查项严格守卫 |

**第 3 / 4 章勾销统计（共 17 条）**：
- **B3 全量/合规转译落地**：13 条（`3-01`、`3-02`、`3-03`、`3-05`、`3-07`、`3-08`、`3-09`、`4-01`(长按让权)、`4-03`、`4-04`、`4-05`、`4-06`、`4-07`）
- **明确不采纳/克制排除（严格遵循合并版 0.2 & 4.4 节裁决）**：4 条（`3-04` 私有采样缓存、`3-06` 接管系统导航转场、`4-02` 双向隐藏滑操、`4-08` 社交化/违规项）

---

## 11. 实施文件清单、分步顺序与验收方案（供后续实施执行）

### 11.1 预计新增文件（8 个）
1. `Core/DesignSystem/AppMotion.swift`（`SpringSpec`、统一 `withAppAnimation` / `appAnimation`、`reduceMotion` 降级辅助）
2. `Core/DesignSystem/AppHaptics.swift`（11 级触觉引擎、`prepare` 预热、1.0s 延迟释放、50ms 节流与 `HapticFeedbackProviding` 协议）
3. `Core/DesignSystem/AppUndoToastStore.swift`（单槽队列、3s/5s 定时器、幂等互斥 `onUndo`/`onCommit` 结算）
4. `Core/DesignSystem/AppUndoToastView.swift`（`24pt` `.continuous` 浮层条、条件毛玻璃 + `reduceTransparency` 降级、圆环倒计时 + `0.12s` 数字淡入）
5. `Core/DesignSystem/AppVoiceWaveformView.swift`（Canvas 20Hz EMA 波形组件 + `AppRecordingPulseHalo` 2.0s 呼吸光晕）
6. `Tests/MotionTokensTests.swift`（重签 `tabSelection(0.32, 0.82)`、全套弹簧参数与 `reduceMotion` 策略断言）
7. `Tests/AppHapticsTests.swift`（11 级映射、预热、50ms 节流与 1.0s 延迟释放确定性单测）
8. `Tests/AppUndoToastTests.swift`（3s/5s 时长、撤销回滚、到期/划走/顶替/退后台幂等单次提交单测）

### 11.2 预计修改核心文件
- **设计令牌与根容器**：`Core/DesignSystem/Tokens.swift`、`Core/DesignSystem/AppButtonStyle.swift`、`Core/DesignSystem/AppToggleStyle.swift`、`App/RootTabView.swift`
- **动效与避让收口**：`Features/Study/StudyFlashcardView.swift`、`Features/Study/StudyView.swift`、`Features/Hubs/PracticeEntryGrid.swift`、`Features/Wordbook/WordbookView.swift`、`Features/Lessons/LessonSentenceText.swift`、`Features/Chat/ChatHistoryView.swift`
- **Undo Toast 业务接入**：`Features/Chat/ChatView.swift`、`Features/Chat/ChatListModel.swift`、`Features/Notebook/NotebookModel.swift`、`Features/Notebook/NotebookView.swift`、`Features/Notebook/NotebookWordDetailView.swift`、`Features/Me/OfflineContentView.swift`
- **4.3 录音闭环与波形复用**：`Features/Chat/ChatRecordingGesture.swift`、`Features/Chat/ChatHoldToTalkButton.swift`、`Features/Chat/ChatRecordingOverlay.swift`、`Features/Chat/ChatVoiceInputModel.swift`、`Features/Chat/ChatLiveRecorder.swift`、`Features/Lessons/LessonRecorder.swift`、`Features/Lessons/LessonSpeakingView.swift`
- **测试登记与扩展**：`Scripts/select_xctest_targets.py`（在 `CORE_APP_TEST_FILES` 登记 3 个新测试文件）、`Tests/ChatRecordingGestureTests.swift`、`Tests/ChatRecordingLayoutTests.swift`、`Tests/ChatVoiceInputModelTests.swift`、`Tests/LessonSpeakingModelTests.swift`、`Tests/LessonLookupTests.swift`

### 11.3 分步实施顺序
1. **Phase 1（动效基座 + `tabSelection` 重签 + `AppHaptics` + 8pt 避让）**：落地 `Tokens.Motion` 方案 B 弹簧表、`AppMotion.swift`、`AppHaptics.swift`、`CapsuleTabBar` 重签与图标微压、修复 `ChatHistoryView:93`、`LessonSentenceText` `< 8pt` 避让，补齐 `MotionTokensTests` & `AppHapticsTests`。
2. **Phase 2（`AppUndoToast` 与首批业务接入）**：落地 `AppUndoToastStore/View` 并挂载到 `RootTabView`，接入删除对话、移出生词本、清空只读离线缓存与聊天轻提示，补齐 `AppUndoToastTests`。
3. **Phase 3（4.3 录音闭环 + 统一波形）**：升级 `ChatRecordingGesture` / `ChatHoldToTalkButton` / `ChatRecordingOverlay` / `ChatVoiceInputModel` / `ChatLiveRecorder`，落地 `AppVoiceWaveformView` + `AppRecordingPulseHalo` 并复用到 `LessonSpeakingView` / `LessonRecorder`，补全录音手势/布局/状态机单测。

### 11.4 端到端验证矩阵（严禁触发 IPA）
1. **Linux 静态校验**：
   - `python3 -I Scripts/validate_scaffold.py .`（确认工程配置与 B1/Speaker 颜色资源零破坏）；
   - `python3 -I -m unittest discover -s Scripts -p 'test_select_xctest_targets.py' -v`（确认零孤儿测试守卫全绿）；
   - 静态扫描确认零裸 `withAnimation(`（除 `RootTabLayout.swift:97` 键盘同步外全部收口至 `withAppAnimation`）。
2. **macOS Simulator XCTest（常规 PR 触发 `.github/workflows/ios-tests.yml`）**：
   - 因改动涉及 `Core/` 与 `App/`，自动命中 Level 1 执行全量 XCTest；重点验证 `MotionTokensTests`、`AppHapticsTests`、`AppUndoToastTests`、`ThemeTokensContrastTests`、`RootTabLayoutTests`、`RootTabNavigationContainerTests`、`ChatRecordingGestureTests`、`ChatRecordingLayoutTests`、`ChatVoiceInputModelTests`、`StudyGestureTests`、`UILayoutAndContrastRegressionTests` 全部通过（`failed == 0 && skipped == 0`）。
3. **真机交互人工验收清单**（待实施完成合入前确认）：
   - 连续快速切换 5 个 Tab 观察胶囊弹簧打断顺滑度与图标微压；
   - 聊天长按说话：左滑取消跟手回退/触发、上滑进入锁头胶囊松手持续录音、锁定条点击取消/转文字/停止发送、1s 短按拦截、后台中断保文件、20Hz 波形流畅不掉帧；
   - 课文句行左边缘 `< 8pt` 侧滑返回不误触发长按查词；
   - 系统「减弱动态效果」+「降低透明度」双开验证全场景优雅降级。
4. **IPA 红线核查**：不修改 `.github/workflows/ios-ipa.yml`，不推送 `v*` tag，不触发 IPA workflow。
