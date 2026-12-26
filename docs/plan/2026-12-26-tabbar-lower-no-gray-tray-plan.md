# Telegram 底栏与闪卡布局对齐计划

## Context

基于 `origin/main` / `a5012f3` 的代码和 Telegram iOS 真机截图对比，当前主底栏视觉位置偏高，玻璃胶囊外出现更大范围灰色托盘；选中项则是几乎铺满底栏高度的实色大椭圆。闪卡非沉浸正面卡片位置偏低，沉浸模式没有同样问题。本批次将对齐 Telegram 的底栏位置、外缘、选中态及非沉浸卡片顶部，同时保住内容可见区、深浅主题边界、无障碍回退和既有交互。

基线代码与新增计划分开记录；本文件随实施分支提交。以下点位/颜色是拟定的实现初值，需用同机同截图尺寸的 Telegram 参照做像素校准，不能把设计稿比例当作真机测量结果。课文逐句阅读另按第 8 节借鉴阅读产品并等待方案评估，不沿用 Telegram 设置页截图。

## 推荐实施

### 1. 查明并收敛底栏外部灰区

先在 `App/RootTabView.swift`、`App/RootTabLayout.swift`、`Core/DesignSystem/AppScrollEdgeEffect.swift`、`Core/DesignSystem/AppGlassSurface.swift` 与 `Core/DesignSystem/GlassSurfaceView.swift` 按系统版本、主题、透明度设置逐层核验最终绘制范围。当前代码显示：`RootTabBarDock` 的 `.background` 挂载全宽 `BottomEdgeEffectBackdrop`；iOS 16–25 的背景包含全宽磨砂与背景色渐隐，并向上延伸 `20pt`；iOS 26+ 也铺设全宽主题渐变；减弱透明度时背景不透明并延至 Home 指示条。玻璃兼容档本身另有受胶囊 bounds 限定的阴影（12pt 半径、y=4pt）。`RootTabSafeAreaInsetBridge` 对 UIKit 写入实测栏高，纯 SwiftUI 才使用 `.safeAreaInset`；这个 inset 是内容避让量，不是视觉托盘，需用单独实验排除它导致容器上移或背景继承的可能。

在真机截图上把「胶囊、影子、底栏背景/EdgeEffect、Home 指示条安全区背景、页面背景」逐层关掉/画边界标记，记录各层 frame 和像素边界。按结果采用以下收敛路径：全宽 EdgeEffect 若是可见托盘来源，就将其可见绘制收进底栏窄范围，或减小到不形成第二个容器的渐隐；需要防文字穿透时，仅在胶囊背后保留短渐变，并确保其边界不超过胶囊投影可见范围。shadow 只在确认扩散构成托盘时，才调至紧贴轮廓的弱阴影；不要将用于内容避让的 `additionalSafeAreaInsets` 当作绘制层调整。

### 2. 将底栏整体下移并同步内容避让

当前令牌在 `Core/DesignSystem/Tokens.swift`：胶囊 `62pt`、Dock 顶距 `3pt`、底距 `0pt`、总占高 `65pt`。`RootTabLayout` 测量 Dock 高度后把完整高度用于 UIKit `additionalSafeAreaInsets.bottom` 或 SwiftUI `.safeAreaInset`，测试也要求 Dock 底边贴住系统安全区上沿。保持 Home 指示条的系统安全区边界不变，通过增加 Dock 的安全区内底距来下移胶囊，同时把新增距离包含在 Dock 实测总高与内容 inset 中，确保列表滚动末项、页面页脚和浮层不被遮挡。首轮取安全区内额外下移 `8pt`（底距由 `0pt` 调为 `8pt`）；若和 Telegram 的同机截图仍不符，再以 `4pt` 为步长量测，最终数值及测试容差写入规格。不能只对 bar 做视觉 `.offset`，否则会产生内容重叠或底部空白账不平。

需要先在有 Home 指示条真机及标准测试窗口确认 `.safeAreaInset` / UIKit 容器对 Dock 外层 spacing 的测量行为；若外层 spacing 未计入 `measuredBarHeight`，应显式令测量高度覆盖该底距。保持隐藏底栏、键盘弹出、阅读/听写隐藏和大字号增高时 inset 同步归零/恢复。

