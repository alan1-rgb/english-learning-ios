# English Learning iOS 真机两 Bug 修复计划

## Context

- **代码基线**：`main` 分支 `319c432`（包含 PR #73 导航栈收敛与 PR #74 UI 布局/对比度修复）。
- **真机反馈（最新 IPA）**：
  1. **问题一**：播放课文音频时（当时为新概念第3册 `0..Thirteen Equals One`）点击「听写」会导致 App 卡死，且在「设置 → 诊断日志」中看不到任何可导出的崩溃日志。
  2. **问题二**：闪卡页面无法通过左右滑动切换卡片。
- **计划目标**：给出基于源码行号的精确根因链、最小且稳健的修复方案、对主线程挂死看门狗日志的必要性评估与落盘设计，以及 100% 确定性的 XCTest 验收方案（**禁止触发 IPA CI**）。

---

## 问题一：播放课文音频时点击「听写」卡死 & 无崩溃日志

### 1. 为什么设置页没有可导出的崩溃日志？

- `Core/Diagnostics/CrashLogStore.swift:56-63, 189-221, 364-375` 仅捕获两类事件：
  1. Objective-C 未捕获异常（`NSSetUncaughtExceptionHandler`）；
  2. 6 个 POSIX 致命信号（`SIGABRT / SIGSEGV / SIGBUS / SIGILL / SIGTRAP / SIGFPE`）。
- 主线程挂死/死锁/SwiftUI 无限更新循环不会抛出异常也不会触发上述信号；用户上滑强杀或系统 Watchdog（`0x8badf00d`）终止进程发出的是内核 `SIGKILL`，进程内无法捕获。因此 `Application Support/CrashLogs/` 为空，`Features/Settings/SettingsView.swift:436-441` 显示“暂无崩溃日志”。

### 2. 逐条根因（文件行号证据）

#### 根因 1A（主因 · SwiftUI 导航图挂死）：`LessonReaderContent` 在外层 `NavigationStack(path:)` 内同级叠加 3 个布尔 `.navigationDestination(isPresented:)`，与播放期 250ms 高频重绘和 `LessonHidesRootTabBar` 偏好震荡撞车
- **外层栈已是路径驱动**：PR #73 将 `Features/Lessons/LessonsView.swift:99`、`Features/Home/HomeView.swift:67`、`Features/Me/MeView.swift:59` 全部改造为 `NavigationStack(path:)`。
- **子视图违规混用且同级叠加 3 个布尔路由**：`Features/Lessons/LessonView.swift:27-30` 对 `LessonPage` 包裹了 `.id(navigation.lessonId)` 和 `.modifier(LessonHidesRootTabBar())`，而内部 `LessonReaderContent` 在 `Features/Lessons/LessonView.swift:148-164` **同级叠加了 3 个 `.navigationDestination(isPresented:)`**（`$showsSentenceDictation`、`$showSettings`、`$showWord`）。项目自身在 `Features/Dictionary/DictionaryView.swift:21` 已踩过同级多 `navigationDestination(isPresented:)` 冲突的坑。
- **高频重绘放大触发概率**：播放期间 `Features/Lessons/LessonAudioPlayer.swift:45-56` 每 250ms 触发 `timeObserver` 更新 `Features/Lessons/LessonModel.swift:15, 361` 的 `@Published private(set) var positionMs`。但全仓库**没有任何 SwiftUI 视图展示或订阅 `LessonModel.$positionMs`**（底部播放器只显示句号 `currentSentenceIndex`，`Features/Lessons/LessonTransportControls.swift:102, 190`）。结果播放中整棵 `LessonReaderContent`（含 3 个 `.navigationDestination`、`GeometryReader`、`ScrollView`）每秒无意义重绘 4 次。
- **点击「听写」瞬间的状态风暴**：`openDictation()`（`Features/Lessons/LessonView.swift:453-470`）在同一帧连续改 `@State sentenceDictation` → 调 `model.suspend()`（同步触发 `LessonModel` 与 `LessonAudioPlayer` 变更）→ 置 `showsSentenceDictation = true`；转场期间 `LessonReaderContent.onDisappear`（`Features/Lessons/LessonView.swift:184-188`）调 `model.deactivate()` 再次改 `@Published isActive` 与 `audio.reset()`，且 `LessonView.swift:30` 与 `LessonView.swift:151` 两处 `LessonHidesRootTabBar` 令 `App/RootTabLayout.swift:33` 的 `RootTabBarHiddenKey` 在 push 期间翻转。在 iOS 16–18 上，这极易触发 SwiftUI `NavigationStack` 协调引擎进入主线程无限更新循环（UI 彻底冻结，无崩溃日志）。

