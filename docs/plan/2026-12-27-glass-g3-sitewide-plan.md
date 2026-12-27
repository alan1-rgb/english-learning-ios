# G3｜全站卡片、搜索栏与设置的玻璃材质统一计划

## 交付边界与进度更新（2026-12-27）

基线 `main@7eaab81`，实施分支 `feat/g3-content-glass`。本归档覆盖 G3 内容表面、设置优先增强和测试更新。G1+ 底栏已单独验收，不能代替 G3 真机结论；聊天表面留给并行的 G2。第 1–3 节记录实施范围，第 4 节是待设备验证的目标，第 5–6 节区分自动检查和未测项。

依据 `docs/design/telegram-design-merge-version-20261225.md:90,96–130,187–198` 和 `docs/plan/2026-12-26-telegram-liquid-glass-g1-strengthen-plan.md:49–69,80–87`。取画布衬分组、组内缩进细线、搜索槽与正文分层；不移植私有滤镜、不把参考色当作项目参数。目标是统一材质来源，不让每张卡成为实时采样器。

**只读红线**：`Features/Chat/**`、聊天气泡/输入区及其测试、`App/RootTabView.swift`、`App/RootTabLayout.swift`、`App/DebugSeed/DebugRouteHostView.swift`、`GlassBackdropSource.swift`、`Tokens.TabBar`、`Tests/GlassTabBarBehaviorTests.swift`、`Tests/RootTab*.swift`。不改底栏外观、采样、几何或安全区，不在 App 根注入全局卡片开关。只读取 G1 现有策略和光学参数，`GlassSurfaceRepresentable`、`GlassSurfaceView` 与 G1 配置接口均不改动。

## 1. 现状与替换清单

路径相对 `Features/`，锚点基于 `7eaab81`。替换背景而非整棵内容树。每批可单独撤回调用点，不回滚 G1、不调整 G2 参数。