### 3. 把选中态改成紧凑浅色胶囊

在 `App/RootTabView.swift` 的 `CapsuleTabBar` 与 `TabSelectionShape` 上，将选中背景从覆盖整项高度改成包住图标和文字的紧凑胶囊。首轮几何：内层图标+文字仍按现有 `21pt` 图标、`2pt` 间距和约 `12pt` 标签排版；胶囊左右各 `8pt`、上下各 `3pt`，按实际内容高度计算，常规字号目标高度约 `41pt`，圆角为高度一半；放在当前至少 `54pt` 的点击区域中央，保证上下约 `6pt` 呼吸边。字号增长时让高度和外框一同适配，仍留出可见呼吸边；点击热区、五等分按钮锚点和 44pt 最小触控要求不变。

填充色采用独立的选中胶囊令牌，首轮 `palette.textPrimary` 同色系低透明度着色：浅色主题浅灰蓝、填充 alpha `0.10`；深色主题深灰、填充 alpha `0.22`。通过明确的明/暗色令牌校准为目标截图的 sRGB 值，最终记录色值和 opacity；提高对比度/降低透明度模式走明确可读回退。选中图标和文字保持高对比主色（浅色主题使用深色文字/图标、深色主题使用白色/近白色）；未选中继续使用次级不透明度，不绘制背景胶囊。

背景宽度由真实按钮锚点、8pt 水平内距和文字内容共同计算，不能再直接填满整个 Tab 项宽。`TabSelectionShape` 沿用 `Animatable` 插值及边界裁切，形状从旧内容尺寸滑向新内容尺寸；位移、宽高都逐帧 clamp 在内层玻璃胶囊内，RTL 取真实锚点，快速反向/中断/过冲/重选和 reduce motion 均覆盖。若非等宽标签需要宽度动画，测试实际内容宽而不是恢复成等宽整项背景。

### 4. 上移闪卡非沉浸正面卡片

`StudyView` 的主容器目前用同一 `NavigationStack`、同一顶部安全区与 `RootTabLayout` 底部避让；`RootTabLayout` 写入的 `additionalSafeAreaInsets.bottom` 对沉浸和非沉浸一致。非沉浸正面在 `StudyView.cardContent(size:)` 被限制到最多 `450pt`，再由 `GeometryReader` 内的默认居中 `ZStack` 垂直居中；沉浸模式使 `model.showsAnswer` 为真，前面卡片高度上限分支不再命中。因此现象优先归因于卡片限高后的居中，而不是非沉浸额外顶部 inset。

先通过现有 `study.*` 测量点记录标准机下 `study.header`、`study.modes`、progress/status、卡片、Dock 的 frame，并在沉浸切换前后记录 `window.safeAreaInsets`、宿主 `additionalSafeAreaInsets` 及顶部导航容器 frame，确认两路径系统 inset 相同。随后只对非沉浸正面卡片采用上方对齐/受控顶部间距，移除多余的居中空白；首轮相对当前中心位置上移 `24pt`，通过 393×852 与 375×667 实机/夹具检查是否撞到状态/模式/进度行，再以 `4pt` 步长量测。沉浸、背面展开、拼写、评分区、卡内长释义滚动区不改变。继续复用卡片已有横向 `simultaneousGesture` 与翻面点击处理；不得用整页 offset 让顶部控件或底部安全区一起移动。

### 5. 设置与其他列表页采用紧凑共享令牌

本地基线先从共用组件而不是逐页数字得出：`Features/Me/MeSharedComponents.swift` 的 `SpeakerGroupRow` 左右内距为 `Tokens.Spacing.md = 16pt`、行最小高度 `60pt`、图标块 `40×40pt`、图标到文字间距 `Tokens.Spacing.sm = 12pt`，卡片圆角 `Tokens.Radius.card = 16pt`；分组标题与卡片间距目前 `Tokens.Spacing.xs = 8pt`。当前视觉规则是统一蓝色图标与浅蓝底，不是 Telegram 截图中的逐组彩色图标块。