#### 根因 1B（高危 · 主线程同步 XPC 阻塞与双播放器会话争夺）：暂停/释放音频时在 `@MainActor` 主线程同步调用 `AVAudioSession.setActive(false, options: .notifyOthersOnDeactivation)`
- `Features/Lessons/LessonAudioPlayer.swift:170-179, 268-273`：`pause()` 在主线程执行 `player.pause()` 后，未等硬件音频管线停稳即**同步**调用 `AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)`；`deinit`（第 288-299 行）同样同步调用。
- `setActive(false, options: .notifyOthersOnDeactivation)` 是同步跨进程 XPC 调用（与 `mediaserverd` 交互），在真机播放中或蓝牙耳机路由下可能阻塞主线程数百毫秒乃至数秒；且同 App 紧接着进入 `DictationView`（`Features/Dictation/DictationView.swift:19, 49`）马上新建第二个 `LessonAudioPlayer` 重新下载并准备同课音频，刚通知系统释放会话又立即争夺激活，放大了 `mediaserverd` 阻塞与竞态。
- `Features/Lessons/LessonAudioPlayer.swift:221-242`：`reset()` 在 `onDisappear` 转场帧同步执行 `replaceCurrentItem(with: nil)` 与 `FileManager.default.removeItem(at: fileURL)`。

#### 根因 1C（高危 · TTS 释放主线程死锁隐患）：全仓库唯一 `worker.sync` 位于主线程 `AudioQueueDispose` 路径
- `Core/TTS/TTSStreamingAudio.swift:143-157`：`TTSAudioEngine.dispose()` 被 `@MainActor` 的 `TTSSystemAudio.dispose()` 在点击听写（`model.suspend()` → `reading.stop()`）时直接调用，在主线程同步执行 `worker.sync { AudioQueueStop(queue, true); AudioQueueDispose(queue, true) }`，随后第 61 行继续主线程同步 `AVAudioSession.setActive(false, options: .notifyOthersOnDeactivation)`。若 `worker` 正执行 `AudioFileStreamParseBytes`/`AudioQueueStart`，或 CoreAudio 内部回调与主线程 AudioSession 锁互等，将直接造成 AB-BA 主线程死锁。
- `Core/TTS/TTSLocalSpeechGroup.swift:48-57` 同样在主线程 `stopSpeaking(at: .immediate)` 后立即同步 `AVAudioSession.setActive(false, ...)`。

### 3. 最小修复方案（问题一）

1. **彻底移除 `LessonReaderContent` 中 3 个同级 `.navigationDestination(isPresented:)`，统一接入外层 `NavigationStack(path:)` 值类型路由**：
   - 新增轻量值类型 `LessonReaderDestination: Hashable`（放于 `Features/Lessons/LessonView.swift` 或 `LessonsRoute` 同级）：
     - `case dictation(lessonId: String, version: Int, initialSentenceIndex: Int)`
     - `case settings`
     - `case wordDetail(wordID: String, source: DictionaryLessonSource)`（令 `DictionaryLessonSource` 遵循 `Hashable`）
   - 在 `LessonsService` 内新增轻量的 `DictationSessionStore`（与现有 `LessonProgressStore` / `LessonSpeakingStore` 同模式，按登录会话生命周期隔离），按 `(lessonId, version)` 缓存并复用 `DictationModel`，使 `LessonReaderDestination.dictation` 只需携带纯值参数，返回课文再进入仍保留草稿。
   - 定义极简环境动作 `@Environment(\.pushLessonReaderDestination)`：
     - 在 3 个外层 `NavigationStack(path:)` 宿主（`Features/Lessons/LessonsView.swift`、`Features/Home/HomeView.swift`、`Features/Me/MeView.swift`）注册 `.navigationDestination(for: LessonReaderDestination.self)` 并将 `path.append($0)` 注入环境；同时将 `Features/Me/LearningHistoryView.swift:127` 进入课文的路径与 `MeView`/`HomeView` 保持一致；
     - 未注入环境（仅孤立预览/单测）时回落为**单一**枚举驱动的 `.fullScreenCover` / `.sheet`，保证 `LessonReaderContent` 永不再出现任何同级多 `.navigationDestination(isPresented:)`。
   - 在 `openDictation()` 中记录脱敏面包屑（`lesson:dictation.open`），先同步完成轻量状态暂停（不阻塞主线程），再通过值类型路径压入 `DictationView`。
   - 消除播放期整页高频重绘：将 `Features/Lessons/LessonModel.swift:15` 的 `@Published private(set) var positionMs = 0` 改为非 `@Published` 的 `private(set) var positionMs = 0`（保留 `LessonAudioPlayer.@Published positionMs` 以兼容既有单测 `Tests/LessonPlayerIntegrationTests.swift`），仅当 `currentSentenceIndex` / `highlightedSentenceIndex` 跨句改变时才重绘阅读页。
   - 平滑底栏隐藏偏好：整理 `LessonView.swift:30` 与 `DictationView` 侧的 `LessonHidesRootTabBar`，避免 push 转场帧中 `RootTabBarHiddenKey` 发生 `true → false → true` 瞬时抖动。