| 批次 / 文件 | 迁移与保留项 |
|---|---|
| A `Core/DesignSystem` | `AppCardStyle` 自带 `Spacing.md`，`AppStateView` 标准/紧凑最小高度 230/140，二者同时被聊天或根视图使用，默认实现不改。独立状态用 `inCard: false` 只补背景，原生行不补。`AppInputStyle` 只为搜索显式选择新底。保留 `appPageCanvas(grouped:)` 和导航栏。 |
| C 优先 `Settings/SettingsView.swift:69–84,115–436,518–573,649–695` | 显示、阅读、聊天偏好、语音、账号、诊断和朗读倍速共用 `SettingsGroupCard`。每组一层定向底色和内侧边光，`SettingsDivider` 为物理细线，仍占 1pt；标题和页脚留在外面。账号 pending、忙碌、冲突、错误、成功提示沿用设置组表面，状态色给图标，长说明用正文色；无用户时保留原紧凑状态布局；保留保存、刷新、开关、诊断、退出登录及聊天设置绑定。 |
| C `Settings/SettingsView.swift:705–745` | 时区保留 `List.searchable`、取消与本地过滤。主题行底与选中态跟随面板；不双包系统搜索、不改全局 appearance。选中只改草稿，保存才提交。 |
| C `Me/{MeView,LearningHistoryView,OfflineContentView,MeSharedComponents}.swift` | 概览主卡、待同步/存储卡、导航历史缓存管理组和 `SpeakerEmptyCard` 分别迁移；`SpeakerGroupDivider` 保留文字缩进，分段控件、图标、在线徽标不变。 |
| B `Dictionary/DictionaryView.swift:178–205,233–273` | `DictionaryLookupView.searchBar` 在顶部 `safeAreaInset`，只替换内槽和边框，保留遮挡滚动文字的背板、44pt 热区、`dictionary.query/clear`、清空停播、取消及重试。生词、学习与中心复用此页，不重包放大镜。 |
| B `Home/HomeView.swift:185–201` | `home.dictionary` 仍是 46pt 查词跳转按钮，不弹键盘。 |
| B `Lessons/LessonsView.swift:413–420,550–598` | 课程及课内共用 `CatalogSearchControls`，只给输入区选 `.fixedSearch`，不把标签或筛选条包进材质。保留外标签、自动焦点、取消清空、筛选、底线与收起零占高。 |
| B `Wordbook/WordbookWordsView.swift:301–336` | `DisclosureGroup` 内裸输入换内嵌槽；外行仍为原生底。保留手动提交、展开、加词及重复禁用。 |
| D `Home/HomeCards.swift`、`Hubs/{PracticeEntryGrid,LearningHubView,HubCard}.swift` | 续学卡 19pt 归普通卡，网格、`LearningGroup`、单词中心与兜底归紧凑组。保留蓝色主卡、首页插画，不给组内行加底。 |
| D `Lessons/{LessonCatalogPresentation,LessonsView}.swift` | 续学、课程行、课文列表和搜索结果统一紧凑角色。独立卡轻量，课文组只画外层，保留分页、缩进和进度。 |
| D `Notebook/NotebookView.swift`、`Wordbook/WordbookView.swift`、`Grammar/GrammarView.swift`、`Statistics/StatisticsView.swift` | 提示、汇总及长组保留尺寸、筛选轨道、表格高亮和 `GrammarPointLink(showsCardContainer: false)`。 |
| D `Dictionary/DictionaryWordDetailView.swift`、`Notebook/NotebookWordDetailView.swift` | 词头、释义、词形、更多信息和反馈迁移共享外壳一次，生词详情不再包。紧凑组件不为未使用声明新建入口。 |
| E `Grammar/{GrammarDetailView,GrammarExerciseView,GrammarPointLink}.swift`、`Lessons/{LessonView,LessonSentenceSheets}.swift` | 讲解、练习、独立语法链接、盲听、缺音频与 `LessonQuote` 迁移。引用 15pt 归普通卡。阅读面板遮罩、手柄、定位和分段底不改。 |
| E `SpeakingTasks/`、`Dictation/DictationView.swift`、`Matching/MatchingView.swift` | 任务、历史、句型、听写及反馈只换外壳；配对牌正误、消失、录音、答案框、提交不改。例句随父容器，不加底。 |
| E `Study/{StudyCardChrome,StudyView}.swift`、`Auth/LoginView.swift` | 闪卡/拼写共用 24pt 轻量外壳，保留裁剪、滚动、手势、遮答、评分、拼写反馈。状态独立迁移，登录强制实底，不动用户名/安全输入。 |
| 例外 | 词典、词书、学习的 `listRowBackground(palette.card.color)` 保留复用、滑动与分组，不逐行添加材质。Form、非搜索输入、按钮、进度、Toast、顶栏、播放器、弹层容器不属 G3。 |

## 2. 令牌与渲染路径

新增 `Core/DesignSystem/AppGlassContentSurface.swift`。页面只选角色。已有内距只用背景入口；原 `.speakerCard()` 用带 `Tokens.Spacing.md` 的便捷入口一次。切档只换背景，不接管点击、辅助功能、焦点、布局或动画。

