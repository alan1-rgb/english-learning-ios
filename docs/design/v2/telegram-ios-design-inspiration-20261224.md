# Telegram iOS 设计灵感与 Design Tokens 对照调研

- **调研日期**：2026-12-24
- **目标应用**：`english-learning-ios`（SwiftUI + iOS 16+，现行设计基线为 Speaker 实测令牌 `Core/DesignSystem/Tokens.swift`）
- **核心资料来源**：
  1. **官方源码**：`github.com/TelegramMessenger/Telegram-iOS`（稀疏检出 commit `4334a025cfdfcbf10ed5d98d5f07914797e7c19f`，覆盖 `TelegramPresentationData`、`Display`、`ComponentFlow`、`TabBarUI`、`ContextUI`、`ChatListUI`、`ItemListUI`、`AvatarNode`、`UndoUI` 及 `TelegramUI/Components` 下材质/TabBar/导航/长按 Morph 子模块）。
  2. **App Store 公开预览图**：Telegram Messenger iOS `v13.5.1`（发布于 2026-12-14，通过公开 iTunes Lookup `id=686449807` 获取），精选 5 张已落盘至 `docs/design/assets/`。
  3. **Figma 社区公开参考（已实测内部数据）**：社区文件 `1342906900898425723`（作者 Nursey，[Figma Community 链接](https://www.figma.com/community/file/1342906900898425723)，许可 `CC BY 4.0`，322 likes / 11.2k users）。**注**：该文件为非官方爱好者基于 Telegram 26/2（更新至 2026-05-04）临摹作品，已通过已登录 Figma 编辑器提取其内部 29 个页面、23 个组件分类（1231 个组件）、77 个 Variables（`Colors` 61 + `Kit` 16）及关键组件尺寸，详见第 6 章逐项对照；**凡与官方源码存在差异处，均以官方源码为准**。

---

## 0. 合规与借鉴边界声明

在引用 Telegram iOS 设计方案前，必须明确以下工程与法律边界：

1. **源码许可证现状**：`TelegramMessenger/Telegram-iOS` 仓库公开托管于 GitHub，但仓库根目录**未提供标准 SPDX `LICENSE` 或 `COPYING` 文件**（根目录仅在 `README.md` 提醒开发者“publish your code too in order to comply with the licences”，历史组件受 GPLv2/GPLv3 约束）。
2. **禁止项**：
   - 严禁复制、改写或直接移植 Telegram-iOS 中的任何 Swift / Objective-C / Metal 源码。
   - 严禁使用 Telegram 商标、纸飞机 Logo、内置壁纸图案或任何私有 UIKit API（例如 `UIView.AnimationOptions(rawValue: 7 << 16)`、`kCAMediaTimingFunctionSpring` 等非公开常量）。
3. **允许项（本文范围）**：
   - 提炼并借鉴其**视觉层级梯度、色值对比度策略、间距与圆角比例、弹簧阻尼物理参数、触觉分级与交互状态机思路**。
   - 在本 App 落地时，所有代码均须使用 SwiftUI / UIKit 公开 API 独立编写，并继续保留 Speaker 主蓝体系与英语学习场景自身的信息架构。

---

## 设计稿截图参考（公开官方来源）

以下 5 张预览图均来自 App Store 公开页面（Telegram Messenger iOS `v13.5.1`，抓取日期 2026-12-24，保存于 `docs/design/assets/`），分别覆盖浅色列表与液态玻璃底栏、深色群聊与录音交互、浅色聊天输入栏、深蓝着墨主题以及圆角分组卡片。

| 序号 | 预览图 | 场景与观察重点 | 公开出处 |
| :-: | :-: | :--- | :--- |
| 1 | ![Telegram iOS 浅色对话列表与悬浮玻璃底栏](assets/telegram-ios-chat-list-light.png) | **浅色对话列表（Day）**：展示顶部胶囊按钮、60pt 圆形头像与 Story 渐变环、置顶行 `#F7F7F7` 轻底衬、物理 1px 分割线、蓝/灰未读角标，以及底部悬浮液态玻璃胶囊 TabBar + 右侧独立圆形搜索玻璃钮。 | App Store `id=686449807` v13.5.1 预览图 #1 |
| 2 | ![Telegram iOS 深色群聊与语音录制态](assets/telegram-ios-chat-dark-voice.png) | **深色群聊（Night）+ 语音录制**：纯黑背景上 `#1D1D1D@0.9` 接收气泡与高饱和渐变发出气泡、顶部悬浮玻璃返回与标题胶囊、语音波形卡片，以及底部按住录音的扩散光晕与上滑锁定胶囊。 | App Store `id=686449807` v13.5.1 预览图 #2 |
| 3 | ![Telegram iOS 浅色私聊与玻璃输入栏](assets/telegram-ios-chat-light-composer.png) | **浅色私聊 + 底部输入栏**：半透明玻璃返回钮与居中标题胶囊、带小尾角的多图/文本消息气泡、底部独立圆形附件钮 + 胶囊输入框 + 语音钮的三段式玻璃组合。 | App Store `id=686449807` v13.5.1 预览图 #3 |
| 4 | ![Telegram iOS 深蓝着墨主题聊天](assets/telegram-ios-chat-dark-tinted.png) | **深蓝着墨（Night Tinted）**：全界面基于强调色 `#2EA6FF` 用 HSB 乘法统一着墨（深蓝灰背景 `#18232E`、卡片/顶栏 `#213040`、柔和蓝灰气泡），兼顾夜间护眼与品牌色温。 | App Store `id=686449807` v13.5.1 预览图 #4 |
| 5 | ![Telegram iOS 个人资料页分组卡片](assets/telegram-ios-profile-grouped-cards.png) | **资料页分组卡片与分段胶囊**：顶部圆形透明玻璃操作钮、圆角分组信息白卡（`blocksBackground` 灰底衬白卡）、横向胶囊分段切换器与紧贴 3 列媒体网格。 | App Store `id=686449807` v13.5.1 预览图 #6 |

> **关于 Figma 社区 UI Kit**：公开社区文件 `1342906900898425723`（作者 Nursey，基于 Telegram 26/2 临摹）可作为补充视觉速览参考，但因属非官方二次还原，其画布内个别间距与圆角值与正式版存在偏差；下文全部技术令牌均直接取自 `TelegramMessenger/Telegram-iOS` 官方源码并附精确路径与行号。

---

## 一、配色系统：浅色 / 深色 / 深蓝着墨色值梯度

Telegram iOS 内置三套核心基准主题：`Day / Day Classic`（浅色）、`Night`（纯黑 OLED 深色）与 `Night Tinted`（强调色着墨深色）。其最大设计亮点在于**清晰的表面亮度阶梯**与**基于 HSB/亮度的自动对比度保护**。

### 1.1 浅色主题（Default Day / Day Classic）色值梯度

出处：`submodules/TelegramPresentationData/Sources/DefaultDayPresentationTheme.swift`

| 语义层级 | 令牌用途 | 色值（HEX / Alpha） | 源码出处 |
| :--- | :--- | :--- | :--- |
| **品牌强调色** | 默认主蓝 `defaultDayAccentColor` | `#0088FF` | `DefaultDayPresentationTheme.swift:56` |
| **画布层 L0** | 列表/对话纯白底 `plainBackgroundColor` | `#FFFFFF` | `DefaultDayPresentationTheme.swift:475, 540` |
| **画布层 L0-Grouped** | 分组页灰底 `blocksBackgroundColor` | `#EFEFF4` | `DefaultDayPresentationTheme.swift:473-474` |
| **表面层 L1** | 分组卡片白底 `itemBlocksBackgroundColor` | `#FFFFFF` | `DefaultDayPresentationTheme.swift:484-485` |
| **表面层 L1-Pinned** | 置顶对话轻灰底 `pinnedItemBackgroundColor` | `#F7F7F7` | `DefaultDayPresentationTheme.swift:543` |
| **交互态 Highlight** | 列表按压高亮 `itemHighlightedBackgroundColor` | `#E5E5EA` | `DefaultDayPresentationTheme.swift:486, 544` |
| **交互态 Selected** | 列表选中淡蓝底 `itemSelectedBackgroundColor` | `#E9F0FA` | `DefaultDayPresentationTheme.swift:546` |
| **导航/底栏玻璃底** | 模糊背景叠色 `blurredBackgroundColor` | `#F2F2F2` @ `90%` | `DefaultDayPresentationTheme.swift:419, 434` |
| **搜索框/分段底** | 半透明浅灰填色 `inputFillColor` / `segmentedBackgroundColor` | `#000000` @ `6%` | `DefaultDayPresentationTheme.swift:425, 448` |
| **分割线** | 导航栏/列表/对话分割线 `separatorColor` | `#C8C7CC`（TabBar 为 `#B2B2B2`） | `DefaultDayPresentationTheme.swift:421, 435, 487, 541` |
| **文字梯度 T1（主文）** | 标题与正文 `itemPrimaryTextColor` | `#000000` | `DefaultDayPresentationTheme.swift:415, 477, 547` |
| **文字梯度 T2（次文）** | 副标题/时间/消息预览 `itemSecondaryTextColor` | `#8E8E93`（导航副标 `#787878`） | `DefaultDayPresentationTheme.swift:416, 478, 549, 551` |
| **文字梯度 T3（分组头）** | 分组标题与注释 `sectionHeaderTextColor` / `freeTextColor` | `#6D6D72` | `DefaultDayPresentationTheme.swift:490-491, 568` |
| **文字梯度 T4（弱图标/占位）** | 箭头 `#BAB9BE`、静音 `#A7A7AD`、占位符 `#C8C8CE`、Tab 未选 `#959595` | `#959595` ~ `#C8C8CE` | `DefaultDayPresentationTheme.swift:436, 483, 489, 558` |
| **语义色** | 破坏/红点 `#FF3B30`；成功/开关开 `#35C759` / `#26972C`；警告 `#FF9500`；在线绿 `#4CC91F` | 见左 | `DefaultDayPresentationTheme.swift:422, 467, 482, 493, 502, 574` |
| **聊天气泡** | 接收白 `#FFFFFF`（按压 `#D9F4FF`）；发出经典绿 `#E1FFC7`（按压 `#BAFF93`），Day 蓝渐变由强调色 HSB 派生 | 见左 | `DefaultDayPresentationTheme.swift:78, 96, 591-592, 646-647` |
| **长按菜单 ContextMenu** | 遮罩 `#000A26@20%`；卡片 `#F9F9F9@78%`；分割线 `#3C3C43@20%`；次文 `#000000@50%` | 见左 | `DefaultDayPresentationTheme.swift:1043-1052` |

### 1.2 深色主题（Night 纯黑 OLED）色值梯度

出处：`submodules/TelegramPresentationData/Sources/DefaultDarkPresentationTheme.swift`

深色模式构建了清晰的 **6 级暗灰海拔梯度**，确保 OLED 纯黑底上的卡片、弹窗与按压态层层分明：

| 海拔层级 | 用途 | 色值（HEX / Alpha） | 源码出处 |
| :--- | :--- | :--- | :--- |
| **L0 底层纯黑** | 主画布 `blocksBackgroundColor` / `plainBackgroundColor` / `chatList.backgroundColor` | `#000000` | `DefaultDarkPresentationTheme.swift:417, 419, 484` |
| **L0.5 列表按压/输入槽** | 列表按压 `#121212`、行内输入框 `#0F0F0F`、底部按钮板 `#141414@85%` | `#0F0F0F` ~ `#141414` | `DefaultDarkPresentationTheme.swift:474, 488, 716` |
| **L1 分组卡片/置顶/弹窗底** | `itemBlocksBackgroundColor` / `modalBlocksBackgroundColor` / `pinnedItemBackgroundColor` | `#1C1C1D` | `DefaultDarkPresentationTheme.swift:418, 428, 487, 750` |
| **L1.5 导航栏/接收气泡** | `blurredBackgroundColor`、`incoming.bubble.fill` | `#1D1D1D` @ `90%` | `DefaultDarkPresentationTheme.swift:349, 524, 530` |
| **L2 悬浮菜单/搜索槽** | `contextMenu.backgroundColor` `#252525@78%`；搜索栏 `#272728` | `#252525` ~ `#272728` | `DefaultDarkPresentationTheme.swift:456, 509, 772` |
| **L3 模态分组卡片/高亮态** | `itemModalBlocksBackgroundColor` `#2C2C2E`；按压高亮 `#313135`；开关关轨 `#39393D` | `#2C2C2E` ~ `#39393D` | `DefaultDarkPresentationTheme.swift:409, 429-430` |
| **分割线** | 统一半透明暖灰 `separatorColor` | `#545458` @ `55%` | `DefaultDarkPresentationTheme.swift:351, 365, 431, 485` |
| **文字梯度** | 主文 `#FFFFFF`；次文 `#98989E`（对话预览 `#8D8E93`）；禁用 `#8F8F8F`；导航/气泡次文 `#FFFFFF@50%`；占位 `#4D4D4D`；箭头 `#FFFFFF@28%` | 见左 | `DefaultDarkPresentationTheme.swift:345-346, 421-427, 433, 493` |
| **强调与语义色** | 彩色夜间主蓝 `#3E88F7`；发出气泡蓝渐变 `#61BCF9 → #0088FF`（或紫蓝渐变 `#A256BF → #9047FF → #0771FF`）；错误红降饱和 `#EB5545`（非刺眼 `#FF3B30`）；开关绿 `#67CE67`；成功 `#28B772` | 见左 | `DefaultDarkPresentationTheme.swift:7, 60-64, 411, 425-426, 568` |
| **ContextMenu 遮罩** | 背景压暗 `dimColor` | `#000000` @ `60%` | `DefaultDarkPresentationTheme.swift:771` |

### 1.3 深蓝着墨主题（Night Tinted）算法派生体系

出处：`submodules/TelegramPresentationData/Sources/DefaultDarkTintedPresentationTheme.swift:6, 531-555`

Telegram 并不手工维护几十张深色皮肤表，而是以单一强调色（默认 `defaultDarkTintedAccentColor = #2EA6FF`）通过 **HSB 乘数公式** 自动派生整套和谐的低饱和深色阶梯：

| 派生角色 | 源码 HSB 乘数公式（基于 `#2EA6FF`） | 换算实得 HEX | 源码行号 |
| :--- | :--- | :--- | :--- |
| 底层画布 `additionalBackgroundColor` | `H×1.024, S×0.573, B×0.18` | `#18232E` | `L533` |
| 卡片/导航/Tab 底 `mainBackgroundColor` | `H×1.024, S×0.585, B×0.25` | `#213040`（毛玻璃 `@90%`） | `L531, L575` |
| 按压高亮 `mainSelectionColor` | `H×1.030, S×0.585, B×0.12` | `#10171F` | `L532` |
| 分割线 `mainSeparatorColor` | `H×1.033, S×0.426, B×0.34` | `#384657` | `L534` |
| 次要文字基底 `mainSecondaryTextColor` | `H×0.956, S×0.170, B×1.00` 再 `@50%` | `#DBF5FF` @ `50%` | `L537, L636` |
| 分组头文字 `mainFreeTextColor` | `H×1.019, S×0.097, B×0.56` | `#83898F` | `L538` |
| 输入框内底 `inputBackgroundColor` | `H×1.020, S×0.609, B×0.15` | `#131D26` | `L554` |
| 破坏/错误色 | 柔和珊瑚红（避免暗底荧光刺眼） | `#FF6767` / `#EF5B5B` | `L563, L640` |

### 1.4 配色自适应保护机制（高价值工程技巧）

- **高亮强调色自动压暗**：浅色主题中若 `accentColor.lightness > 0.705`，自动将亮度钳制为 `min(B, 0.60)` 且饱和度 `×1.1`（`DefaultDayPresentationTheme.swift:106-109`）；深色主题中非单色强调色强制亮度下限 `max(B, 0.55)`（`DefaultDarkPresentationTheme.swift:93-95`）。
- **气泡前景反色阈值**：浅色气泡平均亮度 `> 0.705` 用黑字 `#000000`，否则用白字 `#FFFFFF` + 次文 `#FFFFFF@65%`（`DefaultDayPresentationTheme.swift:186, 230-231`）；深色气泡阈值 `> 0.735` 自动切黑字（`DefaultDarkPresentationTheme.swift:162-174`）。
- **深色降刺眼语义红**：浅色用 `#FF3B30`，深色 OLED 改为柔和 `#EB5545`，Tinted 深蓝改为 `#FF6767`，避免纯红在暗底上产生色散眩光。

---

## 二、布局令牌：行高、头像、圆角、间距与导航/Tab 材质

### 2.1 对话列表行高、头像与字号阶梯

出处：`submodules/ChatListUI/Sources/Node/ChatListItem.swift`、`submodules/ItemListUI/Sources/ItemListItem.swift`

| 维度 | Telegram 实测值 | 动态缩放/计算规则 | 源码出处 |
| :--- | :--- | :--- | :--- |
| **标准字号基准** | `17.0pt`（7 档：`14 / 15 / 16 / 17 / 19 / 23 / 26pt`） | 副标签 7 档：`11 / 12 / 13 / 14 / 16 / 20 / 23pt`；分组头 `floor(base × 13 / 17)` ≈ `13pt` | `ItemListItem.swift:172-212` |
| **对话标题字号** | `16.0pt Semibold`（基准 17pt 时） | `floor(itemListBaseFontSize * 16 / 17)` | `ChatListItem.swift:2601` |
| **对话预览字号** | `15.0pt Regular`（基准 17pt 时） | `floor(itemListBaseFontSize * 15 / 17)` | `ChatListItem.swift:2602` |
| **标准头像直径** | **`60.0pt`**（常规对话行） | `min(60.0, floor(baseDisplaySize * 60 / 17))`；缩略头像 `40.0pt`；侧栏内联 `18.0pt`；首字母字号 `floor(d * 26 / 60)` ≈ `26pt` | `ChatListItem.swift:527, 2294-2304, 2874-2882` |
| **对话行左内容缩进** | **`84.0pt`**（`24.0 + 60.0`）+ 安全区 | 缩略模式 `17.0 + 40.0 = 57.0pt`；侧栏列表内容边距 `18.0pt`（内含 12pt 高亮板内距） | `ChatListItem.swift:529, 2880, 2892, 2902` |
| **对话行高** | **≈ `76pt`**（基准 17pt 下：`17 - 21 + titleH + 3×lineH - 1 - 3`） | 非固定死高度，按字体高度动态结算；紧凑侧栏模式按 `titleH + lineH × (1...2) + 24.0`；上下基准留白 `floor(base * 8 / 17)` ≈ `8pt` | `ChatListItem.swift:4457-4477` |
| **未读角标直径** | `22.0pt`（定时角标 `24.0pt`） | 胶囊圆角 `height * 0.5`；Tab 角标字体 `12pt Medium`，上下内距 `2pt`、左右 `4pt` | `ChatListItem.swift:2897-2898`；`TabBarComponent.swift:334, 357-359` |
| **分割线厚度** | 物理 1 像素 **`1.0 / UIScreen.main.scale`**（@3x 为 `0.333pt`） | 非置顶行左缩进与正文左缘对齐，最后一条置顶行通栏展示 | `ChatListItem.swift:586, 1129` |

### 2.2 圆角与间距令牌

| 组件/场景 | 实测圆角 / 间距 | 源码出处 |
| :--- | :--- | :--- |
| **聊天气泡圆角** | 主圆角 `mainRadius = 16pt`；连续同人消息合并辅角 `auxiliaryRadius = 8pt`；完整尾角门槛 `minRadiusForFullTailCorner = 14pt`；气泡描边 `1.0pt` | `PresentationThemeSettings.swift:579, 594-595`；`ChatMessageBubbleImages.swift:29, 442-443, 467` |
| **分组列表区段间距** | 段顶/段底外距 `22.0pt`；首行顶距 `UIScreenPixel + 16.0pt` | `ItemListItem.swift:84, 90, 119` |
| **长按菜单圆角** | 传统态 `14.0pt`；新版液态玻璃容器 **`min(30.0, size.height * 0.5)`**；菜单项悬浮高亮胶囊 `min(20.0, height * 0.5)`；最小宽度 `250.0pt`（宽屏至少 `constrainedWidth / 3`）；分组分割条高 `8.0pt` | `ContextActionsContainerNode.swift:89, 184, 191, 213`；`ContextControllerActionsStackNode.swift:1156, 1613`；`ContextControllerExtractedPresentationNode.swift:329` |
| **撤销提示条（Undo）** | 面板圆角 **`25.0pt`**；图标 `24×24pt` / 缩略图 `34×34pt` / 多头像 `28×28pt` | `UndoOverlayControllerNode.swift:186, 475, 1394, 1577` |
| **悬浮按钮/胶囊** | 全部采用真胶囊 `cornerRadius = height * 0.5`；关闭/搜索独立圆钮 `48×48pt` | `TabBarComponent.swift:186, 254, 290, 309` |

### 2.3 导航栏、TabBar 与现代液态玻璃 / 边缘模糊材质

Telegram iOS 13.x 已从早期的传统半透明条全面演进为**双层材质架构**（新系统启用原生 `UIGlassEffect` + 边缘渐进模糊 `EdgeEffect`，低版本/低性能设备优雅回退 `UIBlurEffect`）。

1. **悬浮胶囊 TabBar 尺寸规范**（`submodules/TelegramUI/Components/TabBarLayout/Sources/TabBarItemsLayout.swift` & `TabBarComponent.swift`）：
   - 系统悬浮胶囊总厚：`tabBarSystemBarThickness = 62.0pt`（`TabBarItemsLayout.swift:84`）。
   - 内部单 Tab 选中态胶囊厚度：`tabBarSystemItemThickness = 54.0pt`（`L86`），四周统一内边距 `tabBarInnerInset = 4.0pt`（`L14`，即 `54 + 4×2 = 62pt`）。
   - 紧凑型/侧边布局：单项长 `56.0pt`（`L12`）、紧凑厚 `40.0pt`（`L16`）。
   - 横向外边距自适应：当 Tab 数 `> 4` 时侧边距收紧至 `15.0pt`，`≤ 4` 时为 `24.0pt`；`≤ 3` 且无附件钮时固定间距 `32.0pt`，否则等分弹性排版并加 `12.0pt` 内边距（`L108-111`）。
   - 胶囊最大宽度上限 `min(500.0, availableSize.width)`（`TabBarComponent.swift:886`）；右侧独立圆形搜索钮为 `48×48pt`、与主胶囊间距 `8.0pt`（`L176, L254`）。
   - 选中指示器使用 `LiquidLensView` 玻璃透镜滑动高亮（`L607`），视觉上参见截图 #1。

2. **玻璃材质着墨策略**（`submodules/TelegramUI/Components/GlassBackgroundComponent/Sources/GlassBackgroundComponent.swift`）：
   - **常规玻璃（`.regular`）**：默认浅色叠 `UIColor(white: 1.0, alpha: 0.10)`，深色叠 `UIColor(white: 1.0, alpha: 0.025)`（`L338`）；无着墨态直接使用系统 `UIGlassEffect(style: .regular)`（`L317-319`）。
   - **通透玻璃（`.clear`）**：深色模式补一层 `UIColor(white: 0.0, alpha: 0.28)` 压底以保证白字可读，浅色不叠暗层（`L344`）。
   - **跨状态无缝混色**：`TintColor.blended(from:to:fraction:isDark:)` 在 RGBA 空间线性插值玻璃着墨色（`L350-367`），防止导航展开或滚动变色时材质跳变。
   - **旧系统回退**：ContextMenu 使用 `UIBlurEffect(style: .systemMaterialLight / .systemMaterialDark)`（`ContextActionsContainerNode.swift:201-203`），Undo 条使用 `UIBlurEffect(style: .dark)`（`UndoOverlayControllerNode.swift:1581`），传统导航栏使用 `#F2F2F2@90%` / `#1D1D1D@90%` 叠层模糊。

3. **滚动边缘渐进模糊 `EdgeEffect`**（`submodules/TelegramUI/Components/EdgeEffect/Sources/EdgeEffect.swift`）：
   - 顶部导航栏与底部悬浮 TabBar 下方不再画生硬的实色遮挡条，而是用 `EdgeEffectView` 生成渐变遮罩 + 可变模糊 `VariableBlurView`（默认 `blurRadius: 1.0`、`alpha: 0.75`，支持自定义 `GradientStop` 控制由外向内的透明度衰减，`L23-29, L63-92`），让列表内容像浸入水面一样柔和隐没于悬浮玻璃控件后方。

---

## 三、动画系统：弹簧参数、转场时长/曲线与长按 Morph

Telegram iOS 丝滑手感的核心并非“炫技特效”，而是**全站统一物理弹簧模型 + 速度连续可中断 + 微交互短时长收敛**。

### 3.1 物理弹簧参数总表

| 场景 | 弹簧模型与精确参数 | 物理表现与换算 | 源码出处 |
| :--- | :--- | :--- | :--- |
| **点击 Push / Pop 导航转场** | `NavigationTransitionSpring.noninteractive`：`dampingRatio = 1.0`, `response = 0.30s` | **临界阻尼（零过冲）**，$\omega = 2\pi / 0.30 \approx 20.94$，等价 `stiffness ≈ 438.6`、`damping ≈ 41.89`（mass=1），约 `0.32s` 到达 99% | `Display/Source/NavigationTransitionSpring.swift:29, 36-43` |
| **侧滑返回松手续滑** | `NavigationTransitionSpring.interactive`：`dampingRatio = 0.85`, `response = 0.30s` | 轻微欠阻尼、**继承松手瞬间手指速度**，等价 `stiffness ≈ 438.6`、`damping ≈ 35.6` | `Display/Source/NavigationTransitionSpring.swift:31` |
| **拖拽跟手追踪** | `NavigationTransitionSpring.tracking`：`dampingRatio = 0.85`, `response = 0.08s` | 极快响应（80ms），手指拖动时消除生硬卡顿又几乎零延迟 | `Display/Source/NavigationTransitionSpring.swift:33` |
| **TabBar 液态胶囊切页** | `ComponentTransition.spring(duration: 0.40)` | 系统弹性曲线驱动透镜平滑滑移与轻幅形变 | `TabBarComponent.swift:728, 776, 788, 803` |
| **长按菜单提取与弹出** | `animateSpring(duration: 0.42, damping: 104.0, initialVelocity: 0.0)` | 高刚度大阻尼快速到位、极轻微收尾弹性 | `ContextControllerExtractedPresentationNode.swift:1656-1657, 1757-1765` |
| **长按菜单内二级切换/尺寸变化** | 单级更新 `0.30s .spring`；多级堆栈切换或取消回弹 `0.45s .spring` | 根据层级复杂度区分 0.30s 与 0.45s 两档时长 | `ContextControllerActionsStackNode.swift:920, 1588, 1985, 2045, 2069` |
| **通用自定义弹性布局** | `customSpring(mass: 5.0, stiffness: 900.0, damping, initialVelocity)`；`bounceParameters`: `duration × 1.25, damping: 88.0, stiffness: 750.0` | 高质量大刚度曲线，按 `settlingDuration` 归一化采样并做 32 槽位缓存 | `ContainedViewLayoutTransition.swift:49, 98-107, 235-237` |
| **列表左滑操作回弹** | `ItemListRevealSpring`: 默认 `response = 0.50s, damping = 1.0` | 解析解阻尼振子，静止门槛 `abs(dx)<0.001 && abs(v)<0.01` | `ItemListRevealMotion.swift:9-12, 23-38` |

### 3.2 转场时长与曲线梯度矩阵

出处：`ComponentFlow/Source/Base/Transition.swift`、`Display/Source/ContainedViewLayoutTransition.swift`、`Display/Source/NavigationSpringCurve.swift`

| 梯度 | 时长 | 曲线 | 典型用途 | 源码出处 |
| :--- | :--- | :--- | :--- | :--- |
| **极速显隐** | `0.05s ~ 0.12s` | `easeInOut` / 线性 Alpha | 菜单初始淡入 `0.05s`、Portal 跨层交接 `0.10s`、Undo 倒计时数字切换 `0.12s` | `ContextControllerExtractedPresentationNode.swift:1701, 1855`；`UndoOverlayControllerNode.swift:1763` |
| **微反馈态** | `0.15s ~ 0.20s` | `easeInOut` | 选中高亮进入 `0.16s` / 退出 `0.20s`、反应预览淡出 `0.20s`、按钮透明度恢复 `0.20s` | `ContextControllerActionsStackNode.swift:1160, 1208, 1220`；`UndoOverlayControllerNode.swift:1663` |
| **常规状态切换** | `0.25s` | `easeInOut` | TabBar 搜索框展开透明度、反应条相交避让、常规控件显现 | `TabBarComponent.swift:184, 897`；`ContextControllerExtractedPresentationNode.swift:640` |
| **标准位移/滑入** | `0.30s` | `.spring` 或 `slide` 贝塞尔 **`cubic-bezier(0.33, 0.52, 0.25, 0.99)`** | 导航推入、菜单动态增高、面板滑入（前段快启后段长减速） | `Transition.swift:174-176`；`ContainedViewLayoutTransition.swift:52-54` |
| **空间展开/收起** | `0.40s ~ 0.50s` | `.spring` / `animateSpring` | Tab 胶囊形变 `0.40s`、长按菜单提取 `0.42s`、二级菜单切换 `0.45s`、反应飞出 `0.50s` | `ContextControllerExtractedPresentationNode.swift:1656, 2383`；`TabBarComponent.swift:728` |

> **关键工程细节——避免重复帧抖动与速度连续性**：
> - `ContainedViewLayoutTransition.swift:12-42` 专门指出：不要用派生的 `CALayer.frame` 判断是否需要开启动画（浮点舍入误差如 `7/3` 会导致每帧误判重启动画引发画面抖动），应直接比对底层存储属性 `position` 与 `bounds`。
> - `NavigationSpringCurve.swift:15, 83-85` 采用统一动画时钟与 `retargeted(at:to:spring:)`，手势中途反向或打断时**直接沿用当前帧位置与瞬时速度**重新解算弹簧，绝不重置速度为 0；收敛静止门槛精确到 `abs(value - target) < 0.0005 && abs(velocity) < 0.005`（约 1/5 pt）。

### 3.3 长按 Morph 机制深度拆解

出处：`submodules/TelegramUI/Components/ContextControllerImpl/Sources/ContextControllerExtractedPresentationNode.swift`、`ContextControllerActionsStackNode.swift`、`NavigationExpansionTransition/Sources/ExpansionChoreography.swift`

Telegram 的长按上下文菜单（消息气泡、对话行、导航按钮）之所以没有普通 `contextMenu` 的“瞬间弹窗割裂感”，在于其 **4 阶段无缝 Morph 管线**：

1. **提取与比例同步（Scale Compensation）**：
   - 当源视图位于缩放容器（如 Sheet 内部）时，提取到全屏 Overlay 窗口前先检测视觉宽度比 `detectedScale = visualWidth / modeledWidth`，将其同步为 `CATransform3DMakeScale(detectedScale, detectedScale, 1.0)`，杜绝提取瞬间“突然弹大回 1:1”的视觉跳帧（`ContextControllerExtractedPresentationNode.swift:811-821`）。
2. **Portal 跨层无缝交接（Zero-Seam Crossfade）**：
   - 在源树包装层（Chrome 之下）与 Overlay 克隆层（Chrome 之上）之间做重叠交接：目标克隆提前开始淡入，源包装延迟 `0.12 × duration` 淡出，单次淡变 `0.10s`，保证任何一帧都不会出现源与克隆同时半透明镂空的闪烁缝隙（`L1698-1713`）。
3. **锚点液态形变（Liquid Morph）**：
   - 支持 Morph 的按钮/卡片直接共享源视图的顶边或底边轮廓 `UIBezierPath(roundedRect: sourceRect, cornerRadius: ...)`，由源圆角平滑形变为菜单容器圆角 `min(30.0, height * 0.5)`，同时所有附件节点 `alpha: 0 → 1` 协同跟进（`L1006-1065`、`ContextControllerActionsStackNode.swift:1613, 2349-2356`）。
   - 位移与缩放使用 `duration = 0.42s, damping = 104.0` 的 `additive` 弹簧叠加动画（`L1656-1657, 1757-1863`），背景同步叠暗 `#000A26@20%`（浅色）或 `#000000@60%`（深色）并施加原生玻璃模糊半径 `glassBlurRadius`。
4. **菜单内手势连续性**：
   - 弹出后手指无需抬起即可继续滑选菜单项（高亮胶囊 `0.16s` 跟随）；进入二级子菜单后，在菜单卡片上向右滑动超过卡片宽度的 **`20%`（`transitionFraction > 0.2`）** 即可交互式返回上一级菜单，不足则 `0.45s .spring` 回弹（`ContextControllerActionsStackNode.swift:1574-1589`）。

---

## 四、交互模式：手势仲裁、列表滑操、触觉分级与撤销机制

### 4.1 全屏/边缘返回手势仲裁机制

出处：`submodules/Display/Source/InteractiveTransitionGestureRecognizer.swift`

- **边缘区定义**：默认 `edgeWidth = .constant(16.0)`（也支持按屏宽比例带上下限），`maximumNumberOfTouches = 1`，`delaysTouchesBegan = false`（零延迟不吞点击，`L105-135`）。
- **防误触与方向锁定**：
  - 普通区域横向拖动 `minimumCenterMovement = 2.0pt` 即可触发；但对于导航标题、按钮等容忍轻微手指漂移的控件，可通过 `InteractiveTransitionGestureRecognizerTapTarget` 提高最小位移阈值，让轻微手抖仍识别为点击而非返回（`L44-59, L115, L164`）。
  - 下拉关闭方向（`.down`）在总移动超过 **`10.0pt`** 后强制锁死主导轴；若横向位移 `> 2.0pt` 且大于纵向 2 倍则立即 fail 让权（`L190-200`）。
- **三级横向手势让权协议**：沿着 `hitTest` 命中视图向上遍历父链，返回 `.none`（允许全屏返回）、`.some`（保留 `leftEdge/rightEdge` 边缘返回，但把屏幕中央让给横向滚动列表或滑块）、`.strict`（彻底禁用返回，例如全屏画板/滑杆拖动中，`L5-42, L83-103`）。

### 4.2 列表左右滑操作力学（Reveal Options）

出处：`submodules/ItemListUI/Sources/ItemListRevealMotion.swift`

- **几何令牌**：单个操作按钮基准宽 `50.0pt`，按钮间距 `10.0pt`，边缘距 `10.0pt`（`L47-49`）。
- **两段式滑动阈值**（支持“浅滑展开点选”与“深滑直触主操作”）：
  - **确认阈值 `confirmationDistance`**：非破坏性操作为 `min(width, max(openDistance + 20, width * 0.525))`；破坏性操作（删除）故意拉高至 `max(openDistance, width - 29)` 防止误删（`L59-61`）。
  - **武装阈值 `armedDistance`**：非破坏性达到 `max(confirmationDistance, width * 0.75)` 进入“松手即执行”武装态（`L65-67`）。
- **惯性与阻力曲线**：大屏（`width ≥ 414pt`）边缘缓冲带 `90pt`（375pt 屏为 `75pt`，更窄为 `50pt`），速度影响因子 `abs(velocity) / 2500` 钳位在 `[0.50, 0.75]`（小屏 `[0.66, 0.80]`），超拉阻尼采用 `0.7` 次幂非线性压缩（`L69-76`）。

### 4.3 触觉反馈精细分级与预热

出处：`submodules/Display/Source/HapticFeedback.swift`

Telegram 绝不把 `UIImpactFeedbackGenerator(.medium)` 一刀切到底，而是建立 **11 种触觉语义** + **延迟释放/提前预热**：

| 触觉类型 | 对应 API 与强度 | 典型使用场景 | 源码出处 |
| :--- | :--- | :--- | :--- |
| `tap()` | `UISelectionFeedbackGenerator.selectionChanged()` | 滚动选项切换、标签/分段点选、列表项轻触 | `HapticFeedback.swift:21-39` |
| `veryLight` / `click05` | `UIImpactFeedbackGenerator` @ **`intensity: 0.3`** | 极轻机械咔哒声（如滑块刻度、微小对齐吸附） | `HapticFeedback.swift:73-78` |
| `click06` | `UIImpactFeedbackGenerator` @ **`intensity: 0.4`** | 稍明确但克制的确认点击（如折叠/展开触发） | `HapticFeedback.swift:75-76` |
| `light` / `soft` | `.light` / `.soft` | Tab 切换、长按预备提示、气泡反应点赞 | `HapticFeedback.swift:48-55` |
| `medium` / `rigid(intensity)` | `.medium` / `.rigid`（可传自定义强度） | 列表深滑进入“武装态”、长按菜单弹出、录音锁定 | `HapticFeedback.swift:50, 56, 79-84` |
| `heavy` | `.heavy` | 破坏性确认、关键边界碰撞 | `HapticFeedback.swift:52` |
| `success()` / `error()` | `UINotificationFeedbackGenerator`（`.success` / `.error`） | 完成同步/验证通过、校验失败/网络错误 | `HapticFeedback.swift:93-113` |

> **工程细节**：每次手势进入前主动调用 `prepareTap()` / `prepareImpact(_:)` 预热 Taptic Engine 消除延迟；并且 `deinit` 中将 `HapticFeedbackImpl` 延迟 `1.0s` 释放，防止触发瞬间对象销毁导致震动被系统截断（`L65-67, L134-143`）。

### 4.4 底部可撤销 Toast（Undo Overlay）与语音录音手势

- **底部撤销条（`UndoOverlayControllerNode.swift`）**：
  - 悬浮大圆角深色毛玻璃条（`cornerRadius = 25.0pt`，`L1577-1581`），**无交互通知默认展示 `3s`，带撤销按钮的破坏性操作（如删除/归档）默认展示 `5s`**（`L272, L1153`），内置圆环倒计时 + 数字 `0.12s` 淡入刷新（`L1763`）。
  - 哲学：用“立即执行 + 5 秒可撤销”替代繁琐的二次确认 Alert，显著降低高频列表操作的心理摩擦。
- **语音录制手势闭环**（见截图 #2 `telegram-ios-chat-dark-voice.png`）：
  - 按住右下角麦克风按钮弹出声波光晕 + 底部滑轨提示 `← Slide to cancel`；上滑进入独立悬浮玻璃锁头胶囊即可松手继续录音，松手即发送，左滑超阈值取消并触发轻触觉反馈。
- **对话列表下拉归档**：顶部下拉隐藏归档文件夹（`ChatListNode.swift:123, 1473, 2232`），兼顾“零 clutter 首页”与“随时单手直达低频内容”。

---

## 五、本 App 现有 Design Tokens 逐项对照与演进建议

以下逐项对比 Telegram iOS 实测值与本 App 当前基线（`Core/DesignSystem/Tokens.swift`、`App/RootTabView.swift`、`Core/DesignSystem/AppCardStyle.swift`、`AppButtonStyle.swift`、`AppToggleStyle.swift`、`Features/Chat/ChatCompactLayout.swift`），给出面向英语学习场景的务实建议。

### 5.1 配色令牌对照（Telegram 值 vs 本 App 现值 vs 建议）

| 令牌项 | Telegram iOS 实测值 | 本 App 现值（出处） | 评估与建议 |
| :--- | :--- | :--- | :--- |
| **主强调色 Primary** | 浅 `#0088FF`；深 `#3E88F7` / Tinted `#2EA6FF` | 浅/深均为 `#007AFF`（`Tokens.swift:12`） | **建议微调深色态**：浅色保持 Speaker `#007AFF`（系统蓝识别度好）；深色建议提亮至 `#3E88F7` 或 `#2E90FF`（高对比、避免深底 `#131313` 上偏暗发闷）。 |
| **页面主背景 Background** | 浅纯白 `#FFFFFF` / 分组 `#EFEFF4`；深纯黑 `#000000` / Tinted `#18232E` | 浅 `#FFFFFF`；深 `#131313`（`Tokens.swift:13`） | **建议补齐分组底色令牌**：保留 `background`（浅 `#FFFFFF` / 深 `#131313` 或 OLED 选配 `#000000`），新增 `groupedBackground`（浅 `#F2F2F7` 或 `#EFEFF4` / 深 `#000000`），解决设置页/我的页与普通页缺乏底衬层次的问题。 |
| **卡片表面 Card / Surface** | 浅 `#FFFFFF`（置顶 `#F7F7F7`）；深 L1 `#1C1C1D` / 模态 L3 `#2C2C2E` | 浅 `#F8F8F8`；深 `#262626`（`Tokens.swift:14`） | **保留并增补二级表面**：`card` 保持现状兼容 Speaker；新增 `elevatedSurface`（浅 `#FFFFFF` / 深 `#2C2C2E`）用于 Sheet 弹窗、查词浮层与悬浮菜单，拉开 L1 与 L2 海拔。 |
| **强调浅底 SurfaceBlue** | 浅列表选中 `#E9F0FA` / 反应底 `accent@10%` | 浅 `#E6F2FF`；深 `#00254D`（`Tokens.swift:15`） | **保留**：`#E6F2FF` / `#00254D` 在胶囊选中态与图标块（`ChatIconTile`）上辨识度清晰，无需改动。 |
| **主文字 TextPrimary** | 浅 `#000000`；深 `#FFFFFF` | 浅 `#131313`；深 `#FFFFFF`（`Tokens.swift:16`） | **保留**：`#131313` 比纯黑略柔和，阅读英文长课文更舒适。 |
| **次要文字 TextSecondary（高优修复）** | 浅 `#8E8E93`（分组头 `#6D6D72`）；深 `#98989E` / `#8D8E93`（气泡 `#FFFFFF@50%`） | 浅 `#D7D7D7`；深 `#4C4C4C`（`Tokens.swift:17`） | **强烈建议升级（P0）**：本 App 现值在白底 `#FFFFFF` 上 `#D7D7D7` 对比度仅约 `1.44:1`、深底 `#131313` 上 `#4C4C4C` 仅约 `2.2:1`，远低于 WCAG AA（`4.5:1`），已迫使 `ChatCompactLayout` 与 `CapsuleTabBar` 改用 `textPrimary.opacity(0.62~0.65)` 绕行。建议新增语义令牌 `textMuted`（浅 `#6D6D72` / 深 `#98989E`，对比度均 `> 5:1`）逐步取代 `textSecondary` 在正副文案中的使用，或按设计评审直接修正 `textSecondary`（保留旧色仅作禁用/极弱占位）。 |
| **第三级文字 TextTertiary** | 浅占位 `#C8C8CE` / 图标 `#959595`；深 `#4D4D4D` / `#8F8F8F` | Asset `TextTertiary`：浅 `#68736A` / 深 `#94A598`（`Tokens.swift:29`） | **建议收归中性灰**：当前 `TextTertiary` 遗留绿色相（偏冷绿灰），与 Speaker 蓝灰体系略有色偏；建议统一到中性灰（浅 `#8E8E93` / 深 `#8D8E93`）并消除 Asset Catalog 分散定义。 |
| **分割线/边框 Border** | 浅 `#C8C7CC`（物理 1px）；深 `#545458@55%` | 浅 `#F2F2F2`；深 `#393939`（`Tokens.swift:23`） | **建议区分描边与分割线**：`border`（浅 `#F2F2F2`）在浅灰卡片 `#F8F8F8` 上几乎不可见（`AppToggleStyle` 已不得不另派生 `textPrimary@14%` 绕行）。建议新增 `separator`（浅 `#C8C7CC@60%` / 深 `#545458@55%`，配合物理 1px 高度 `1 / displayScale`）。 |
| **语义成功/错误色** | 成功：浅 `#35C759` / 深 `#67CE67`；错误：浅 `#FF3B30` / 深 `#EB5545` | 成功 `#38AD49`；错误 `#D53F36`（浅深同值，`Tokens.swift:25-26`） | **建议拆分深色适配值**：浅色维持 Speaker `#38AD49` / `#D53F36`；深色可微调亮/降刺眼度至 `#4CD964`（或 `#48C762`）与 `#EB5545`，改善深底下的明度可读性。 |
| **遮罩与菜单浮层色** | 浅遮罩 `#000A26@20%`、卡 `#F9F9F9@78%`；深遮罩 `#000000@60%`、卡 `#252525@78%` | 仅 `playerControlsBackdrop = #131313@32%`（`Tokens.swift:21-22`） | **建议新增浮层令牌**：定义 `scrim`（浅 `#000A26@18%` / 深 `#000000@55%`）与 `floatingSurface`（结合 `.ultraThinMaterial`），统一查词弹窗、生词解释浮层与录音蒙层质感。 |

### 5.2 布局、圆角、排版与底栏对照

| 令牌项 | Telegram iOS 实测值 | 本 App 现值（出处） | 评估与建议 |
| :--- | :--- | :--- | :--- |
| **卡片圆角** | 分组卡圆角随系统演进；上下文菜单 `14pt`（新玻璃 `≤30pt`） | `Radius.card = 16pt`（`Tokens.swift:48`）；课程卡变体 `12pt`；按钮 `12pt` | **保留 `16pt`/`12pt`**，并新增 `Radius.floating = 24pt`（供 Undo/Toast 与查词弹出卡片使用），全站统一 `.continuous`（Squircle 连续曲率圆角，目前仅 `ChatIconTile` 显式用了 `.continuous`）。 |
| **气泡圆角** | 主角 `16pt`、连续辅角 `8pt`、尾角阈值 `14pt` | `Tokens.Radius.bubble = 18pt`；`ChatCompactLayout` 实际用 `20pt` + 尾角 `5pt`（`ChatCompactLayout.swift:16-18`） | **建议收敛一处真值**：目前 `Tokens.Radius.bubble = 18` 与 `ChatCompactLayout.bubbleCornerRadius = 20` 存在双份定义；建议合并为单一令牌（`18pt` 主角 + `6pt` 连续/尾角），并在同发言者连续消息间引入 Telegram 的 `auxiliaryRadius = 8pt` 分组紧凑视觉。 |
| **头像/图标块尺寸** | 列表主头像 `60pt`、缩略 `40pt`、内联 `18pt` | `ChatIconTile` 默认 `40×40pt` 圆角 `13pt`（`ChatCompactLayout.swift:183-187`） | **保留 `40pt`**：本 App 对话列表偏课程/场景入口而非社交大头像，40pt 信息密度更佳；但可借鉴 Telegram 的**物理 1px 分割线 + 文字左缘对齐缩进**，让课程/对话列表更利落。 |
| **间距阶梯** | 常用 `4 / 8 / 10 / 12 / 16 / 18 / 22 / 24pt` | `xxs(4) / xs(8) / sm(12) / md(16) / lg(20) / xl(24) / xxl(32)`（`Tokens.swift:56-62`） | **现状极佳**：4pt 网格非常整齐，无需增删；仅需确保列表分组间距统一选用 `lg(20)` 或 `xl(24)`（接近 Telegram 的 `22pt`）。 |
| **底栏结构与材质** | 悬浮液态玻璃胶囊：总高 `62pt`（内距 `4pt` + 项高 `54pt`）、5 项侧距 `15pt`、玻璃叠层 + `EdgeEffect` 底部渐隐 | `CapsuleTabBar`：总高 `60pt`（内距 `5pt` + 项高 `50pt`）、侧距 `14pt`、不透明 `Tokens.Colors.card` + `1pt` 实线边框，置于独立 VStack 兄弟层（`RootTabView.swift:169-174, 345-368`；`Tokens.swift:160-163`） | **高价值渐进升级（P2）**：尺寸比例上本 App（`60pt` 高 / `14pt` 侧距 / `5pt` 内距）已与 Telegram 最新悬浮胶囊（`62pt` / `15pt` / `4pt`）高度一致！差距主要在**材质与空间层次**：目前底栏是实心不透明灰条，且 `Tokens.TabBar.minimumItemHeight = 46` / `iconSize = 18` 与 `CapsuleTabBar` 硬编码的 `50pt` / `22pt` 已脱节。建议：① 先对齐令牌数值消灭漂移；② 给胶囊底栏引入 `.regularMaterial`（iOS 26+ 逐步适配 `.glassEffect`）与轻投影，并在页面滚动到底部时保留安全区呼吸感（保持现有 `RootTabLayout` 防遮挡机制不受破坏）。 |
| **按钮与输入高度** | 按钮/菜单项最小可点击 ≥ 44pt；胶囊输入区 `44~48pt` | 按钮 `minHeight = 48pt`（`AppButtonStyle.swift:35`）；输入 `44~45pt`（`AppInputStyle.swift:27`、`ChatCompactLayout.swift:20`） | **保留**：高度与触控热区完全达标。 |

### 5.3 动画与交互模式对照（Telegram 值 vs 本 App 现值 vs 建议）

| 令牌/交互项 | Telegram iOS 实测值 | 本 App 现值（出处） | 评估与建议 |
| :--- | :--- | :--- | :--- |
| **通用弹簧 `Motion.standard`** | 非交互导航 `response=0.30, damping=1.0`；交互回弹 `response=0.30, damping=0.85`；菜单提取 `0.42s, damping=104` | `Animation.spring(response: 0.35, dampingFraction: 0.85)`（`Tokens.swift:111-116`） | **扩展为 3 档弹簧阶梯**：保留现有 `standard (0.35, 0.85)` 兼容开关/微动效；新增 `snappy`（`response: 0.28, dampingFraction: 1.0`，零过冲，用于控件状态/面板展开）与 `interactive`（`response: 0.30, dampingFraction: 0.85`，用于闪卡/抽屉松手续滑）。 |
| **页面转场 `pageTransition`** | 临界阻尼弹簧 `response=0.30, damping=1.0`（或 `slide` `0.33, 0.52, 0.25, 0.99`） | `easeInOut(duration: 0.25)`（`Tokens.swift:119-120`） | **建议升级**：自定义视图切换从 `easeInOut(0.25)` 迁移至 SwiftUI `.spring(duration: 0.30, bounce: 0.0)` 或 `.timingCurve(0.33, 0.52, 0.25, 0.99, duration: 0.30)`，消除线性感、提升起手速度与收尾柔顺度。 |
| **Tab 切换动效 `tabSelection`** | `spring(duration: 0.40)` 液态透镜滑移 | `easeOut(duration: 0.30)` + `matchedGeometryEffect`（`Tokens.swift:127-128`；`RootTabView.swift:350, 370`） | **建议小幅升级（可选）**：若保留 Figma 原型约束则维持 `easeOut(0.30)`；若向 Telegram 靠拢，切换为 `.spring(response: 0.32, dampingFraction: 0.82)` 可让胶囊滑移具备轻微弹性且连续点击可平滑中断换向。 |
| **闪卡/手势跟手** | 拖拽追踪 `response=0.08, damping=0.85`；松手继承速度 | 闪卡翻转 `easeOut(0.30)`（`Tokens.swift:132-133`） | **强烈建议借鉴（P1）**：闪卡滑动判定（`StudyCardGesture`）在拖拽阶段引入极短跟手弹簧（`response: 0.08`），松手回弹/飞出改用带初速度的弹簧动画，手感会明显优于固定时长 `easeOut`。 |
| **长按上下文菜单（Morph）** | 提取视图 + `0.42s` 弹性形变 + `dimColor` 遮罩 + 菜单项滑动直选 | 课文点词/生词主要靠 Sheet 或 Overlay 卡片（如 `LessonLookupOverlay`），尚无统一长按 Morph 规范 | **按场景选择性借鉴（P1）**：在**课文查词卡片、聊天消息气泡长按（复制/朗读/收藏生词）、词本单条操作**中引入“目标轻微抬起（scale `1.02`）+ 背景轻柔压暗 + 弹簧弹出操作浮层”的轻量化 Morph 体验，无需复刻底层 Portal，SwiftUI 原生 `.contextMenu` / `matchedGeometryEffect` 即可优雅实现。 |
| **触觉反馈体系** | 11 级精细触觉（`tap` / `veryLight(0.3)` / `light` / `medium` / `rigid` / `success` / `error`）+ `prepare()` 预热 | 业务分散、缺乏统一触觉令牌封装 | **强烈建议新增 `Tokens.Haptics`（P1）**：在 `Core/DesignSystem/` 新建统一轻量封装，覆盖：`selection`（Tab 切换/句子点选）、`softTick`（强度 `0.3`，查词/跟读高亮）、`impactMedium`（录音锁定/闪卡划过阈值）、`success`/`error`（听写/拼写/配对正误反馈），并尊重系统设置。 |
| **可撤销提示条（Undo Toast）** | 圆角 `25pt` 深色毛玻璃条，信息 `3s` / 可撤销 `5s` | 删除对话、移出生词本等场景多靠模态确认或静默完成 | **强烈建议引入（P1）**：在“移出生词本 / 删除对话历史 / 清空离线缓存”等高频操作上，采用底部 `24pt` 圆角半透明胶囊 Toast（驻留 `4~5s` + 撤销按钮），减少弹窗打断学习心流。 |

---

### 5.4 分阶段落地路线图（面向 `english-learning-ios`）

为兼顾工程稳定性与既有 XCTest 布局/对比度回归测试（如 `Tests/UILayoutAndContrastRegressionTests.swift`），建议按三阶段演进：

1. **P0 — 令牌补齐与对比度修正（零布局破坏）**
   - 补齐 `groupedBackground`、`elevatedSurface`、`separator`（含物理 1px 线宽）、`scrim` 与高对比度次文色（解决浅色 `#D7D7D7` / 深色 `#4C4C4C` 对比度不足问题）。
   - 收敛 `Tokens.Radius.bubble` 与 `ChatCompactLayout.bubbleCornerRadius`、`Tokens.TabBar` 与 `CapsuleTabBar` 的两处数值漂移；全站卡片/气泡统一 `.continuous` 圆角。
   - 深色模式下微调 `primary`（提亮）与 `error`（柔化至 `#EB5545` 级别）。
2. **P1 — 物理动效与触觉分级统一（体验跃迁最大）**
   - 在 `Tokens.Motion` 扩充 `snappy (0.28, 1.0)`、`interactive (0.30, 0.85)`、`tracking (0.08, 0.85)` 与 `slide` 贝塞尔曲线，优先用于闪卡拖拽、查词卡片弹入与聊天气泡操作。
   - 新增统一 `AppHaptics`（含 `prepare()` 与分级强度），接入 Tab 切换、闪卡评分、听写校验、语音按住说话。
   - 落地轻量级 `AppUndoToast`（圆角 `24pt`、暗色毛玻璃、5s 可撤销），优化生词本与对话记录删除流程。
3. **P2 — 悬浮底栏材质与聊天/列表微精修**
   - 将 `CapsuleTabBar` 底衬升级为半透明毛玻璃材质（iOS 16–25 `.regularMaterial`，iOS 26+ 按条件启用原生液态玻璃），配合顶部/底部柔边过渡；保持 `RootTabLayout` 现有无遮挡架构不变。
   - 在对话详情页引入同发言者连续气泡紧凑辅角（`8pt`）与语音录制上滑锁定视觉闭环（参考截图 #2）。

> **克制原则**：本 App 核心场景是**专注式英语阅读、听写、闪卡与口语对话**，而非高频重度社交 IM。因此**不建议**盲目照搬 Telegram 的全屏自定义手势劫持、复杂花哨壁纸或重度列表多按钮滑动菜单，应保持学习界面安静、留白充裕、Dynamic Type 完整可用。

---

## 六、Figma UI Kit 内部数据补充

本章节基于 2026-12-24 通过 Playwright 登录 Figma 编辑器实测打开社区文件 `1342906900898425723`（*Telegram IOS UI Kit* by Nursey，协议 `CC BY 4.0`，作者自述“This UI Kit based on 26/2 Telegram version / not official, created by an enthusiast”）内部副本所提取的第一手页面、变量、样式、组件与节点尺寸数据，并与本文第 1～4 章的 Telegram-iOS 官方源码真值逐项对照。**重要原则：该文件为非官方爱好者临摹稿，凡与官方源码存在差异处，一律以官方源码为准。**

### 6.1 内部截图与结构总览

| 序号 | Figma 内部实测截图 | 观察内容与采集位置 | 出处 |
| :-: | :-: | :--- | :--- |
| F1 | ![Figma 编辑器总览与 Styles 面板](assets/figma-telegram-uikit-editor-overview.png) | **编辑器总览与右侧 Styles 面板**：展示左侧 Pages / Assets / Variables 结构，以及右侧 12 组 iOS Typography `Text styles`（Large Title ～ Caption2 + Symbols）与 `Color styles`。 | Figma 社区文件 `1342906900898425723`（Nursey，2026-12-24 实测） |
| F2 | ![Figma Colors 变量表（61 项）](assets/figma-telegram-uikit-variables.png) | **`Colors` 变量集合（61 项）**：包含 `Light`、`Dark`、`IC - Light`（增强对比浅色）、`IC - Dark`（增强对比深色）4 套 Mode，覆盖 Accents / Backgrounds / Fills / Grays / Labels / Separators / Miscellaneous。 | Figma 社区文件 `1342906900898425723` Variables → `Colors` |
| F3 | ![Figma Kit 变量表与 Liquid Glass 参数（16 项）](assets/figma-telegram-uikit-variables-kit.png) | **`Kit` 变量集合（16 项）**：包含组件框架辅助色、`Scroll Edge Effect Blur Radius = 10` 及 7 项 Figma Liquid Glass 模拟物理参数（Light Angle / Opacity / Refraction / Depth / Dispersion / Frost / Splay）。 | Figma 社区文件 `1342906900898425723` Variables → `Kit` |
| F4 | ![Figma Lists 组件源页](assets/figma-telegram-uikit-lists-components.png) | **`Lists` 组件源页**：包含 `Row - Chats`、`Row with Swipe Actions`（三圆钮左/右滑操）、`Row`、`Row - Button`、`Section Title`、`Grouped Table Footer`、`Header`、`Index Bar` 与 `_Separator` 等原子子件。 | Figma 社区文件 `1342906900898425723` Page `Lists` |
| F5 | ![Figma Chat List Examples 示例页](assets/figma-telegram-uikit-chatlist-examples.png) | **`Chat List Examples` 页面**：集中展示带底栏 Tab、编辑多选态、长按上下文菜单（Contextual Menu）、Stories + 归档行以及搜索展开态 5 组 `402×874`（iPhone 16 Pro）整屏范例。 | Figma 社区文件 `1342906900898425723` Page `Chat List Examples` |

### 6.2 页面结构与组件清单（29 页 / 23 分类 / 1231 个组件）

实测 `Pages` 面板共 **29 个页面**，`Assets → Created in this file` 共注册 **1231 个组件**，采用双套图标字体（Apple SF Symbols + 作者自制 600+ 字符的 `iostgico` 字体）：

- **展示与指引页（6 页）**：`Cover`、`Getting Started`、`General`（默认页面与聊天场景合集）、`Chat List Examples`、`Chat Examples`、`Gifts Examples`。
- **组件源页 / 组件分类（23 类）**：
  - **基础资源与材质（6 类）**：`App Icons`、`Backgrounds`、`Emoji`、`Sources`、`Materials`、`System`
  - **导航与容器（6 类）**：`Tab Bars`、`Toolbars`、`Folders`、`Sheets`、`Action Sheets`、`Page Controls`
  - **列表与消息核心（4 类）**：`Lists`、`Messages`、`Contextual Menus`、`Menus`
  - **表单与控件（6 类）**：`Buttons`、`Text Fields`、`Toggles`、`Sliders`、`Alerts`、`Keyboards`
  - **内部脚手架（1 类）**：`_Kit Helpers`
- **文本样式体系（12 组 `Text styles`）**：`Large Title`、`Title1`、`Title2`、`Title3`、`Headline`、`Body`、`Callout`、`Subheadline`、`Footnote`、`Caption1`、`Caption2`、`Symbols`（直接沿用 Apple iOS Dynamic Type 命名阶梯）。

### 6.3 配色变量提取（`Colors` 61 项）与官方源码逐项对照

关键发现：该 UI Kit 的 `Colors` 变量表本质上**直接继承 Apple iOS 26/27 HIG 系统色板**（4 模式：`Light` / `Dark` / `IC - Light` / `IC - Dark`），并非逐一抄录 Telegram-iOS 源码中的 `DefaultDayPresentationTheme` / `DefaultDarkPresentationTheme`。以下列出核心语义变量并与官方源码逐项比对：

| 语义角色 | Figma 变量路径 | Figma `Light` / `Dark` | Figma 高对比 `IC-Light` / `IC-Dark` | Telegram 官方源码实测值（浅 / 深） | 对照判定（以官方为准） |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **品牌主蓝** | `Accents/Blue` | `#0088FF` / `#0091FF` | `#1E6EF4` / `#5CB8FF` | `#0088FF` / `#3E88F7`（Tinted `#2EA6FF`） | **浅色一致 / 深色差异**：深色态官方采用更低饱和偏柔和蓝 `#3E88F7`，Figma 照搬 iOS 26 Dark Blue `#0091FF` |
| **语义红（破坏）** | `Accents/Red` | `#FF383C` / `#FF4245` | `#E9152D` / `#FF6165` | `#FF3B30` / `#EB5545`（Tinted `#FF6767`） | **差异**：Figma 采用 iOS 26 新版红；官方深色 OLED 明显降饱和为 `#EB5545` |
| **语义绿（成功/开关）** | `Accents/Green` | `#34C759` / `#30D158` | `#008932` / `#4AE968` | `#35C759` / `#67CE67`（文字 `#26972C` / `#28B772`） | **浅色近似 / 深色差异**：官方深色开关绿 `#67CE67` 更柔和 |
| **语义橙/黄/粉/紫** | `Accents/{Orange,Yellow,Pink,Purple}` | `#FF8D28`/`#FFCC00`/`#FF2D55`/`#CB30E0`（深 `#FF9230`/`#FFD600`/`#FF375F`/`#DB34F2`） | `#C55300`/`#A16A00`/`#E7124D`/`#B02FC2`（深 `#FFA056`/`#FEDF43`/`#FF8AC4`/`#EA8DFF`） | 警告 `#FF9500`、反应红 `#FF2D55`、高光黄 `#FFE438` | **部分一致（`Pink #FF2D55` 一致）/ 其余差异** |
| **主画布底色** | `Backgrounds/Primary` | `#FFFFFF` / `#000000` | `#FFFFFF` / `#000000` | `#FFFFFF` / `#000000` | **一致** |
| **分组页底层背景** | `Backgrounds (Grouped)/Primary` | `#F2F2F7` / `#000000` | `#EBEBEF` / `#000000` | `#EFEFF4` / `#000000` | **深色一致 / 浅色差异**：官方源码沿用经典 `#EFEFF4`（差 3 个色阶） |
| **二级表面/分组卡片** | `Backgrounds/Secondary`、`Grouped/Secondary` | `#F2F2F7`（Grouped `#FFFFFF`）/ `#1C1C1E` | `#EBEBEF`（`#FFFFFF`）/ `#242426` | 浅分组卡 `#FFFFFF`；深主卡 `#1C1C1D` | **微差**：深色差 1 个蓝通道值（`#1C1C1E` vs 官方 `#1C1C1D`） |
| **三级/模态卡片表面** | `Backgrounds/Tertiary`、`Secondary - Elevated` | `#FFFFFF` / `#2C2C2E`（三级抬升 `#3A3A3C`） | `#FFFFFF` / `#363638`（`#3A3A3C`） | 深模态分组卡 `#2C2C2E` | **一致** |
| **主文字** | `Labels/Primary` | `#000000` / `#FFFFFF` | `#000000` / `#FFFFFF` | `#000000` / `#FFFFFF` | **一致** |
| **次要文字** | `Labels/Secondary` | `#3C3C43@60%` / `#EBEBF5@60%` | `#3C3C43@80%` / `#EBEBF5@70%` | 列表实色 `#8E8E93` / `#98989E`（`#8D8E93`）；气泡/导航 `#FFFFFF@50%` | **差异**：Figma 采用 iOS 半透明标签色；官方列表多用不透明实色以降低混合开销 |
| **三级/四级弱文字** | `Labels/Tertiary`、`Quaternary` | `#3C3C43@30%` & `18%` / `#EBEBF5@30%` & `16%` | `70%` & `55%` / `55%` & `40%` | 占位 `#C8C8CE` / `#4D4D4D`；箭头 `#BAB9BE` / `#FFFFFF@28%` | **差异**（半透明体系 vs 官方独立实色） |
| **中性灰阶** | `Grays/Gray` ～ `Gray 6` | `#8E8E93` / `#AEAEB2` / `#C7C7CC` / `#D1D1D6` / `#E5E5EA` / `#F2F2F7` | 深：`#8E8E93` / `#636366` / `#48484A` / `#3A3A3C` / `#2C2C2E` / `#1C1C1E` | 官方多处复用 `#8E8E93`、`#C7C7CC`、`#E5E5EA`、`#48484A` | **高度一致**（均为 iOS 标准化灰阶） |
| **分割线** | `Separators/Opaque`、`Non-opaque` | 实色 `#C6C6C8` / `#38383A`；透明 `#000000@12%` / `#FFFFFF@17%` | 同左 | 浅 `#C8C7CC`；深 `#545458@55%` | **差异**：官方深色半透明分割线 `#545458@55%` 对比度更清晰 |
| **半透明填充 Fills** | `Fills/{Primary..Quaternary}` | `#787878@20%` → `#747480@8%`（深 `#787880@36%` → `#767680@18%`） | 浅 `28%→16%` / 深 `44%→26%` | 搜索框/分段底 `#000000@6%` / `#FFFFFF@10%~11%` | **差异**：官方搜索与分段控件透明度更轻 |
| **发出气泡默认色** | 根变量 `Message` | `#EFFEDD` / `#DB34F2` | `#B02FC2` / `#EA8DFF`（见图 F2） | 浅经典 `#E1FFC7`；深默认蓝渐变 `#61BCF9 → #0088FF`（或三色紫蓝渐变） | **明显差异（以官方为准）**：Figma 用单色淡绿 `#EFFEDD` 与纯紫 `#DB34F2` 近似表达 |
| **弹窗遮罩与分段选中** | `Miscellaneous/Alert - Overlay`、`Segmented - Selected Fill` | 遮罩 `#29293A@23%` / `#121212@56%`；分段选 `#FFFFFF` / `#6C6C71` | 同左 | ActionSheet 遮罩 `#000000@40%` / `50%`；ContextMenu 遮罩 `#000A26@20%` / `#000000@60%` | **近似但有微差**（浅色均带冷蓝暗调遮罩） |

### 6.4 `Kit` 材质变量（16 项）与组件实测尺寸对照

1. **`Kit` 集合中的液态玻璃模拟参数（Figma 独有视觉参考）**：
   - `Scroll Edge Effect Blur Radius = 10`（对应官方源码 `EdgeEffect.swift` 的滚动边缘可变模糊思路，但官方以归一化 `blurRadius: 1.0` + `VariableBlurView` 驱动）。
   - `Liquid Glass` 分组 7 项参数：`Light Angle = -45°`、`Opacity = 60`、`Refraction = 100`、`Depth - Regular = 16`、`Dispersion = 0`、`Frost - Regular = 7`、`Splay - Regular = 6`（仅供 Figma 设计稿绘制参考，iOS 端实现以系统公开 `.glassEffect` / `.regularMaterial` 为准）。
   - 组件容器辅助变量：`Subcomponent Fill (BG Context = Bright) = #F9F9F9@70%`、`Subcomponent Fill (BG Context = Dim) = #26333D@70%`、`Section Fill = #F5F5F5`。

2. **关键组件几何尺寸实测（Figma Design Inspector vs Telegram 官方源码）**：

| 组件 / 测量项 | Figma UI Kit 实测值（页面/节点） | Telegram 官方源码实测值 | 对照判定（以官方为准） |
| :--- | :--- | :--- | :--- |
| **基准画布尺寸与机身圆角** | `402 × 874pt`（iPhone 16 Pro），圆角 `44pt`（`Chat List Examples`） | 响应式按窗口宽度动态布局 | **Figma 画布设定**（非固定常量） |
| **对话列表行高** | **`78pt`**（`Lists` → `Row - Chats`，`402 × 78pt`） | 基准 17pt 字号下动态结算 **≈ `76pt`**（`ChatListItem.swift:4457-4477`） | **微差（+2pt）**：Figma 固定 78pt，官方随 7 档字号弹性计算 |
| **对话行左右内边距** | `Left = 10pt`，`Right = 16pt`，`Top/Bottom = 0pt`（`Row - Chats`） | 左内容缩进 `24 + 60 = 84pt`（含左距与头像），上下基准 `8pt` | **差异**：Figma 左边距略收紧至 10pt |
| **悬浮胶囊 TabBar 本体高度** | **`62pt`**（`Tab Bars` → `Tab Bar` 内部胶囊） | **`62.0pt`**（`tabBarSystemBarThickness`，`TabBarItemsLayout.swift:84`） | **完全一致** |
| **悬浮胶囊 TabBar 左右内距与圆角** | `Left/Right padding = 4pt`、`Top/Bottom = 3pt`、全胶囊圆角 `296pt`、项间 `gap = -12pt` | 四周统一 `tabBarInnerInset = 4.0pt`、真胶囊 `height * 0.5` | **左右内距一致 / 上下差 1pt** |
| **悬浮 TabBar 外框容器与水平边距** | 外框 `402 × 103pt`，`Horizontal padding = 25pt`、`Top = 16pt`、`Bottom = 25pt` | `≤4 Tab` 侧距 `24.0pt`，`>4 Tab` 侧距 `15.0pt`（`TabBarItemsLayout.swift:109`） | **差异**：Figma 固定 25pt，未按 5 Tab 收窄至 15pt |
| **顶部分组 Folder 栏** | `402 × 49pt`，`Left/Right = 12pt`，`Bottom = 8pt`，`Vertical gap = 10pt` | 动态适配字体高度 | **补充参考值** |
| **底部搜索/编辑 Toolbar** | `402 × 68pt`，`Left/Right = 12pt`，`Top = 4pt`，`Bottom = 16pt`，`Horizontal gap = 12pt` | 独立圆钮 `48×48pt` + 间距 `8.0pt`（`TabBarComponent.swift:176, 254`） | **差异（间距 12pt vs 官方 8pt）** |
| **列表左/右滑操作视觉形态** | `Row with Swipe Actions` 采用 iOS 26 风格**圆形操作按钮**（3 枚并列，见图 F4） | 按钮基准宽 `50pt`、间距 `10pt`、边缘距 `10pt`（`ItemListRevealMotion.swift:47-49`） | **形态一致**（新版均为分离式圆/胶囊按钮） |

### 6.5 对本 App 的补充启示

1. **高对比度辅助色板（`IC - Light` / `IC - Dark`）极具借鉴价值**：官方源码默认主题未单独建表列举无障碍高对比度变体，而该 Figma 文件完整展示了 Apple iOS 26 的四模式映射（例如主蓝从 `#0088FF/#0091FF` 强化为 `#1E6EF4/#5CB8FF`，次文不透明度从 `60%` 抬升至 `80%/70%`）。本 App 未来可通过 SwiftUI `@Environment(\.colorSchemeContrast)` 轻松接入这套高对比度增强思路。
2. **切勿直接照搬社区 Figma 色值覆盖官方真值**：实测证明该社区稿在分组灰底（`#F2F2F7` vs `#EFEFF4`）、深色强调蓝（`#0091FF` vs `#3E88F7`）、深色错误红（`#FF4245` vs `#EB5545`）和气泡默认色上均存在系统色替代偏差，验证了“以官方源码为准、Figma 仅作组件拓扑与辅助视觉对照”的必要性。

---

## 七、参考来源索引

1. **Telegram-iOS 官方源码**（`https://github.com/TelegramMessenger/Telegram-iOS`，commit `4334a025cfdfcbf10ed5d98d5f07914797e7c19f`）：
   - 配色主题：
     - `submodules/TelegramPresentationData/Sources/DefaultDayPresentationTheme.swift`
     - `submodules/TelegramPresentationData/Sources/DefaultDarkPresentationTheme.swift`
     - `submodules/TelegramPresentationData/Sources/DefaultDarkTintedPresentationTheme.swift`
   - 布局、字体、圆角与材质：
     - `submodules/ChatListUI/Sources/Node/ChatListItem.swift`
     - `submodules/ItemListUI/Sources/ItemListItem.swift`
     - `submodules/TelegramUIPreferences/Sources/PresentationThemeSettings.swift`
     - `submodules/TelegramPresentationData/Sources/ChatMessageBubbleImages.swift`
     - `submodules/TelegramUI/Components/TabBarLayout/Sources/TabBarItemsLayout.swift`
     - `submodules/TelegramUI/Components/TabBarComponent/Sources/TabBarComponent.swift`
     - `submodules/TelegramUI/Components/GlassBackgroundComponent/Sources/GlassBackgroundComponent.swift`
     - `submodules/TelegramUI/Components/EdgeEffect/Sources/EdgeEffect.swift`
   - 动画、弹簧与长按 Morph：
     - `submodules/Display/Source/NavigationTransitionSpring.swift`
     - `submodules/Display/Source/NavigationSpringCurve.swift`
     - `submodules/Display/Source/ContainedViewLayoutTransition.swift`
     - `submodules/ComponentFlow/Source/Base/Transition.swift`
     - `submodules/TelegramUI/Components/ContextControllerImpl/Sources/ContextControllerExtractedPresentationNode.swift`
     - `submodules/TelegramUI/Components/ContextControllerImpl/Sources/ContextControllerActionsStackNode.swift`
     - `submodules/TelegramUI/Components/ContextControllerImpl/Sources/ContextActionsContainerNode.swift`
     - `submodules/TelegramUI/Components/NavigationExpansionTransition/Sources/ExpansionChoreography.swift`
   - 交互模式与触觉：
     - `submodules/Display/Source/InteractiveTransitionGestureRecognizer.swift`
     - `submodules/ItemListUI/Sources/ItemListRevealMotion.swift`
     - `submodules/Display/Source/HapticFeedback.swift`
     - `submodules/UndoUI/Sources/UndoOverlayControllerNode.swift`
     - `submodules/ChatListUI/Sources/Node/ChatListNode.swift`
2. **公开 App Store 预览图**（已存 `docs/design/assets/`）：
   - 来源：Apple App Store `Telegram Messenger`（`id=686449807`，v13.5.1，发布日期 2026-12-14，采集日期 2026-12-24）。
   - 文件：`telegram-ios-chat-list-light.png`、`telegram-ios-chat-dark-voice.png`、`telegram-ios-chat-light-composer.png`、`telegram-ios-chat-dark-tinted.png`、`telegram-ios-profile-grouped-cards.png`。
3. **Figma 社区公开参考（非官方，已通过已登录 Figma 编辑器实测提取内部数据）**：
   - 源页面：`https://www.figma.com/community/file/1342906900898425723/telegram-ios-ui-kit`（作者 Nursey，基于 Telegram 26/2 的社区临摹稿，协议 `CC BY 4.0`，采集日期 2026-12-24）。
   - 已落盘截图（`docs/design/assets/`）：`figma-telegram-uikit-editor-overview.png`、`figma-telegram-uikit-variables.png`、`figma-telegram-uikit-variables-kit.png`、`figma-telegram-uikit-lists-components.png`、`figma-telegram-uikit-chatlist-examples.png`。
   - 注：全部内部变量与尺寸已于第 6 章与官方源码逐项核对并标注一致/差异，差异项一律以官方源码为准。
4. **本 App 现行设计基线**：
   - `Core/DesignSystem/Tokens.swift`、`AppCardStyle.swift`、`AppButtonStyle.swift`、`AppInputStyle.swift`、`AppToggleStyle.swift`、`AppTag.swift`、`DesignFont.swift`
   - `App/RootTabView.swift`、`App/RootTabLayout.swift`
   - `Features/Chat/ChatCompactLayout.swift`