2. **引入轻量 `AudioSessionCoordinator` 异步化停用与防抖合并，根除主线程 XPC 阻塞**：
   - 新增 `Core/Audio/AudioSessionCoordinator.swift`（零第三方依赖，可注入测试替身）：
     - `activate(category:mode:options:)` 记录激活代次并取消任何待执行的延迟停用任务；
     - `scheduleDeactivate(delayNanoseconds: 250_000_000)` **仅在专用串行后台队列**延迟执行 `AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)`，且执行前校验代次未变；
     - 若 250ms 内听写页或同 App 其他播放器立刻再次激活，直接跳过停用，既不阻塞主线程，也不误发 `.notifyOthersOnDeactivation`。
   - 将 `LessonAudioPlayer`（含 `pause()` 与 `deinit`）、`TTSSystemAudio`、`TTSLocalSpeechGroup`、`LessonRecorder` 的停用调用统一收口到 `AudioSessionCoordinator.scheduleDeactivate()`；`LessonAudioPlayer.reset()` 的临时文件删除改在后台队列执行。

3. **消除 `TTSStreamingAudio` 主线程 `worker.sync` 死锁风险**：
   - 修改 `Core/TTS/TTSStreamingAudio.swift:143-157`：`TTSAudioEngine.dispose()` 改用轻量锁保护的 `disposed` 标记立即阻断所有后续事件回调，然后通过 `worker.async`（不再用 `worker.sync`）在后台串行队列中执行 `AudioQueueStop(queue, true)`、`AudioQueueDispose(queue, true)` 与 `AudioFileStreamClose(stream)`，并确保 `self` 由闭包强持有直至 C 资源彻底销毁完毕后才释放，避免悬垂指针。

### 4. 主线程挂死看门狗日志评估与最小设计

- **必要性评估：非常必要，建议纳入本次修复。**
  - **原因**：现有 `CrashLogStore` 对主线程挂死/死锁/Watchdog `0x8badf00d` 完全无感，真机一旦发生卡死，用户打开设置页只会看到“暂无崩溃日志”，极难定位现场。
  - **复用与成本**：直接复用 `CrashLogStore.writeReport`、`maxReports` 轮转、脱敏面包屑环形缓冲及 `SettingsView` 既有的 `ShareLink` 导出/清空能力，改动极小、零第三方依赖。
- **最小安全设计（`Core/Diagnostics/MainThreadWatchdog.swift`）**：
  - 仅在 App **前台活跃态**（监听 `UIApplication.didBecomeActiveNotification` / `willResignActiveNotification` / `didEnterBackgroundNotification`）运行，退后台或非活跃态自动暂停，避免系统挂起误报。
  - 在专用后台串行队列使用 `DispatchSourceTimer`（间隔 `1.0s`）向 `DispatchQueue.main.async` 投递轻量心跳；若连续超过阈值（`4.0s`）未收到主线程心跳响应，则调用 `CrashLogStore.writeReport(title: "Main Thread Hang", body: ...)` 落盘。
  - **防刷屏**：单次挂死仅落盘 1 份，直到主线程恢复心跳才重新武装。
  - **安全取舍（不挂起主线程抓 Mach 栈）**：不调用高风险的 `thread_suspend` 跨线程抓栈（避免在持有系统锁时二次死锁），改为在关键切换节点补全脱敏面包屑（如 `lesson:open`、`lesson:audio.play`、`lesson:audio.pause`、`lesson:dictation.open`、`dictation:load`），落盘内容包含卡死时长 + 最近 20 条脱敏面包屑 + 设备/版本头，0 死锁风险、0 隐私泄露。
  - **调试/测试隔离**：复用 `CrashLogStore` 的测试/截图跳过逻辑，并额外检测 `sysctl` `P_TRACED`（Xcode 调试断点挂起主线程时不误报）。在 `App/EnglishLearningApp.swift:30` 与 `CrashLogStore.shared.install()` 一并启动。
  - **设置页文案微调**：`Features/Settings/SettingsView.swift:373-380` 诊断日志说明补充“包含崩溃与主线程卡死记录”，复用全部现有导出/清空 UI。