新增共享 `Tokens.CompactList` 列表令牌组作为共享基准，首轮设为：卡片水平外边距 `12pt`（当前相关容器常用 `16pt`，缩进 `4pt`）；行内水平 padding `12pt`；标准行最小高度 `52pt`（从 `60pt` 减 `8pt`，副标题/大字号时由内容撑高）；彩色图标容器 `29×29pt`（范围目标 `28–30pt`，从 `40pt` 缩 `11pt`）；图标至文字 `8pt`（从 `12pt` 缩 `4pt`）；分组间距 `12pt`（先对实际 Me 分组父容器量测，若现为 `16pt` 即缩 `4pt`；标题到卡片的 `8pt` 暂保留）；卡片圆角 `14pt`（从 `16pt` 缩 `2pt`）。实现前用真机截图和 XCTest 测量点确认每个容器实际基线，若页面已有 `14pt`/`12pt` 自定义值则记录为对应组件实际差额，令牌只统一目标，不声称所有页面原值相同。

共享组件复用范围按调用点核查后分批接入：`MeView` 的学习记录、内容管理、系统分组；设置页中相同的分组行/开关行（保持控件可点高度和大字号可增高）；`OfflineContentView` 与 `LearningHistoryView` 的列表分组；`HubCard` 和实践入口网格中结构一致的卡片行。只改共享行/卡片/分组的令牌消费和确有共性的一层 page gutter，不改学习闪卡、聊天气泡、全屏表单、播放器或 44pt 以上操作热区。建立调用页清单和逐页截图矩阵，避免令牌横向影响未纳入参考的交互页面。浅/深主题分别检查卡片边界，彩色图标使用主题安全的命名颜色，不将截图采样颜色硬编码成页面私有值。


### 5A. 同一紧凑令牌应用到课程目录与聊天历史列表

在开始改动前按基线源码读到的几何记录真实值（单位 pt）：课程目录和全局搜索容器左右各 `16`；课程卡片内边距 `12`、圆角 `16`、卡间距 `14`；课文行左右内边距 `14`、上下内边距 `10`、最小行高 `60`、状态图标 `40×40`、图文间距 `12`。标题在 16pt 外边距内又多缩进 2pt，实际左边缘为 `18`；课程卡与课文组从 `16` 开始。课程详情描述也在 16pt 外边距内多缩进 2pt。目标将两类列表容器、标题与行组左边缘统一为 `12`，课程卡/课文分组圆角用 `14`，课程卡间距用 `12`；行内 padding 统一为 `12`。课程行封面及课文状态图标、行高保留各自实际结构（课程封面 `77×75`；课文状态图标 `40×40`、最小行高 `60`），不套设置行 `29pt` 图标或 `52pt` 高度。课文组内分隔线仍按图标真实宽度与图文间距缩进。全局搜索结果同步使用这些列表间距。

对话 Tab 的原生 `.insetGrouped` List 基线是系统默认行 inset 与卡片圆角；对话行内容最小高 `44`，上下各 padding `4`，由内容本身推导约 `52`pt；图标 `40×40`、图文距 `12`；最近对话标题显式 `leading: 2`。目标显式把每个对话行设为左右外边距 `12`、行内水平 padding `12`，保持 `44pt` 内容最小高与 `40pt` 图标，行内上下各 `8pt`（实际常规高度 `60pt`）；每行绘制 `14pt` 圆角卡片，上下各 `6pt` List inset 合成 `12pt` 行间隔。只调整列表行容器，不能传播到会话详情或聊天气泡；原生 `NavigationLink`、左滑删除与下拉刷新保持不变。

### 6. 已确认图标映射与最低系统可用性

本地 `App/AppTab.swift` 明确使用 iOS 16 可用的系统符号；底栏以 `Image(systemName:)` 绘制。设置入口和“我的”列表数据在 `App/AppNavigation.swift` 保存符号名，行组件 `Features/Me/MeSharedComponents.swift` 同样通过 `Image(systemName:)` 绘制；它们当前是 SF Symbols 字符串资源，不是 app bundle 自绘图片或第三方图片集。系统符号名称由 Apple SF Symbols 4 目录核对（iOS 16 世代）；本批只使用 `Image(systemName:)`，并加入实际名称回归测试。设置入口确定改为 `gearshape.fill`。

