# 课文详情页：紧凑双语正文与单行五键播放器

## Context（背景与目标）

基线：`english-learning-ios` 的 `origin/main@481a6b9`。当前检出 `feat/tabbar-lower-compact`，已核对其文件树与该提交一致，不以本地旧 `main` 为准。整排模式按钮、重复的课次信息、句尾星标占位和两排播放控件挤压正文，当前每屏约 5 句；循环文案变化还会挤动旁边的控件。

沿用已定版的每日英语听力同步对照排版、Podcast App UI Kit 布局和 AI Music 循环按钮，不重复调研。目标是默认双语一屏约 8–9 句，完整显示长句，播放和查词不退化。入口严格限定如下：

- 顶栏：**返回｜标题＋课次副行｜A文｜＋｜···**，下沿保留细进度条。
- `＋`：当前句练习，**例句｜听写｜跟读｜详解**。
- `···`：**标记完成／已完成、盲听开关、上一课、下一课**，顺序固定。
- 播放器：细进度条与时间，下方仅 **倍速｜上一句｜大圆播放/暂停｜下一句｜循环**。

**本次交付边界**：只写计划，不改源码、不执行测试、不触发 IPA CI。解除只读限制后，第一步检查目标是否已存在，将本计划原文复制到 `docs/plan/2026-12-26-lesson-detail-compact-player-plan.md` 并核对一致性；归档不代表授权实施。以下为后续实施步骤，文件名未带目录时均在 `Features/Lessons/` 下。

## 1. 逐句排版与交互

- `LessonSentenceList.swift`：`LazyVStack` 句间距由 5 改为 0，每句仅上下各 8pt，沿用正文外层水平留白，不加分隔线。删除 `LessonSentencePracticeButton`、附着的长按菜单、星标 44pt 占位及旧高亮色块、侧线与其缩进。保留透明留白点击层，不给父行追加会抢走点词的手势。以 `currentSentenceIndex` 传入当前态，两段文字同步变蓝、加粗，句行零图标。
- `LessonSentenceText.swift`：复用 `LessonInteractiveText`、`UITextView` 和 `sizeThatFits`。默认原文 **16pt × 1.42 = 22.72pt**，译文 **14pt × 1.38 = 19.32pt、#7A8699**。以段落样式设置目标行高，仅两段都有内容时设置 3pt 段后距；不把倍率再乘到字体自然行高上。两段均不限行、自动换行，不截断、不跑马灯。去掉详情页旧舒适倍率与额外间距，不修改账号设置值；保留 Dynamic Type、大字号和字体回退，不重复缩放。`LessonSentencePresentation` 继续处理单语和缺译文。
- 保持原文 UTF-16 偏移、点词查义、长按扩选、点标点/译文/空白调用 `model.selectSentence`、查词开启时首次点击只收卡。保留 `LessonLookupAnchorKey`、`LessonCurrentHeightKey`、原始索引 `.id(index)` 与 `LessonView.swift` 的 `center`：正常句居中、超高句靠顶，查词和盲听不抢滚动，切语言、换句和恢复播放后继续跟随。仅内容或样式真正改变才重装富文本，不用播放时钟驱动整页刷新。

## 2. 顶栏与当前句练习

- `LessonHeaderView.swift`、`LessonView.swift`：把 `visibleLesson` 中基于 `navigation.lessons` 的真实课次和 `courseTitle` 移入标题副行，缺值不猜课次；移除正文重复信息、`点词查义 · ✦ 练习` 提示及整排 chips。长标题让文字区自然增高，操作区固定、触控范围至少 44pt。顶栏下沿细条表达当前句在全课中的进度，复用盲听的句序计算并处理空课，不增加交互。
- `A文` 直接循环 `TTSReadingPreferences.lessonLanguage`：`.bilingual → .english → .translation → .bilingual`（双语 → 原文 → 译文 → 双语），不弹选择菜单，不另存语言值。VoiceOver 读出当前模式。盲听时切语言不自动揭示正文。
- `＋` 在点击时取有效的 `model.currentSentenceIndex`，调用 `panels.practice(index, model:)`，无有效句时禁用。复用 `LessonReaderPanels.swift` 的互斥面板和 `LessonPanelFrame`、`LessonSentenceSheets.swift` 的 `LessonPracticeContent`、`LessonSentenceActionTabs.swift` 的四个标签，默认例句。保持练习暂停、听写明确确认后按原索引进入、跟读草稿和关闭清理、查词卡进入详解的原有行为；不另建 sheet 或导航栈。

## 3. 四项菜单与完成撤销

- `LessonHeaderView.swift`、`LessonView.swift`、`LessonReaderPanels.swift`：用锚定 `···` 的四项菜单替代阅读偏好抽屉，保证可控的首项顺序、绿色实心勾和时间副文案。删掉详情页 `.options`、`.sentences` 分支及无用回调，保留播放器专用 `.speed`。不放入显示翻译、舒适排版、循环模式、朗读倍速、更多设置，不另设替代入口。
- 首项未完成显示「标记完成」；已完成显示绿色实心勾、**已完成**及完成时间，点整项取消。点击先收菜单；手动标记成功后在顶部覆盖显示 **「✓ 已标记完成 · 撤销」** 约 3 秒，`撤销` 为可点按钮，与菜单取消共用同一操作。不挤动正文、不跳页、不调用 `suspend`、`deactivate`、重载或 seek。与现有不可点击的循环提示分开计时；撤销、切课、版本变化或离页时清理，旧请求不得在新页弹提示。自动播完不弹手动胶囊。
- 盲听复用 `blindBinding`，保留专项入口临时覆盖与普通入口账号偏好的区别。上下课用 `LessonNavigationModel.previous/next`，目录未就绪或无相邻课时原位禁用。校验目标后沿用 `model.deactivate()` 再 `navigation.select(id)`，只在真正切课时停旧音、补存进度；不加左右滑切课。