---

## 问题二：闪卡无法通过左右滑动切换卡片

### 1. 根因定位（文件行号证据）

#### 根因 2A（决定性根因 · 100% 导致松手永不切卡）：`@GestureState` 在 `.onEnded` 执行前已被 SwiftUI 重置回默认值
- `Features/Study/StudyFlashcardView.swift:21-22` 声明：
  ```swift
  @GestureState(resetTransaction: Transaction(animation: Tokens.Motion.standard))
  private var drag = StudyCardGesture()
  ```
- `Features/Study/StudyFlashcardView.swift:315-331` 在 `.updating($drag)` 中写入 `state.isHorizontal` 与 `state.startedEnabled`，但在 `.onEnded` 中读取 `drag.destination(...)`：
  ```swift
  .onEnded { value in
      guard let direction = drag.destination(
          x: Double(value.translation.width), y: Double(value.translation.height), width: Double(width),
          canGoPrevious: model.canGoPrevious, canGoNext: model.canGoNext
      ) else { return }
      pronunciation.stop()
      navigate(direction)
  }
  ```
- **SwiftUI 运行时规范**：手势结束时，SwiftUI **先**将 `@GestureState` 重置为初始值 `StudyCardGesture()`（此时 `isHorizontal == nil`、`startedEnabled == nil`、`offset == 0`），**再**调用 `.onEnded` 闭包。
- 而 `Features/Study/StudyCardGesture.swift:35-43` 的 `destination(...)` 要求 `guard isHorizontal == true, startedEnabled == true`，因此 `.onEnded` 读取重置后的 `drag` 时**永远返回 `nil`**！表现就是：手指拖动时卡片能跟手偏移，但松手永远弹回原位、无法切卡。
- **同源故障点**：`Features/Study/SpellingCardView.swift:15, 271-291` 使用了完全相同的 `@GestureState private var drag = StudyCardGesture()` 并在 `.onEnded` 里读 `drag.destination(...)`，拼写卡横滑切词同样 100% 失效。
- **为什么现有单测未发现**：`Tests/StudyGestureTests.swift:119-125` 手动创建局部 `var gesture = StudyCardGesture()` 直接 `update` 后立刻 `destination`，没有经过 `@GestureState` 重置语义。

#### PR #74 影响核查（已排除）
- 核对 `0e75b68` 对 `Features/Study/` 的完整 diff：
  - `Features/Study/StudyFlashcardView.swift` 仅新增正面状态胶囊 `frontMetaText`、回忆提示文案与音标按钮浅蓝底衬，未改动任何手势；
  - `Features/Study/StudyView.swift:656-667` 仅在大屏正面给卡片施加 `.frame(maxHeight: frontMaxHeight)`（450pt），不拦截卡片主体手势。
- 因此 PR #74 **未破坏**滑动手势；该 Bug 自引入 `StudyCardGesture` 起即潜伏在 `@GestureState` 误用中。

#### 次要交互冲突排查（`ScrollView` / 点击翻面）
- `Features/Study/StudyCardChrome.swift:71` 在卡片中区嵌套 `ScrollView(.vertical, showsIndicators: false)`，`Features/Study/StudyFlashcardView.swift:60` 使用 `.simultaneousGesture(cardDrag)` 共存，`cardBody`（第 113 行）使用 `.onTapGesture`。
- 拖动位移超过 `minimumDistance = 16` 后 `onTapGesture` 自动失败，不与翻面冲突；但短内容（如闪卡正面）下 `ScrollView` 默认纵向弹性回弹，略斜横滑时会引起上下微抖甚至导致系统取消 `DragGesture`（不触发 `onEnded`）。

### 2. 最小修复方案（问题二）

1. **完善 `StudyCardGesture` 生命周期 API（`Features/Study/StudyCardGesture.swift`）**：
   - 新增 `mutating func end(x: Double, y: Double, width: Double, canGoPrevious: Bool, canGoNext: Bool, canNavigate: Bool = true) -> StudySwipeDirection?`：
     - 若手势极快直接进入结束帧尚未锁定方向，先兜底调用一次 `update(...)`；
     - 调用 `destination(...)` 计算切词方向；
     - 立即将自身重置为初始态（`self = StudyCardGesture()`）并返回结果。
   - 新增 `mutating func cancel()`：将自身重置为初始态，用于系统中断手势或切卡时清理偏移。