- `appPalette` 以 `appThemeOverride` 优先，保留浅色、OLED、深蓝着墨三套语义底、边框及文字色。不改 `Tokens.Colors.card` 旧双色或全局色板。
- 普通/状态/引用用 `Radius.card` 16；设置、紧凑组与首页搜索用 `CompactList.cardRadius` 14；编辑搜索用 `Radius.button` 12；个人概览和学习外壳用 `Radius.floating` 24。统一 `Radius.cornerStyle`，半径不超过短边一半。组内线用 `AppHairline`，原布局占位与实际线宽分开。
- `GlassSurfacePolicy.defaultTintAlpha`、`resolve`、`runtimeSupportsLiquidGlass` 为唯一着墨和三档来源。G1 `GlassOptics.rimCore/rimDepth` 与 `Sample.rimColor` 提供方向光和强对比。沿连续圆角路径用矢量内描边与方向渐变，不套用胶囊法线或整卡位图。内容无自绘悬浮阴影。浅色设置组由白卡向 `cardSubtle` 过渡；OLED、深蓝由 `elevatedSurface` 经着墨卡色过渡到 `card`。长组和单行组都只绘制一次外壳。
- 先判无障碍：关闭模糊、降低透明度或着墨达到 0.95 → `.opaqueFallback`，卡用 `card`、搜索用 `inputSurface`，1pt 内框，增强对比优先 `separator`。减少动态不等于降低透明度。
- 固定唯一的词典/目录搜索槽和有界的我的概览允许完整档。iOS 16–25 或旧编译器直接使用 SwiftUI 单层 `.regularMaterial` + 着墨和静态边光；iOS 26 原生 `.glassEffect` 需 `#if compiler(>=6.2)` 与 `if #available(iOS 26.0, *)`，不叠第二层材质、交互或自绘光。保持 iOS 16 下限。
- 重复设置组、滚动卡、长组、网格、嵌入搜索、状态和手势卡只做静态合成与同源矢量边光。宽超过 768pt、高超过 360pt、面积超过 160,000pt²、尺寸为空、低电量、热状态 serious/critical 时完整档退轻量；按环境或通知更新，不轮询。成本限制不是新 `GlassRenderMode`。
- G3 自绘采样始终为零：`GlassBackdropSource` 只有一个弱 `surface`，因此内容不创建采样桥、不读取源、不启动位移，即使 Release 或 `-G1Sample` 也不例外。与向底栏桥传入 `sampling: false`、`source: nil` 相比，直接使用 SwiftUI 材质还能避免无用的 UIKit 观察者。

## 3. 顺序和样板

A0 基线与隔离契约 → A1 向后兼容的内容入口 → C 设置优先及我的 → B 四处搜索 → D 首页、中心、课程、长组和词详情 → E 练习、手势与登录例外。真机用设置组、固定搜索和概览做样板。记录 iPhone 13 / iOS 18 小版本、构建 SHA、档位、黑白截图、纹理滚动录屏与肉眼结论。区分纯底静止轮廓与纹理经过时的动态折射。若 G1 修改着墨、边光、对比或兼容降级，先同步唯一来源，重验样板，不另调页面 alpha。设备未测不冻结视觉金图。

## 4. 验收与性能预算

- 首验 iPhone 13 / iOS 18，另测 iOS 16 和 26。覆盖跟随系统、三主题、切换重进、sheet、输入中切辅助选项、320/375/390/430pt、@2x/@3x、横竖屏、常规和 `.accessibility3`、VoiceOver。检查长时区、标题页脚、焦点序、清空取消 ≥44pt、设置行 ≥52pt、图标 29pt、图文缩进 49pt；底栏、键盘、首屏和页尾不变。
- 独立宿主铺 `#000000`、`#FFFFFF`，先空壳再正文，搜索/组卡/普通卡同帧开关边光。四边四角按 1pt 分区测最终合成，黑底有暗面和迎光边，白底外暗内亮不双线，着墨不漂灰。OLED 关原彩、夜览、自动亮度，20%/50% 亮度静止 3s，正常距离两名观察者均能在 2s 内辨认轮廓。滚动网格验可读性、无闪回串页。
- sRGB Y′ 八区分别记录边对底中位/P10、边光贡献、覆盖率。自绘边连续缺口 ≤2pt，距边 ≥12pt 的中心开关差 ≤2 码值。原生和实底另验系统轮廓或实线。`composited(over:)`、`contrastRatio(over:)` 和截图双查，正文、必要说明、搜索提示 ≥4.5:1，必要控件轮廓/图标 ≥3:1；既有浅色语义例外用正文配图标或实底，不放宽测试。
- 同机同数据同 G1 开关比较 Release 等效构建。课程分页、词典输入滚动、设置/离线长组、闪卡各 3×60s 滚动和 60s 静止。Instruments 用 Core Animation、Time Profiler、Allocations、Energy Log 记录 P95、掉帧、主线程、峰值及退出后内存和热状态。每页完整材质 ≤1，重复行 0；G3 自建 `CADisplayLink`、截图、CI 渲染、滚动观察者均为 0。掉帧率增量 ≤1 个百分点，无持续内存增长、热升级、掉焦或 G1 停采换成绩。超标先降轻量，再退实底。