### 完成状态的持久化边界

- `LessonModel.swift`、`LessonProgressSaver.swift`：将仅支持 `true` 的 `markCompleted()` / `flushCompletion()` 扩展为按目标布尔值保存。标记传 `true`，撤销和取消传 `false`，始终带**操作当下**的句号和播放位置，不恢复旧快照。沿用同课串行队列，按内容版本和目标值确认，不追赶持续播放的每个 tick。保存中防重入，失败沿用错误与重试机制、重试同一目标，不误报成功；保留 409 停写保护。末尾自动完成按实际到达终点触发，避免取消后同一终点的迟到回调立刻改回已完成。
- `LessonModels.swift`、`LessonsService.swift`：基线 `LessonProgress` 只有 `contentVersion / sentenceIndex / positionMs / completed`，PUT 忽略响应体。保持四字段写入；实施前核对服务端是否支持 `completed=false` 持久化及读取真实完成时间。优先使用服务端确切的完成时间；本机确认的完成事件按账号、课文、正文版本记录时间，后续位置更新不覆盖，取消成功清除。历史或跨设备记录无可靠时间时明确显示「完成时间未知」，不得用课文 `updatedAt`、最后播放时间或打开时间冒充。若服务端不支持取消或历史时间回填，列为接口缺口，不以本地假成功判定验收通过。

## 4. 单行五键播放器

- `LessonTransportControls.swift`：移除 `topRow`、选句按钮和列表、上一课/下一课按钮及对应 `LessonPlayerAction`，不重复显示标题。保留进度区，下面只有一排五键。复用中央 54pt 实心圆、相邻句步进及 `togglePlayback`；两侧按可用宽度对称分配固定槽位，图标、加载态和倍速文字不参与列宽计算。禁用仍占位，安全区仅由页面补一次。
- 左侧倍速打开原 `.speed` 面板，保留 0.75/1/1.25/1.5/2× 及账号偏好同步。右侧循环复用 `cycleLoopMode` 与 `LessonLoopMode.systemImage`，依次关闭 → 单句 → 整篇 → 关闭，以固定尺寸图标和选中色区分，移除会撑宽的动态文字，保留无障碍状态和现有反馈。循环和倍速均不挪动其他按钮。
- **基线差异**：现有 `sentenceSlider` 是按句滑条，没有可见的时间标签。保留细轨和原有拖动语义：`LessonSentenceSliderDraft` 拖动只改草稿，松手提交一次，VoiceOver 单步调整不变，删除的是「选句」入口而非滑条。时间在进度区两端以等宽数字显示，直接观察 `LessonAudioPlayer.positionMs/durationMs`，用 `LessonTimeline.timeText` 格式化；未知时长占位，不把句索引当毫秒，不引入第二根播放器滑条或新定时器。保留无媒体 TTS、无时间轴、空课、单句和加载时的原有分流与保护。

## 5. 验证与通过条件（实施阶段）

1. **正文实测**：在 `Tests/LessonSentencePresentationTests.swift`、`LessonSentenceSheetsTests.swift` 与查词相关测试中替换星标断言，验证两段行高、颜色、字重、段距、单语缺译和命中分流。默认字号、390×844pt 竖屏、双语、固定长短混合样本，从首句统计顶栏和播放器之间完整可见的句块，目标 8–9 句。原译各一行的理论高度约 61pt；长句和辅助字号以完整换行为先，不硬限高度凑数。连续播放、点句、点词收卡、超高句和切语言均检查滚动位置。
2. **入口与布局**：更新 `Tests/LessonHeaderTabsTests.swift`、`LessonCompactPlayerTests.swift`，删除旧 chips、星标、选句面板与跨课键的正向断言，改验顶栏顺序、语言三态、当前句四 tab、菜单恰好四项与首尾边界。沿用 `lessonPlayerMeasured` 在 304/359/414pt、浅深色下对比五键中心和宽度；循环三态、全倍速、加载/就绪、时间跨位时同宽度各键漂移不超过 1pt。验证拖动只提交一次、播停、单句与整篇循环。
3. **保存与连续播放**：在 `Tests/LessonProgressTests.swift`、`LessonPlayerIntegrationTests.swift` 中用现有网络夹具覆盖完成 → 撤销、超时后菜单取消、重进恢复、时间不随 tick 改写、在途旧写、失败重试、409、终点重复回调和切课隔离。验证菜单立即关闭，成功提示约 3 秒且可点，当前句/位置不回跳，原音频和 TTS 均不因完成操作中断。模拟器手验从普通和盲听入口进入、打开练习并返回、菜单切课、窄屏长标题与 VoiceOver。
4. **执行纪律**：仅在具备 Xcode 的 macOS 环境按 `project.yml` 生成工程，使用 `EnglishLearning` scheme、Debug 和本地 iOS Simulator 一次运行相关 XCTest，连同手验结果一次性汇总。长日志重定向，只回计数；对比脚本至多两轮，无结论报原始计数并停，不循环解析 TAP、不轮询。Linux 不冒称已通过 iOS 测试；不触发 IPA CI、不打包、不推送。