2. **修复 `StudyFlashcardView.swift` 与 `SpellingCardView.swift` 的手势状态持有方式**：
   - 将 `@GestureState private var drag = StudyCardGesture()` 替换为：
     - **`@State private var drag = StudyCardGesture()`**（跨 `onChanged` → `onEnded` 稳定保留 `isHorizontal`、`startedEnabled` 与 `offset`，绝不会被提前重置）；
     - **`@GestureState private var isDragging = false`**（仅作手势存活哨兵：`.updating($isDragging) { _, active, _ in active = true }`）。
   - `.onChanged` 中无动画更新 `drag.update(...)`；
   - `.onEnded` 中先通过 `drag.end(...)` 结算方向：
     - 若返回有效 `direction`，直接停音并 `navigate(direction)`（`drag` 已同步归零）；
     - 若为 `nil`，在 `withAnimation(reduceMotion ? nil : Tokens.Motion.standard)` 中复位回弹。
   - `.onChange(of: isDragging)`：当手势被系统取消（来电/侧滑/`ScrollView` 抢占）而未走 `onEnded` 时，若 `drag.offset != 0` 则带回弹动画执行 `drag.cancel()`，防止卡片卡死在半偏移状态。
   - 切卡时（`.onChange(of: card.id)` / `.onChange(of: model.currentCard?.id)`）同步调用 `drag.cancel()`。
   - `SpellingCardView.swift:272` 同步显式使用 `coordinateSpace: .global`，与 `StudyFlashcardView.swift:316` 保持一致。
3. **优化短内容卡片内 `ScrollView` 纵向抖动（iOS 16.0 兼容）**：
   - 在 `Features/Study/StudyCardChrome.swift:71` 的 `ScrollView(.vertical, showsIndicators: false)` 上添加条件封装：在 `#available(iOS 16.4, *)` 时应用 `.scrollBounceBehavior(.basedOnSize)`，使正面和短释义背面横滑时不再上下晃动，长释义溢出仍可正常纵向滚动。

---

## 涉及修改与新增的关键文件清单

| 模块 | 文件路径 | 变更内容 |
| --- | --- | --- |
| 音频会话协调 | `Core/Audio/AudioSessionCoordinator.swift`（新增） | 后台串行队列延迟停用 `AVAudioSession` + 代次取消防抖，支持测试注入 |
| TTS 音频释放 | `Core/TTS/TTSStreamingAudio.swift`、`Core/TTS/TTSLocalSpeechGroup.swift` | 消除主线程 `worker.sync` 销毁 `AudioQueue`，接入 `AudioSessionCoordinator` |
| 课文播放器与模型 | `Features/Lessons/LessonAudioPlayer.swift`、`Features/Lessons/LessonModel.swift`、`Features/Lessons/LessonRecorder.swift` | 停用会话与删文件移出主线程；移除 `LessonModel.positionMs` 冗余 `@Published` |
| 课文→听写路由 | `Features/Lessons/LessonView.swift`、`Features/Lessons/LessonsService.swift`、`Features/Lessons/LessonsView.swift`、`Features/Home/HomeView.swift`、`Features/Me/MeView.swift`、`Features/Dictionary/DictionaryModels.swift` | 移除 3 个同级 `.navigationDestination(isPresented:)`，统一为值类型 `LessonReaderDestination` + `DictationSessionStore` 缓存 + 脱敏面包屑 |
| 挂死看门狗 | `Core/Diagnostics/MainThreadWatchdog.swift`（新增）、`App/EnglishLearningApp.swift`、`Features/Settings/SettingsView.swift` | 前台主线程心跳超时检测，复用 `CrashLogStore.writeReport` 落盘与设置页导出 |
| 闪卡/拼写手势 | `Features/Study/StudyCardGesture.swift`、`Features/Study/StudyFlashcardView.swift`、`Features/Study/SpellingCardView.swift`、`Features/Study/StudyCardChrome.swift` | `@State` 持有手势状态 + `@GestureState` 哨兵防中断残留；`end()`/`cancel()` 结算；iOS 16.4+ `scrollBounceBehavior(.basedOnSize)` |
| 确定性单测 | `Tests/StudyGestureTests.swift`、`Tests/LessonAudioPlayerTests.swift`、`Tests/DictationPlaybackTests.swift`、`Tests/CrashLogStoreTests.swift`（或新增 `Tests/MainThreadWatchdogTests.swift`、`Tests/AudioSessionCoordinatorTests.swift`） | 全链路确定性 XCTest 回归测试 |

