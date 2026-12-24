# Telegram iOS 设计灵感调研与本 App Tokens 对照建议

> **文档日期**：2026-12-24  
> **适用对象**：本仓库 SwiftUI（Speaker 风格，`Core/DesignSystem/Tokens.swift`）后续视觉、动效与交互迭代评估  
> **执行边界**：本文仅作设计参数调研与优化建议，**不修改任何应用代码、Tokens、资源或 CI 配置**

---

## 核心结论摘要（TL;DR）

1. **最值得优先借鉴的 3 项**：
   - **次级文字与深色状态色可读性**：本 App 现有 `Tokens.Colors.textSecondary`（浅 `#D7D7D7` / 深 `#4C4C4C`）对比度明显偏弱；参考 Telegram 的 `#8E8E93` / `#98989E` 可立即改善列表副标题与说明文案的清晰度，并理顺其与 `textTertiary` 的层级边界。
   - **三档弹簧动效分层**：Telegram 将导航与跟手交互拆分为**非交互临界阻尼**（`dampingRatio: 1.0, response: 0.30s`）、**交互释放**（`dampingRatio: 0.85, response: 0.30s`）与**跟手追踪**（`dampingRatio: 0.85, response: 0.08s`），比单一通用弹簧更能兼顾跟手灵敏度与落位克制感，特别适合本 App 的闪卡拖拽与弹窗交互。
   - **条件模糊 + 无障碍降级材质**：Telegram 的栏背景不是无脑全开高斯模糊，而是同时检查「开启模糊」「未开启系统降低透明度」「`0 < alpha < 0.95`」三个条件，否则自动退回不透明纯色。该模式可直接转化为 SwiftUI 的 Material + `accessibilityReduceTransparency` 规范。
2. **明确建议保留的 Speaker 品牌差异**：
   - 保留本 App 主强调色 `#007AFF`（不改为 Telegram `#0088FF`）、深色炭黑底 `#131313`（长时英语阅读比纯黑 `#000000` 更护眼）、现有 4pt 基准间距阶梯（`4/8/12/16/20/24/32`）、`Radius`（`16/12/18`）以及悬浮胶囊底栏结构（事实上 Telegram iOS 13.x 最新版也演进为悬浮胶囊风格，见下文官方截图）。
3. **局部试验项**：
   - 物理 1px 分隔线（`1 / displayScale` + 文本左缩进对齐）、Tab 点击微压回弹（`1.0 → 0.87 → 1.0`，总计 `0.24s`）、长按查词/操作引入 `120ms` 防误触延迟并避让左边缘 `8pt` 系统返回手势区。

---

## 调研来源、版本与许可证边界