本批使用用户确认的映射。Apple 官方 [SF Symbols](https://developer.apple.com/sf-symbols/) 与 [SF Symbols 4 WWDC22](https://developer.apple.com/videos/play/wwdc2022/10157/) 是符号库与 iOS 16 世代的公开依据；逐名对照 [SFSafeSymbols 的版本索引](https://github.com/SFSafeSymbols/SFSafeSymbols#supported-versions) 与 [SF Symbols 1.0 定义](https://github.com/SFSafeSymbols/SFSafeSymbols/blob/stable/Sources/SFSafeSymbols/Symbols/SFSymbol%2B1.0.swift)：`house.fill`、`rectangle.stack.fill`、`bubble.left.and.bubble.right.fill`、`book.fill`、`person.crop.circle.fill` 均已在 SF Symbols 1.0 出现（iOS 13.0 起）；`gearshape.fill` 在 SF Symbols 2.0 定义（iOS 14.0 起）。这些最早版本都早于工程最低部署版本 iOS 16，逐名检查未见不可用项。这里不下载、抽取、描摹或复制 Telegram 图标资产。

以下是已确认映射；生产符号由当前选择状态驱动，未选中保留轮廓、选中使用 fill：

| 入口 | 目前 SF Symbol | 已确认 SF Symbol | 评审关注 |
| --- | --- | --- | --- |
| 首页 | `house` | `house.fill`（选中）/ `house`（未选中） | 已确认；语义和 iOS 16 可用性符合 |
| 单词 | `rectangle.on.rectangle` | `rectangle.stack.fill`（选中）/ `rectangle.stack`（未选中） | 已确认用叠放卡片语义，替换原符号；两者列入最低版本检查 |
| 聊天 | `bubble.left.and.bubble.right` | 同名 `.fill`（选中）/ 原符号（未选中） | 已确认；保留双气泡语义 |
| 课文 | `book` | `book.fill`（选中）/ `book`（未选中） | 已确认；与现行书本轮廓一致 |
| 我的 | `person.crop.circle` | `person.crop.circle.fill`（选中）/ `person.crop.circle`（未选中） | 已确认；保留圆形头像语义 |
| 偏好设置 | `gearshape` | `gearshape.fill` | 已确认；配色继续由紧凑列表图标容器承担 |
| 学习历史/统计/词书 | `clock.arrow.circlepath` / `chart.bar.xaxis` / `books.vertical` | 现有符号对应的 fill 变体（只选有明确定义者） | 小尺寸识别、符号实际支持版本 |

继续使用 SF Symbols，不引入自绘图集；把表中的已确认映射接入生产底栏与设置入口，并核实部署目标 iOS 16 下的具体符号可用性。

## 计划修改文件

- `Core/DesignSystem/Tokens.swift`：底栏新增底部安全区内距、选中胶囊内距/紧凑高度规则/主题填充颜色和透明度真值；新增紧凑列表 gutter、行高、图标尺寸/间距、分组间隔和卡片圆角令牌。
- `App/RootTabView.swift`：Dock 测量和选中胶囊实际大小、对齐与动画限位。
- `App/RootTabLayout.swift`：只有在验证发现实测 Dock 高度未涵盖新增安全区内距时，修正内容避让测量传递；保留 UIKit 与 SwiftUI 两种路径互斥。
- `Core/DesignSystem/AppScrollEdgeEffect.swift`：将验证为灰托盘来源的全宽背景/羽化约束到胶囊邻近范围，同时保留滚动内容可读性与无障碍不透明回退。
- `Features/Study/StudyView.swift`：非沉浸正面卡片上方对齐及尺寸自适应，保留其它卡面路径。
- `Features/Me/MeSharedComponents.swift`、`Features/Me/MeView.swift`、`Features/Me/OfflineContentView.swift`、`Features/Me/LearningHistoryView.swift`、`Features/Hubs/HubCard.swift`、`Features/Hubs/PracticeEntryGrid.swift`：按结构复用共享 `Tokens.CompactList`；课程和聊天行按实际结构适配行高，不直接套用设置行高/图标大小。
- `App/AppTab.swift`、`App/AppNavigation.swift`：接入已确认的 Tab outline/fill 映射与设置入口填充符号。
- `Features/Lessons/LessonsView.swift`、`Features/Lessons/LessonCatalogPresentation.swift`、`Features/Chat/ChatView.swift`：课程/课文列表 gutter、圆角、行间距与聊天历史行容器。
- `Tests/RootTabLayoutTests.swift`、`Tests/GlassTabBarBehaviorTests.swift`：底栏安全区内下移、页脚避让、选中胶囊几何/主题颜色/逐帧边界与降级几何。
- `Tests/StudyPageLayoutTests.swift` 与 `Tests/UILayoutAndContrastRegressionTests.swift`：补充非沉浸/沉浸卡片顶部位置和安全区一致性；同步原有 65pt、紧贴 safe bottom 的断言到新底距总占高语义。
- `Tests/LessonCatalogLayoutTests.swift`、`Tests/ChatCompactLayoutTests.swift`：测量分组标题与课程/课文列表的同一 12pt 左对齐线、课程封面及课文图标原尺寸、聊天对话实际行高和共享列表间距。
- 设置/共享列表测试覆盖令牌消费、Dynamic Type、长副标题和点击热区。

## 验证计划

1. 单测分别验证 UIKit 桥接和纯 SwiftUI safeAreaInset：底栏下移量与安全区 inset 同步、键盘/隐藏栏清零、滚动末项与页脚可见、大字号高度扩展无重叠。
2. 玻璃底栏测试覆盖亮/暗纯底、系统原生/兼容材质/不透明回退；测量底栏胶囊 frame 与其外部像素，断言无全宽灰托盘。测试浅灰蓝与深灰 fill 色值及 opacity、选中前景对比和未选中透明背景。
3. 动画像素几何测试覆盖屏宽 320–600pt、显示比例 2x/3x、常规/大字号、LTR/RTL、正向/反向、过冲和中断，确认选中胶囊完整位于内层玻璃边界内且垂直留白为正；保留现有动画、边光和滚动采样用例。
4. 闪卡布局测试比较同一窗口非沉浸正面与沉浸/翻面：断言非沉浸卡片顶部达到新位置且不触碰 header/mode/progress，沉浸安全区与交互未变；保留小屏可见性、手势切词、点击翻面和释义内滚动断言。
5. 设置、课程目录/课文列表与聊天历史的布局用例核对旧值到新令牌的基线差额（左右外边距、行高、图标尺寸、图文间隔、分组间隔、圆角），在 Me、设置子页、离线内容、学习历史、Hub 代表页逐个核对实际调用；检查 iPhone 窄屏、深浅主题、大字号、副标题换行和至少 44pt 可操作热区。
6. 按约束使用盒子 Playwright MCP 有头浏览器和持久 profile `~/.config/playwright-mcp-profile` 查阅 Telegram 官方公开源码与 Apple SF Symbols 官方资料，存引用 URL/文件路径和符号支持版本。只用确认后的系统 SF Symbols 映射，不复制 Telegram 图标资源。
7. 在黑/白主题真机与 iOS 16–25 / iOS 26+ 渲染路径对照 Telegram 截图，量测胶囊底边到 Home 指示条、选中胶囊边缘到 Dock 边缘、闪卡顶边到顶栏/状态栏的距离；设置及代表页面量测左右外边距、行高、图标 tile、图文间隔、分组间隔和卡片角半径；加入课程目录/课文列表、聊天历史列表、阅读详情逐句页的浅深主题截图检查。最后按测量校准初值并记录验收尺寸。

## 8. 课文详情逐句阅读紧凑化调研（仅方案，评估通过后再实施）

此节不用 Telegram 设置页截图推断阅读排版。已用有头浏览器查阅公开 Figma Community 和同类阅读产品：

| 来源 | 公开预览与可复核尺寸 | 可借鉴观察 | 证据限制 |
| --- | --- | --- | --- |
| [Figma Community：eBook Reader App（含 parallel translation）](https://www.figma.com/community/file/1280764992761144346/ebook-reader-app) | 公开封面/预览图在页面 DOM 中为 `893×446 px`；显示一组手机界面缩略图，单个阅读屏幕没有可导出的 Figma frame 尺寸 | 阅读屏保持整段文字连续流动；翻译作为第二层文本出现，阅读文本不是一张张卡片 | 社区免费预览为拼合缩略图，未开放组件和标注；不能从 `893×446 px` 反推 iOS pt、行距或卡片间距 |
| [Beelinguapp 官方首页的平行阅读预览](https://beelinguapp.com/) | `Learn Languages with parallel texts reading` 图片 DOM intrinsic size 为 `670×331 px`；预览可见双语同屏及底部音频进度 | 双语层级靠字号/色彩差异，不为每句话强加独立大卡片；播放进度属于独立控制区 | 官网宣传图不是设备原尺寸；图片没有标注比例、句卡、行高或播放当前句状态，因此只记录像素截图尺寸与定性观察 |
| [Apple 开发者：SF Symbols](https://developer.apple.com/sf-symbols/)；[WWDC22：What’s new in SF Symbols 4](https://developer.apple.com/videos/play/wwdc2022/10157/) | Apple 页面说明 SF Symbols 库与动态字体集成；WWDC22 页面标记 iOS 平台，发布周期对应 iOS 16 | 非逐句阅读尺寸参考；用于确认本批图标采用系统符号资源的来源背景 | 官方网页不提供本工程阅读页面或单个 Figma 画板尺寸 |

当前逐句阅读基线直接来自本仓库：外层阅读正文左右 padding `16pt`（`Features/Lessons/LessonView.swift`）；当前句块左侧 padding `15pt`，其中含 `3pt` 播放边线与 `12pt` 文字内距，右侧为 `44pt` 单句操作热区，常规上下 padding `12pt`、舒适排版 `18pt`，句间距 `5pt`，行高按真实译文与动态字号自然撑开（`Features/Lessons/LessonSentenceList.swift`）；原文字号为缩放字号的 `1.12×`、译文 `0.9×`，原文最小行高 `1.5×`、译文 `1.45×`，两种文本之间段距 `4pt`（`Features/Lessons/LessonSentenceText.swift`）。当前句用 Speaker `surfaceBlue` 背景与 `3pt` 主蓝左边线标记；外层用 `LessonCurrentHeightKey` 读取完整当前句高度并在索引变化时调用 `center(...)` 跟随播放。

**建议实施值（本轮不写生产代码）**：与 `Tokens.CompactList.pageGutter = 12pt` 共用页面 gutter；句块左侧总内距先从 `15pt` 收到 `11pt`（保留 `3pt` 播放边线，文字边线间距从 `12pt` 试为 `8pt`），右侧仍保留完整 `44pt` 热区；常规上下 padding `8pt`、舒适排版 `12pt`；句间距 `4pt`；卡片圆角建议 `Tokens.CompactList.cardRadius = 14pt`，只裁剪句块背景，不裁剪文本、查词选区或操作按钮。原文/译文现有比例、段距与原始色彩层级先保持不变；播放高亮仍用当前蓝色底色和左侧边线，避免同时改动识别含义。句高由文本自然决定，不设置固定行高或 52pt 最小高度。

本节数值是供评估的初案，不声称从宣传截图量得。实现前应用同尺寸设备截图量测当前正文 gutter、句块边界、文本基线与当前播放块可视边缘，再决定 11/8/4/8/12/14 是否保留。验证必须覆盖：播放推进和自动跟读仍滚动定位当前句且保留全文可见；点句跳转与 VoiceOver「播放此句」不回退；星标 44pt 区、句内点词查词和选区拖柄不被背景裁切；双语/仅原文/仅译文、长句内部滚动、大小字号和紧凑/舒适两种行距；窄屏、浅深主题、播放态与非播放态截图。涉及句距、上下 padding 或圆角的任何实现，先由方案评估确认再落代码。