---

## 验收方式（确定性 XCTest，禁止触发 IPA CI）

> **硬性约束**：本次仅运行本地静态检查与 PR 独立 XCTest（`.github/workflows/ios-tests.yml`），**禁止触发 `.github/workflows/ios-ipa.yml`、禁止打 tag、禁止执行 archive/IPA 打包**；所有新增单测必须确定性通过，不依赖脆弱 UI 触摸驱动或壁钟 `sleep`。

### 1. 本地静态校验（Linux）
- `.venv/bin/python -I Scripts/validate_scaffold.py .`
- `git diff --check`

### 2. 确定性 XCTest 单测清单（PR `ios-tests.yml` 在 Simulator 执行）
1. **闪卡 & 拼写滑动手势（`Tests/StudyGestureTests.swift`）**：
   - 覆盖完整 `update(...)` → `end(...)` 生命周期：左滑超过阈值返回 `.next`、右滑返回 `.previous`，且 `end(...)` 后状态机自动归零；
   - 覆盖“极速轻扫直接触发 `end(...)`”场景：即使前置无 `update`，仍能按位移与方向正确返回目标；
   - 覆盖“手势被系统取消（未走 `end` 而走 `cancel()`）”场景：偏移量与方向锁完全归零、不误导航；
   - 保留并回归验证竖向滚动锁、加载中起拖锁、斜滑拒判、边界阻尼回弹、拼写聚焦屏蔽横滑。
2. **音频会话与播放→听写切换状态机（`Tests/LessonAudioPlayerTests.swift`、`Tests/DictationPlaybackTests.swift`、`Tests/AudioSessionCoordinatorTests.swift`）**：
   - `AudioSessionCoordinator` 注入 mock session 与可控串行队列：验证 `scheduleDeactivate` 永不在主线程同步执行；验证停用延迟窗口内再次 `activate` 会取消前一次停用（模拟课文停播→听写开播切换）；
   - `LessonModel` 播放位置更新单测：验证同句内连续 `updatePlaybackPosition` 更新 `model.positionMs` 时**不触发** `LessonModel.objectWillChange`，仅跨句改变 `currentSentenceIndex`/`highlightedSentenceIndex` 时才触发，消除整页高频重绘；
   - 课文播放中切换听写单测：模拟 `LessonModel` 音频播放中 `suspend()` → `deactivate()` → 复用 `DictationSessionStore` 构造 `DictationModel` 与 `DictationPlaybackModel.load()`，验证状态干净交接、无阻塞、草稿跨往返保留；
   - `TTSStreamingAudio` 释放单测：验证 `dispose()` 立即阻断后续事件并在异步队列释放，不在主线程同步等待 `worker`。
3. **值类型导航路由（`Tests/RootTabNavigationContainerTests.swift` 或新增单测）**：
   - 验证 `LessonReaderDestination` 压入 `LessonsView` / `HomeView` / `MeView` 路径的压栈、去重、出栈与返回恢复状态完全一致。
4. **主线程挂死看门狗与导出链路（`Tests/MainThreadWatchdogTests.swift`）**：
   - 使用可控时钟与可控心跳投递器，确定性验证：
     - 前台主线程无响应超过阈值 → 写入 1 份挂死日志到临时 `CrashLogStore`，`listReports()` 非空且 `combinedExportURL()` 含时长与脱敏面包屑；
     - 连续超时不重复刷写，恢复心跳后重新武装；
     - 进入后台自动暂停，不误报；
     - 遵守 `maxReports` 轮转上限与敏感词脱敏规则。

### 3. 待后续人工真机验收步骤（合入并由维护者自行出包后）
1. 在新概念第3册 `01 Thirteen Equals One` 播放课文音频期间点击顶栏「听写」，确认立即顺畅进入听写页不卡死，播放单句、返回课文并恢复播放均正常；连续往返多次无冻结。
2. 在「单词 → 闪卡」正面、背面、沉浸模式及「拼写」非聚焦态左右滑动卡片，确认顺手跟随、过阈值流畅切换上一词/下一词、短内容卡片横滑不上下晃动、边界阻尼回弹、点击翻面与音标发音互不干扰。
3. 在「设置 → 诊断日志」确认文案与导出入口正常。