### 1. 源码核对范围与版本
- **上游仓库**：[TelegramMessenger/Telegram-iOS](https://github.com/TelegramMessenger/Telegram-iOS)
- **固定核对提交（Commit SHA）**：`4334a025cfdfcbf10ed5d98d5f07914797e7c19f`
- **拉取方式**：在仓库外临时目录采用 `git clone --depth 1 --filter=blob:none --sparse --no-checkout` 稀疏检出（共检出 20 个 `.swift` 文件与 `README.md`，未全量克隆、未递归子模块、未执行任何上游代码）。
- **核心核对文件**：
  - 配色：`submodules/TelegramPresentationData/Sources/DefaultDayPresentationTheme.swift`、`DefaultDarkPresentationTheme.swift`
  - 布局与列表：`submodules/ChatListUI/Sources/Node/ChatListItem.swift`、`submodules/TabBarUI/Sources/TabBarNode.swift`、`submodules/TelegramUI/Components/ChatListHeaderComponent/Sources/ChatListNavigationBar.swift`
  - 材质：`submodules/Display/Source/NavigationBackgroundView.swift`
  - 动效与手势：`submodules/Display/Source/NavigationTransitionSpring.swift`、`NavigationTransitionCoordinator.swift`、`NavigationTransitionTimeline.swift`、`ContainedViewLayoutTransition.swift`、`ContextGesture.swift`、`submodules/ContextUI/Sources/ContextController.swift`
- **未核源码标注规则**：凡不在上述稀疏检出文件中的实现细节（如气泡具体绘制圆角 `ChatMessageBubbleImages.swift`、长按菜单弹出层的具体弹簧数值 `ContextControllerExtractedPresentationNode.swift`），正文均显式标注「未核源码」，不臆造精确数值。

### 2. 许可证与使用边界（重要）
- 经核查 `4334a025cfdfcbf10ed5d98d5f07914797e7c19f` 根目录**不存在标准 `LICENSE` / `COPYING` 文件**，仅 `README.md:12` 载明：*"Please remember to publish **your** code too in order to comply with the licences."*（历史上 Telegram iOS 以 GPL 类约束公开客户端源码，但仓库未附带标准开源许可证文件）。
- **本仓库红线**：本调研**仅提取公开设计参数（色值、尺寸、时长、阻尼比）与架构思路**用于设计讨论，**严禁向本仓库复制任何 Telegram 源码片段、私有 CoreAnimation 滤镜代码、图标或视觉资产**。后续若采纳本文建议，均须以 SwiftUI 原生能力独立实现。

### 3. 本 App 对照基线
- **本仓库基线**：`origin/main`（commit `4841dad7e3682283ec86ceda1d112d1ba099a44a`）
- **主要对照文件**：`Core/DesignSystem/Tokens.swift`、`App/RootTabView.swift`、`App/RootTabLayout.swift`、`Features/Lessons/LessonsView.swift`、`Features/Study/FlashcardView.swift`、`Features/Study/StudyFlashcardView.swift`、`Features/Study/StudyCardGesture.swift`、`Features/Lessons/LessonSentenceText.swift`、`Resources/Assets.xcassets/TextTertiary.colorset/Contents.json`。

---

## 0. 公开界面截图参考（Telegram iOS 官方视觉样本）

以下 4 张截图均来自 Apple App Store 公开页面（[Telegram Messenger on App Store](https://apps.apple.com/us/app/telegram-messenger/id686449807)，v13.5.1，通过 iTunes Lookup API `https://itunes.apple.com/lookup?id=686449807&country=us` 获取并本地存档于 `docs/design/assets/`，仅作内部设计对照，不打包进 App Bundle）：

| 截图预览 | 展示场景与设计观察点 | 公开出处 |
| :--- | :--- | :--- |
| ![Telegram iOS 浅色会话列表](assets/telegram-ios-appstore-01.png) | **浅色会话列表**：60pt 圆形头像、高密度 2-3 行摘要、左缩进细分隔线、`#0088FF` 活跃未读徽章 vs 静音灰徽章、分组筛选胶囊条、**悬浮半透明胶囊底栏**（与本 App `CapsuleTabBar` 形态高度契合）。 | [App Store 截图 1](https://is1-ssl.mzstatic.com/image/thumb/PurpleSource211/v4/29/6c/87/296c8715-63d1-77c5-4385-f06a3c0d7627/0_APP_IPHONE_55_0.png/392x696bb.png) |
| ![Telegram iOS 深色群聊与录音交互](assets/telegram-ios-appstore-02.png) | **深色对话与语音交互**：深色背景层次、气泡内嵌语音波形播放条、右下角按住录音的呼吸光晕脉冲与上滑锁定控件、顶部悬浮磨砂胶囊导航。对本 App 语音跟读/录音界面极具参考价值。 | [App Store 截图 2](https://is1-ssl.mzstatic.com/image/thumb/PurpleSource211/v4/49/a8/48/49a84850-d914-649f-e8ac-8074a73ab941/1_APP_IPHONE_55_1.png/392x696bb.png) |
| ![Telegram iOS 浅色经典气泡与输入栏](assets/telegram-ios-appstore-03.png) | **浅色经典会话与输入栏**：经典浅绿发出气泡（`#E1FFC7`）与纯白接收气泡、半透明悬浮胶囊输入条、底部表情/贴纸分段胶囊切换。 | [App Store 截图 3](https://is1-ssl.mzstatic.com/image/thumb/PurpleSource211/v4/3c/7f/11/3c7f1180-7e1c-c0e8-b158-5b9068b1e36d/2_APP_IPHONE_55_2.png/392x696bb.png) |
| ![Telegram iOS 深色加密会话](assets/telegram-ios-appstore-04.png) | **深色蓝调对话**：深底上的蓝色提亮发出气泡与深灰接收气泡对比、时间胶囊浮层、细描边悬浮导航返回按钮与头像。 | [App Store 截图 4](https://is1-ssl.mzstatic.com/image/thumb/PurpleSource211/v4/70/e0/d9/70e0d910-cdfe-0283-a981-de1c4d7e2b3b/3_APP_IPHONE_55_3.png/392x696bb.png) |

> **社区 Figma UI Kit 补充链接**：如需矢量级组件结构对照，可参考 Figma 社区公开资源搜索 [Telegram iOS UI Kit on Figma Community](https://www.figma.com/community/search?resource_type=files&sort_by=relevancy&query=Telegram+iOS+UI+Kit)（受社区登录限制，本文未直接抓取社区私有预览图，所有色值与尺寸均以官方源码实测为准）。

---

## 1. 配色体系：浅/深色具体色值与梯度

Telegram iOS 在 `PresentationTheme` 中将主题结构化为 `rootController`（导航栏/底栏）、`list`（列表与分组卡片）、`chatList`（会话列表）与 `chat`（对话气泡）四大域。以下对照的是同一对官方默认内置主题：**Default Day / Day Classic**（`DefaultDayPresentationTheme.swift`）与 **Default Dark / Dark Color**（`DefaultDarkPresentationTheme.swift`）。

### 1.1 浅色 vs 深色核心色值梯度表

| 视觉角色 | Telegram 浅色值（Day / Day Classic） | 浅色出处 | Telegram 深色值（Dark / Dark Color） | 深色出处 | 梯度设计思路 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **主强调色（Accent）** | `#0088FF`（`defaultDayAccentColor`） | `DefaultDayPresentationTheme.swift:56` | 纯黑默认 `#FFFFFF`；Dark Color 变体 `#3E88F7` | `DefaultDarkPresentationTheme.swift:7,424` | 浅色高饱和天蓝；深色默认去彩色化以凸显内容，彩色主题则微降饱和并提亮蓝调避免暗底发闷 |
| **普通页面底色（Plain BG）** | `#FFFFFF` | `DefaultDayPresentationTheme.swift:475,540` | `#000000` | `DefaultDarkPresentationTheme.swift:419,484` | 浅色纯白；深色纯 OLED 黑，依靠上层表面明度拉开层次 |
| **分组页底色（Blocks BG）** | `#EFEFF4` | `DefaultDayPresentationTheme.swift:473` | `#000000` | `DefaultDarkPresentationTheme.swift:417` | 浅色用冷灰画布托出纯白卡片；深色保持纯黑画布，卡片向上提亮 |
| **卡片 / 块表面（Blocks Surface）** | `#FFFFFF` | `DefaultDayPresentationTheme.swift:484` | `#1C1C1D` | `DefaultDarkPresentationTheme.swift:428,376` | 浅色靠底色差分离；深色以 `#000000 → #1C1C1D` 建立一级浮起面 |
| **输入框底色（Input Field）** | `#F2F2F7`（占位符 `#B6B6BB`） | `DefaultDayPresentationTheme.swift:530` | `#0F0F0F`（占位符 `#8F8F8F`） | `DefaultDarkPresentationTheme.swift:474` | 浅色微凹于白底；深色下沉至 `#0F0F0F` 与卡片 `#1C1C1D` 区分 |
| **导航栏 / Tab 栏半透明底** | `#F2F2F2` @ `alpha 0.90` | `DefaultDayPresentationTheme.swift:419,434` | `#1D1D1D` @ `alpha 0.90` | `DefaultDarkPresentationTheme.swift:349,364` | 90% 高不透明度配合底层高斯模糊，既透出内容色相又不干扰标题阅读 |
| **导航栏不透明降级底** | `#F7F7F7` 混合 `14% #FFFFFF` | `DefaultDayPresentationTheme.swift:420` | `#1D1D1D` 混合 `10% #000000` | `DefaultDarkPresentationTheme.swift:350` | 关闭透明/无模糊时自动启用，浅色略提亮、深色略压暗 |
| **主文字（Primary Text）** | `#000000` | `DefaultDayPresentationTheme.swift:477` | `#FFFFFF` | `DefaultDarkPresentationTheme.swift:421` | 最高对比度保障信息扫描效率 |
| **次级文字（Secondary Text）** | `#8E8E93` | `DefaultDayPresentationTheme.swift:478` | `#98989E`（导航栏副文 `#FFFFFF @ 50%`） | `DefaultDarkPresentationTheme.swift:422,346` | 浅色对比度约 3.3:1，深色 `#98989E` 在 `#000000` 上达 7.2:1，保持清晰可读 |
| **列表分隔线（Separator）** | `#C8C7CC`（Tab 栏 `#B2B2B2`） | `DefaultDayPresentationTheme.swift:421,435,488` | `#545458` @ `alpha 0.55` | `DefaultDarkPresentationTheme.swift:351,365,432` | 深色分隔线使用半透明灰，避免黑底上出现刺眼白线 |
| **Tab 栏未选 / 选中态** | 未选图标 `#959595`、文字 `#000000 @ 80%`；选中 `#0088FF` | `DefaultDayPresentationTheme.swift:436-439` | 默认均 `#FFFFFF`；Color 变体选中跟随 `#3E88F7` | `DefaultDarkPresentationTheme.swift:100,366-369` | 浅色区分中性灰与品牌蓝；深色强调对比度 |
| **破坏 / 错误色（Destructive）** | `#FF3B30` | `DefaultDayPresentationTheme.swift:482` | `#EB5545` | `DefaultDarkPresentationTheme.swift:426` | 深色模式略微降低红色纯度、提高明度，减少暗底炫光 |
| **正向 / 成功色（Positive）** | `#00C900`（经典已读勾 `#21C004`） | `DefaultDayPresentationTheme.swift:468,554` | `#08A723` | `DefaultDarkPresentationTheme.swift:412` | 深色下收束过亮的荧光绿，兼顾识别与柔和度 |
| **未读角标（Active Badge）** | `#0088FF` | `DefaultDayPresentationTheme.swift:559` | 默认 `#FFFFFF`；Color 变体跟随 Accent | `DefaultDarkPresentationTheme.swift:111,503` | 高亮未读强提示，静音未读退居弱灰 |
| **气泡与渐变色停（Bubbles）** | Classic 发出 `#E1FFC7`（L646）；Day 发出渐变 `[#57B2E0, #0088FF]`（L813）；接收 `#FFFFFF`（无壁纸 `#F1F1F4`，L771） | `DefaultDayPresentationTheme.swift:591,646,771,813` | 发出渐变 `[#61BCF9, #0088FF]`（L568）；接收 `#1D1D1D @ 90%`（无壁纸 `#1F1F1F`，L603） | `DefaultDarkPresentationTheme.swift:524,530,568,603` | 发出气泡用双色同色相微渐变增加质感层次；深色接收气泡用 90% 半透明与背景自然融合 |
| **轻量表面叠层（Overlay / Surface）** | 反应弱态 `Accent @ 10%`（L595）；选中文本 `Accent @ 30%`（L626）；麦克风电平 `Accent @ 20%`（L936） | `DefaultDayPresentationTheme.swift:595,626,936` | 分段底 `#FFFFFF @ 11%`、选中 `#FFFFFF @ 36%`（L355-356）；半透明输入底 `#FFFFFF @ 14%`（L673） | `DefaultDarkPresentationTheme.swift:355-356,673` | 通过主色/纯白 10%~36% 透明阶梯派生轻态容器，无需为每个控件维护孤立色值 |

### 1.2 配色体系核心启发
- **浅色靠「灰底 + 白卡」，深色靠「黑底 + 提亮灰卡 + 半透明线」**：深色模式不能简单把边框反转成高不透明浅灰，Telegram 用 `#545458 @ 55%` 使边界既存在又不抢焦点。
- **同色相微渐变优于大跨度渐变**：发出气泡从 `#61BCF9 → #0088FF`（深色）或 `#57B2E0 → #0088FF`（浅色）只在明度与冷暖上微移，视觉上克制高级。
- **语义派生透明度阶梯**：同一强调色用 `10%`（轻背景）、`20%`（波形/光晕）、`30%`（选中态）派生状态，视觉高度统一。

---

## 2. 布局令牌：行高、头像、圆角、间距与栏材质

Telegram iOS 基于自研 `Display` 节点引擎布局，绝大部分关键尺寸都不是死数字，而是以 **17pt 标准正文作为缩放基准** 跟随 Dynamic Type 动态计算。

### 2.1 列表行高、头像与间距（`ChatListItem.swift`）

| 布局项 | Telegram 源码数值 / 公式 | 出处 | 说明与适用条件 |
| :--- | :--- | :--- | :--- |
| **标准列表头像直径** | `min(60.0, floor(baseDisplaySize * 60.0 / 17.0))`（默认 `60pt`） | `ChatListItem.swift:2294,2874` | 17pt 标准字号下为 `60pt`，上限锁死 `60pt` 防止超大字号挤爆行宽 |
| **紧凑模式 / 侧栏内联头像** | 紧凑模式 `40.0pt`；侧栏内联 `sideListInlineAvatarDiameter = 18.0pt` | `ChatListItem.swift:527,2297,2879` | 多层级密度自适应，确保小空间信息不被截断 |
| **头像与内容水平边距** | 左外边距 `avatarLeftEdgeInset = 16.0pt`（社区布局 `10.0pt`）；头像右侧间距 `8.0pt`（内联）或 `12.0pt`/`17.0pt`/`24.0pt` 偏移；右内边距基线 `18.0pt`；侧栏内容缩进 `sideListContentInset = 18.0pt` | `ChatListItem.swift:529,2875-2892,4066` | `16pt` 外边距与 iOS HIG 一致，右侧略宽 `18pt` 给时间/角标留出呼吸感 |
| **行高计算公式（3 行常规 / 2 行紧凑）** | 常规：`itemHeight = 8*2 + 1 - 21 + titleHeight + measureLineHeight * 3 + titleSpacing(-1) + authorSpacing(-3)`（17pt 下约 `76pt`）；2 行紧凑：`titleHeight + measureLineHeight * textLineCount(1...2) + 24.0` | `ChatListItem.swift:4457-4472` | 通过轻微负间距（`-1pt`、`-3pt`）收紧标题与正文之间的行盒留白，提高一屏信息密度但不显得拥挤 |
| **列表分隔线厚度与缩进** | 厚度 `1.0 / UIScreen.main.scale`（1 物理像素，Retina 下 `0.5pt` 或 `0.33pt`）；左侧起点对齐文本列 `leftSeparatorInset` | `ChatListItem.swift:1129,5929` | 细如发丝的物理 1px 线 + 文本左对齐缩进，是 Telegram 列表通透感的核心来源之一 |
| **高亮背景圆角** | 左滑/选中态高亮背景静止圆角 `revealOptionsHighlightedBackgroundRestingCornerRadius = 24.0pt`（常态 `0.0pt`） | `ChatListItem.swift:5994-5996` | 滑动展开操作区时将行底圆角化，强化「卡片抽离」的空间感 |
| **气泡与弹窗精确圆角** | *未核源码*（气泡绘制位于未检出的 `ChatMessageBubbleImages.swift`；本表不臆测精确值） | — | 视觉观察（见图 02~04）为大圆角连续曲线（约 `16~18pt` 量级），相邻同发件人气泡内侧收小 |

### 2.2 导航栏、Tab 栏尺寸与核心材质实现

| 组件与维度 | Telegram 源码实现与数值 | 出处 |
| :--- | :--- | :--- |
| **导航栏主内容高** | 标准内容区高度 `44.0pt`；上方叠加 `statusBarHeight`；附加分组标签栏高 `46.0pt`；搜索栏滚动收敛偏移 `(60.0 - 44.0) * 0.5` | `ChatListNavigationBar.swift:589,759,850,1015,1064,1074` |
| **Tab 栏尺寸与元素** | 竖排项内容高 `45.0pt`（横排 `34.0pt`）；Pointer 悬停热区 `90×50pt`；Lottie 动画图标区 `51×51pt`；角标胶囊高度/最小宽度 `18.0pt`（多字符 `+11pt` 水平留白）；顶部分隔线 `1 / scale` | `TabBarNode.swift:17,40,44,190,496,763` |
| **导航栏与 Tab 栏材质机制** | 两者共用 `NavigationBackgroundNode`（`TabBarNode.swift:355,367`），传入主题的 `blurredBackgroundColor`（浅 `#F2F2F2 @ 0.90` / 深 `#1D1D1D @ 0.90`）。启用模糊需**同时满足 3 个条件**：<br>1. `enableBlur == true`<br>2. `!UIAccessibility.isReduceTransparencyEnabled`（系统未开启降低透明度）<br>3. `(color.alpha > .ulpOfOne && color.alpha < 0.95) \|\| forceKeepBlur` | `NavigationBackgroundView.swift:5,35,67-95,218-245` |
| **底层模糊滤镜细节** | 内部挂载 `UIVisualEffectView(effect: UIBlurEffect(style: .light))`，清空子层底色，只保留 `gaussianBlur` 滤镜（支持传入 `customBlurRadius`），再在其上叠加半透明主题着色层。条件不满足时自动退化为纯色背景。 | `NavigationBackgroundView.swift:69-95,220-245` |

> **SwiftUI 合规落地方案**：不要复刻 Telegram 过滤 `UIVisualEffectView` 子层滤镜的私有做法；在 SwiftUI 中可用 `.background(.thinMaterial)`（或 `.ultraThinMaterial`）叠加一层高透明主题色，并在 `@Environment(\.accessibilityReduceTransparency)` 为 `true` 时直接切换回纯色 `Tokens.Colors.background` / `Tokens.Colors.card`，即可在系统安全 API 下获得近似的通透度与无障碍降级体验。

---

## 3. 动画参数：弹簧、转场曲线与长按菜单 Morph

### 3.1 弹簧体系（`NavigationTransitionSpring.swift`）

Telegram 在导航转场中封装了 `NavigationTransitionSpring(dampingRatio:response:)`，并且源码注释直接给出了与 SwiftUI `Spring(duration:bounce:)` 的精确换算关系（`NavigationTransitionSpring.swift:17-24`）：`response = duration`，当 `bounce ∈ [0, 1]` 时 `dampingRatio = (bounce == 0 ? 1.0 : 1.0 - bounce)`。

| 场景档位 | Telegram 源码参数 | 出处 | 等效 SwiftUI 近似写法 | 体感特征 |
| :--- | :--- | :--- | :--- | :--- |
| **非交互转场**（`.noninteractive`） | `dampingRatio: 1.0`, `response: 0.30s` | `NavigationTransitionSpring.swift:29` | `.spring(response: 0.30, dampingFraction: 1.0)` 或 `.snappy(duration: 0.30, extraBounce: 0)` | 临界阻尼、干脆利落、**零多余回弹**，适合点击 push/pop 页面 |
| **交互手势释放**（`.interactive`） | `dampingRatio: 0.85`, `response: 0.30s`（承接手指初速度 `velocity`） | `NavigationTransitionSpring.swift:31`、`NavigationTransitionCoordinator.swift:861` | `.interactiveSpring(response: 0.30, dampingFraction: 0.85)` | 释放滑屏后带极轻微的物理弹性，自然接续惯性 |
| **跟手实时追踪**（`.tracking`） | `dampingRatio: 0.85`, `response: 0.08s`（`overshoots: false`） | `NavigationTransitionSpring.swift:33`、`NavigationTransitionCoordinator.swift:554,759` | `.interactiveSpring(response: 0.08, dampingFraction: 0.85)` | 80ms 极速跟随，既消除手指采样抖动，又几乎零延迟 |
| **展开卡片回位** | `duration: 0.40s`, `bounce: 0.12`（折算 `dampingRatio = 0.88`, `response = 0.40s`） | `NavigationTransitionCoordinator.swift:1040,1063` | `.spring(duration: 0.40, bounce: 0.12)` | 大面积卡片展开/归位需要略长周期，避免生硬瞬移 |
| **通用自定义弹簧** | `customSpring(mass: 5.0, stiffness: 900.0, damping:, initialVelocity:)`；辅助弹性 `bounceParameters`: `duration * 1.25, damping: 88.0, stiffness: 750.0` | `ContainedViewLayoutTransition.swift:49,235-237` | `Animation.interpolatingSpring(mass: 5.0, stiffness: 900.0, damping: ...)` | 用于部分节点重排与弹出，阻尼随场景动态传入 |

### 3.2 转场曲线、时长与视差参数

| 动画对象 | 时长与曲线 | 出处 | 作用解析 |
| :--- | :--- | :--- | :--- |
| **自定义滑动曲线（`.slide`）** | `cubic-bezier(0.33, 0.52, 0.25, 0.99)` | `ContainedViewLayoutTransition.swift:53` | 前段迅速到位、后段极缓停靠（`y2 = 0.99`），视觉顺滑无急刹感 |
| **导航视差与遮罩** | 底层页面水平视差系数 `0.3`（flat 模式 `1.0`）；变暗遮罩线性 `black @ 0.10`；顶页卡片阴影半径 `12pt`、透明度 `0.04`、偏移 `(0, -3)` | `NavigationTransitionCoordinator.swift:156-163,345-348` | 极克制的阴影（4% 不透明）和遮罩（10% 黑），避免页面切换发脏 |
| **交互转场完成阈值与重抓延迟** | 切顶中点阈值 `progress >= 0.5`；转场自动运行后允许拦截/重抓的防误触延迟 `touchDelay = 0.25s` | `NavigationTransitionCoordinator.swift:258,485` | 支持在动画尚未结束时再次伸手「接住」并拖回或反向推入 |
| **Tab 切换点击反馈** | 图标缩放 `1.0 → 0.87`（`0.10s`）接 `0.87 → 1.0`（`0.14s`），总计 `0.24s`；头像外环缩放 `0.20s easeInOut`（延迟 `0.10s`） | `TabBarNode.swift:595-597,627` | 短促「先压后弹」微反馈，显著提升底部栏点按的物理确定感 |
| **导航栏子元素显隐** | 附加面板/标签条淡入 `0.20s`；标题淡出 `0.14s`、新标题淡入 `0.30s` | `ChatListNavigationBar.swift:627,809-811,881,905` | 退出快（140ms）进入稍慢（300ms），符合「离场不拖泥带水、入场有节奏」原则 |
| **列表行状态切换** | 选中高亮淡出 `0.30s easeInOut`；头像跨淡 `0.30s`；文本切换淡出 `0.20s` / 淡入 `0.18s`；局部布局调整 `.spring` `0.30s~0.40s` | `ChatListItem.swift:1435,2138,2431,4531,4942,4977-4980` | 状态变化控制在 `0.18s ~ 0.30s`，保持高频浏览的轻快感 |

### 3.3 长按菜单 Morph 思路（从源视图浮起到取消归位）

Telegram 长按菜单之所以手感极佳，核心在于它把「长按识别」「蓄力预览」「源视图提取变形」「取消归位」拆成了 4 个连续可逆的状态（源码主路径：`Display/Source/ContextGesture.swift` + `ContextUI/Sources/ContextController.swift`）：

1. **阶段 1：左边缘避让与防误触延迟（`0 ~ 120ms`）**
   - `ContextGesture.swift:131` 先判断 `windowLocation.x < 8.0`，若手指贴近屏幕左侧 8pt 边缘则直接 `.failed`，把触摸优先权让给系统/导航右滑返回手势，彻底杜绝边缘冲突。
   - 通过 `beginDelay = 0.12s`（`ContextGesture.swift:77,137`）的定时器过滤普通点击和快速滚动，期间界面保持零抖动。
2. **阶段 2：蓄力渐进预览（`120ms ~ 320ms`）**
   - `120ms` 到点后启动 `DisplayLinkAnimator(duration: 0.2, from: 0.0, to: 1.0)`（`ContextGesture.swift:143`），逐帧回调 `activationProgress(value, .update)` 驱动源视图轻微缩放/压暗前馈；
   - 若用户在 `320ms` 前抬手或划走，立刻失效定时器并回调 `activationProgress(0.0, .ended(previousProgress))`（L195-L251），丝滑弹回原状，无任何生硬中断。
3. **阶段 3：手势夺权与视图原地提取（Lift & Morph）**
   - 蓄力进度到达 `1.0` 时触发 `activated`（L159），立刻执行 `cancelOtherGestures` 和 `cancelParentGestures`（L163-L166），防止底层列表继续惯性滚动；
   - 通过 `ContextExtractedContentSource` 协议的 `takeView()`（`ContextController.swift:413-427`），将原本位于列表中的视图节点无缝「摘取」到全屏覆盖层（背景启用 `blurBackground` 高斯模糊，L421），在源视图位置附近展开操作菜单与快捷反应条。
4. **阶段 4：取消与原位归还（Put Back）**
   - 用户选择菜单项或点空白关闭时，反向收起菜单与模糊层，并调用 `putBack()`（`ContextController.swift:428`）将源视图按原坐标交还列表父层级，做到「从哪来回哪去」。
   - *注*：具体菜单面板缩放与弹出的弹簧数值实现在 `TelegramUI/Components/ContextControllerImpl/Sources/ContextControllerExtractedPresentationNode.swift`，未纳入本次稀疏检出，故此处标注**未核源码**。

> **SwiftUI 近似落地建议**：对普通辅助菜单直接优先用系统 `.contextMenu`（原生自带蓄力预览、模糊与归位，开发零维护成本）；仅对核心高频学习卡片/句行（如需要带波形或自定义翻译浮层）再考虑自定义 `matchedGeometryEffect` + `.sensoryFeedback(.impact(weight: .light))` 的轻量 Morph。

---

## 4. 交互模式与本 App 学习场景取舍

| Telegram 交互模式 | 源码/视觉依据 | 优点 | 本 App 适用场景与取舍建议 |
| :--- | :--- | :--- | :--- |
| **可中断、可中途重抓的导航转场** | `NavigationTransitionCoordinator.swift:529-578`（运行中触摸切换 `.tracking` 弹簧） | 高频切换列表与详情时完全没有「动画锁死等播完」的卡顿感 | **推荐借鉴思路**：本 App 闪卡左右切卡（`StudyFlashcardView`）与底部面板弹窗，应确保手势动画全程可打断、不禁用中途触摸。 |
| **双向列表滑动快捷操作** | `ChatListItem.swift:939-1105,4397-4432`（右滑标已读/未读，左滑归档/静音/删除，配语义色与动态图标） | 无需进入二级页面即可单手高频整理列表 | **审慎局部采用**：在课程列表（`LessonsView`）或生词本可试验左滑「离线缓存 / 移除」，但**必须保留显式可见按钮/菜单入口**；学习类用户习惯直觉按钮，不应把核心学习动作藏在纯手势里。 |
| **边缘避让 + 蓄力长按 + 极轻触觉** | `ContextGesture.swift:77,131,143`；`ChatListNavigationBar.swift:702`（`HapticFeedback().impact(.veryLight)`） | 避免与右滑返回打架；极轻触觉提供确认感而不震手 | **推荐直接采用**：本 App 课文句行已存在 `hold.minimumPressDuration = 0.2` 长按查词/动作（`LessonSentenceText.swift:112`）。建议增加左边缘 `8pt` 忽略区，并在触发查词浮层时配极轻触觉反馈。 |
| **按住录音脉冲光晕 + 上滑锁定** | 见图 02（`telegram-ios-appstore-02.png`） | 兼顾短句「按住即录、松手即发」和长段落「上滑锁定免提」 | **参考保留现有优势**：本 App 已有 `Tokens.Motion.recordingPulse`（2.0s `easeInOut` 呼吸光晕），口语跟读场景若未来做长句录音，可参考 Telegram 的「左滑取消 + 上滑免提锁定」单指手势，同时保留显式停止按钮。 |
| **无障碍降级贯穿动效与透明材质** | `NavigationBackgroundView.swift:5,67` 监听 `isReduceTransparencyEnabled` | 兼顾高质感与辅助功能合规 | **保持并补齐**：本 App 在 `RootTabView`、`FlashcardView`、`StudyFlashcardView` 已全面接入 `@Environment(\.accessibilityReduceMotion)`；后续若为顶栏/底栏引入 Material 半透明材质，需同步补齐 `@Environment(\.accessibilityReduceTransparency)` 降级。 |

---

## 5. 对照本 App 现有 `Tokens` 逐项建议表（只建议不改代码）

> **本 App 现状出处**：除特别标注外，均来自 `Core/DesignSystem/Tokens.swift`（commit `4841dad`）。

### 5.1 颜色令牌（`Tokens.Colors`）

| 令牌 / 类别 | 本 App 现值与出处 | Telegram iOS 对应值与出处 | 是否建议调整 | 理由与落地边界 |
| :--- | :--- | :--- | :--- | :--- |
| `Colors.primary` | 浅 `#007AFF` / 深 `#007AFF`（`Tokens.swift:12`） | 浅 `#0088FF`（`DefaultDay:56`）；深纯黑 `#FFFFFF` / 彩色变体 `#3E88F7`（`DefaultDark:7,424`） | **不建议调整** | `#007AFF` 是 Speaker 品牌及 Apple iOS 原生蓝核心识别色，保持不变；仅深色模式下若有大面积蓝底按钮可关注与白字对比度。 |
| `Colors.background` | 浅 `#FFFFFF` / 深 `#131313`（`Tokens.swift:13`） | 浅 `#FFFFFF`（`DefaultDay:475`） / 深 `#000000`（`DefaultDark:419`） | **不建议调整** | 本 App 主场景为长时英语文本精读，深炭黑 `#131313` 对比纯黑 `#000000` 能显著降低白字晕光与 OLED 拖影，更适合阅读。 |
| `Colors.card` | 浅 `#F8F8F8` / 深 `#262626`（`Tokens.swift:14`） | 浅分组底 `#EFEFF4` + 白卡 `#FFFFFF`（`DefaultDay:473,484`）；深卡 `#1C1C1D`（`DefaultDark:428`） | **不建议调整** | 当前 `#FFFFFF → #F8F8F8` 与 `#131313 → #262626` 保持了温和的 Speaker 卡片阶梯，对比度稳定，无需改成 Telegram 的纯黑+深灰。 |
| `Colors.surfaceBlue` | 浅 `#E6F2FF` / 深 `#00254D`（`Tokens.swift:15`） | 浅反应轻背景 `Accent @ 10%`（`DefaultDay:595`） | **不建议调整** | 现有浅/深蓝底已明确对齐品牌蓝，比纯 alpha 叠加在多层卡片上更可控。 |
| `Colors.textPrimary` | 浅 `#131313` / 深 `#FFFFFF`（`Tokens.swift:16`） | 浅 `#000000`（`DefaultDay:477`） / 深 `#FFFFFF`（`DefaultDark:421`） | **不建议调整** | `#131313` 与 `#000000` 对比度差异极小且更柔和，契合 Speaker 风格。 |
| `Colors.textSecondary` | 浅 `#D7D7D7` / 深 `#4C4C4C`（`Tokens.swift:17`） | 浅 `#8E8E93`（`DefaultDay:478`） / 深 `#98989E`（`DefaultDark:422`） | **强烈建议调整** | **当前最大视觉短板**：`#D7D7D7` 在白底上对比度仅约 `1.45:1`，`#4C4C4C` 在 `#131313` 上仅约 `2.3:1`，导致业务页被迫改用 `textTertiary` 或 `textPrimary.opacity(0.65)`（如 `RootTabView.swift:343`）。建议将 `textSecondary` 调整至接近 `#6E6E73 ~ #8E8E93`（浅）与 `#98989E`（深），或明确区分「禁用态灰」与「次级正文灰」。 |
| `Colors.textTertiary` | Asset `TextTertiary`：浅 `#68736A` / 深 `#94A598`（`Tokens.swift:29`、`TextTertiary.colorset/Contents.json`） | 无独立第三级色（以中性灰 `#8E8E93` / `#98989E` 及透明度分层） | **建议评估收敛** | 现有 `TextTertiary` 带轻微冷绿偏色，属于历史遗留补充；若 `textSecondary` 调清晰后，可评估统一为中性灰阶，减少色相杂音。 |
| `Colors.border` | 浅 `#F2F2F2` / 深 `#393939`（`Tokens.swift:23`） | 浅 `#C8C7CC`（`DefaultDay:488`） / 深 `#545458 @ 0.55`（`DefaultDark:432`） | **建议局部试验** | 浅色 `#F2F2F2` 极其柔和（适合卡片描边），但做列表行分隔线略淡；深色可试验参考 Telegram 半透明分隔线（如 `#545458 @ 0.55`），使边界在不同背景层级上都自然贴合。 |
| `Colors.success` / `Colors.error` | `success`: `#38AD49` / `#38AD49`；`error`: `#D53F36` / `#D53F36`（`Tokens.swift:25-26`） | `positive`: 浅 `#00C900` / 深 `#08A723`（`DefaultDay:468`、`DefaultDark:412`）；`destructive`: 浅 `#FF3B30` / 深 `#EB5545`（`DefaultDay:482`、`DefaultDark:426`） | **建议深色微调** | 浅色保持 Speaker 实测值不变；深色模式可参考 Telegram 做浅深分色（例如将深色 `error` 略提亮至 `#E5534B` 区间），改善暗底文字报错的可读性。 |
| `Colors.playerControlsBackdrop` | `#131313 @ 0.32`（`Tokens.swift:21-22`） | 媒体浮层底 `#000000 @ 0.30 ~ 0.45`（`DefaultDay:738,743`） | **不建议调整** | `0.32` 落在 Telegram `0.30~0.45` 合理区间内，设计已非常成熟。 |

### 5.2 圆角、间距、排版与组件几何令牌（`Radius` / `Spacing` / `Typography` / `Flashcard` / `TabBar`）

| 令牌 / 类别 | 本 App 现值与出处 | Telegram iOS 对应值与出处 | 是否建议调整 | 理由与落地边界 |
| :--- | :--- | :--- | :--- | :--- |
| `Radius.card / button / bubble` | `16pt` / `12pt` / `18pt`（`Tokens.swift:48-50`）；局部 `StudyFlashcardView.swift:251` 存在硬编码 `15pt` | 行滑动高亮静止圆角 `24pt`（`ChatListItem:5994`）；气泡圆角*未核源码* | **不建议改数值，建议收口硬编码** | `16/12/18` 层次清晰；建议后续将 `StudyFlashcardView.swift:251` 的 `15pt` 收口回 `Tokens.Radius` 体系，保持全站圆角统一。 |
| `Spacing.xxs ~ xxl` | `4 / 8 / 12 / 16 / 20 / 24 / 32 pt`（`Tokens.swift:56-62`） | 列表左外边距 `16pt`、右外边距 `18pt`、元素间距 `8~12pt`（`ChatListItem:2875,4066`） | **不建议调整** | 本 App 4pt 网格阶梯完备且标准，与 Telegram 核心留白量级完全一致。 |
| `Typography.Metrics`（14 档 + 7 个旧字号） | `headlineLarge(40/48)` ~ `bodyTextSmall(14/20)`，字距 `-0.3` / `-0.4`（`Tokens.swift:78-104`） | 以 `17pt` 为基准的 Dynamic Type 等比缩放（`ChatListItem:2294,4477`） | **不建议改数值** | Speaker 排版阶梯清晰；但可学习 Telegram 始终以 Dynamic Type 驱动行高与元素缩放的纪律，逐步淘汰 `captionSize` 等旧字号接口。 |
| `Flashcard` 几何参数 | `aspectRatio: 300/400`, `flipAngle: 180`, `perspective: 0.45`, `exitAngle: -19.4845` 等（`Tokens.swift:143-152`） | 无直接对应（IM 无 3D 闪卡） | **不建议调整** | 属于本 App 核心学习交互资产，完全保留。 |
| `TabBar` 几何与材质 | `iconSize: 18`, `minimumItemHeight: 46`, `minimumTouchSize: 44`（`Tokens.swift:160-162`）；`CapsuleTabBar` 实心底 `Tokens.Colors.card` + `1pt` 描边，单项 `minHeight: 50`（`RootTabView.swift:345,364-367`） | 竖排项 `45pt`（`TabBarNode:44`）；背景用 `NavigationBackgroundNode`（`alpha 0.90` + 高斯模糊 + 降低透明度自动降级，`NavigationBackgroundView:67`）；新版 App Store 截图 01 亦采用悬浮胶囊形态 | **建议局部试验材质** | 尺寸与 `44pt` 触控底线已经非常优秀（无需缩矮）。值得做一次局部视觉试验：将悬浮胶囊底栏与顶栏改为 `.thinMaterial` + 半透明品牌底色（并配合 `accessibilityReduceTransparency` 降级回 `Tokens.Colors.card`），同时注意修正 `RootTabView.swift:345` 硬编码 `50` 与 `Tokens.TabBar.minimumItemHeight(46)` 的偏差。 |

### 5.3 动效令牌（`Tokens.Motion`）与尚未 Token 化的项

| 令牌 / 类别 | 本 App 现值与出处 | Telegram iOS 对应值与出处 | 是否建议调整 | 理由与落地边界 |
| :--- | :--- | :--- | :--- | :--- |
| `Motion.standard` | `spring(response: 0.35, dampingFraction: 0.85)`（`Tokens.swift:111-116`） | `.interactive`: `response: 0.30, dampingRatio: 0.85`（`NavigationTransitionSpring:31`） | **可微调或保留** | 两者非常接近（仅 `0.35s` vs `0.30s`）。`0.35s` 对大闪卡复位更舒展，建议保留 `standard` 不破坏现有手感，通过**新增档位**补足高频轻交互。 |
| **新增建议：`Motion.tracking`（跟手弹簧）** | 当前无（拖拽过程多直接线性赋值或混用 `standard`） | `.tracking`: `response: 0.08, dampingRatio: 0.85`（`NavigationTransitionSpring:33`） | **建议新增** | 80ms 极短响应弹簧用于闪卡跟手拖动、音量条/进度条滑动跟随，手感比生硬 1:1 映射更润且不拖影。 |
| **新增建议：`Motion.snappy` / 非交互导航** | `pageTransition`: `easeInOut(duration: 0.25)`（`Tokens.swift:119-120`） | `.noninteractive`: `response: 0.30, dampingRatio: 1.0`（`NavigationTransitionSpring:29`）；滑动贝塞尔 `(0.33, 0.52, 0.25, 0.99)`（`ContainedViewLayoutTransition:53`） | **建议试验替代** | 相比标准 `easeInOut(0.25s)`，临界阻尼弹簧（`response: 0.30, dampingFraction: 1.0`）对中断与初速度更友好，适合自定义转场与弹窗切入。 |
| `Motion.tabSelection` | `easeOut(duration: 0.30)`（`Tokens.swift:127-128`） | Tab 图标按压回弹 `1.0→0.87(0.10s)→1.0(0.14s)`（`TabBarNode:596-597`）；外环 `0.20s easeInOut` | **不改胶囊滑动，可试验图标微压** | 保留 Figma 指定的 `0.30s easeOut` 胶囊滑动；可在选中图标叠加轻压回弹微动效（受 `reduceMotion` 约束），增强点击反馈。 |
| `Motion.flashcard` / `recordingPulse` | `easeOut(0.30)` / `easeInOut(2.0)`（`Tokens.swift:132-138`） | 录音光晕（见图 02）；无闪卡 | **不建议调整** | 现有 3D 翻卡与录音呼吸节奏贴合语言学习心流，保持不变。 |
| **尚未 Token 化：分隔线厚度** | 硬编码 `1pt`（`LessonsView.swift:534,586`） | 物理 `1px`：`1.0 / UIScreen.main.scale`（`ChatListItem:1129`、`TabBarNode:17`） | **建议新增令牌** | 新增 `Tokens.Layout.hairline`（或视图层按 `@Environment(\.displayScale)` 取 `1 / displayScale`），配合列表左缩进显著提升课程列表精致度。 |
| **尚未 Token 化：长按防误触与触觉** | 课文句行 `minimumPressDuration = 0.2`（`LessonSentenceText.swift:112`），未统一边缘保护与触觉等级 | 左边缘 `< 8pt` 忽略 + `beginDelay: 0.12s` + `0.20s` 蓄力动画（`ContextGesture:77,131,143`）；`impact(.veryLight)`（`ChatListNavigationBar:702`） | **建议局部规范化** | 在查词长按手势上增加左边缘 `8pt` 避让与极轻触觉反馈，减少误触系统返回并提升查词手势确认感。 |

---

## 推荐的渐进式落地优先级（供后续规划参考）

1. **P0（低成本、高收益）**：评估并修正 `Tokens.Colors.textSecondary` 的浅/深色对比度，理顺与 `textTertiary` 的分工；将分散硬编码（如 `15pt` 圆角、`1pt` 分隔线、`minHeight: 50`）收口到 `Tokens`。
2. **P1（手感跃升）**：在 `Tokens.Motion` 中补充跟手追踪弹簧（`0.08s / 0.85`）与临界阻尼转场弹簧（`0.30s / 1.0`），优先在闪卡拖动与抽屉弹窗上 A/B 体验；课文长按查词补齐左边缘 `8pt` 保护与轻触觉。
3. **P2（视觉精致度试验）**：在课程列表与根底栏局部试验「物理 1px 缩进分隔线」「Material 半透明胶囊 + `accessibilityReduceTransparency` 降级」以及 Tab 图标 `0.24s` 轻压回弹，确认不损害 Speaker 清爽学习氛围后再推广。