## 5. 测试更新与执行纪律

1. `GlassContentSurfaceTests` 覆盖角色、半径、阈值、三主题、原生可用性、降级、长组、重复配置和采样隔离。按布局/绘制完成信号验证，不靠固定睡眠。`AppStateViewTests` 扩展设置、账号状态和大字号；`ThemeTokensContrastTests` 验合成；`UILayoutAndContrastRegressionTests` 对比目录输入新旧背景几何，沿用既有查词和首屏回归。清空、焦点、降级切换与末行位置留给设备验收。保留既有断言及 `Scripts/validate_scaffold.py` 色值检查。
2. 原样回归 `GlassTabBarBehaviorTests`、`RootTabLayoutTests`、`RootTabNavigationContainerTests`、聊天、`LessonCatalogLayoutTests`、`HomeRoutingTests`、`DictionarySearchTests`、`LessonCatalogSearchTests`、`WordbookWordsModelTests`、`AppDisplayPreferencesTests`、`SettingsModelTests`、`StudyPageLayoutTests`、`StudyGestureTests`。
3. `--debug-seed --debug-route <route>` 走 `home`、`dictionary`、`lessons`、`me`、`settings`、`study-flashcard`，验输入清空重试、详情返回、目录筛选取消、词书查找添加、主题倍速、时区无结果/选择/取消/保存/冲突刷新、滚动切词；另验正常根导航与底栏共存。
4. `git diff --check`、`python3 -I Scripts/validate_scaffold.py .`；macOS 用 `xcodegen generate --spec project.yml`、`EnglishLearning` scheme 和可用 simulator。`Core/` 变更由 `.github/workflows/ios-tests.yml` 走全量 `EnglishLearningTests`。只消费一次汇总，不轮询、不循环解析 `.xcresult`、不自动重跑，不触发 IPA 工作流。环境缺失如实记未测。

## 6. 实施归档与交接

- 已接入：设置主页面和倍速面板复用 `SettingsGroupCard`；时区面板保留系统搜索与草稿。课程、首页和词典、我的、词书/生词、语法、统计、学习及练习页面按上表选角色。`glassContentBackground` 仅绘制背景；`glassCard` 补一次旧卡片内距；`glassStateCard` 在保留动作和尺寸的前提下移除旧底。不要把后两个入口叠用。
- 隔离：原生列表行、分段轨道、局部反馈、插画、聊天、底栏和根导航不迁移。登录卡强制实底。回退单个页面时还原该页的原背景即可，不需要改变底栏采样或全局主题。
- 自动检查：`GlassContentSurfaceTests`、`AppStateViewTests`、`ThemeTokensContrastTests`、`UILayoutAndContrastRegressionTests` 由 `project.yml` 的 `Tests/` 目录收录，不新增等待时长、重跑或跳过逻辑。评审时以 PR 对应 SHA 的一次性 CI 汇总为准，不把测试选择计划当作 XCTest 运行结果。
- 待验收：本地为 Linux，无 Xcode、iOS SDK 和模拟器。第 4 节真机、系统材质实时合成、VoiceOver、动态切换和 Instruments 数据均未取得，不能据静态颜色计算宣称通过。未触发 IPA 构建。
