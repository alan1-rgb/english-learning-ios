# Telegram iOS 设计灵感与本 App Tokens 合并定稿（Merge Version）

- **合并日期**：2026-12-25
- **适用对象**：`english-learning-ios`（SwiftUI + iOS 16+，现行 Speaker 设计基线 `Core/DesignSystem/Tokens.swift`）
- **归档来源（双版均完整保留，互不覆盖）**：
  - **va 版**（PR #85，`docs/telegram-design-inspiration`，226 行）：[`docs/design/telegram-ios-design-inspiration-20261224.md`](telegram-ios-design-inspiration-20261224.md)（截图资产位于 `docs/design/assets/`）
  - **hp 版**（PR #88，`docs/telegram-design-inspiration-hp`，449 行，含 Figma 内部实测）：[`docs/design/v2/telegram-ios-design-inspiration-20261224.md`](v2/telegram-ios-design-inspiration-20261224.md)（截图资产位于 `docs/design/v2/assets/`）
- **执行边界**：本文仅作设计体系归档、冲突仲裁与迭代规范依据，**不修改任何应用代码、Tokens、资源或 CI 配置**。

---

## 一致性评估与实质冲突二选一裁决（必读）

### 结论：强行拼凑会削弱设计一致性；经“单一真值裁决”后的分轨合并优于任一单版

经对 va 版与 hp 版逐行交叉审计并结合本仓库源码（`Core/DesignSystem/Tokens.swift`、`App/RootTabView.swift`、`Features/Chat/ChatCompactLayout.swift`、`Features/Study/StudyFlashcardView.swift`、`Features/Lessons/LessonsView.swift`、`Features/Lessons/LessonSentenceText.swift`）与 WCAG 2.1 对比度精确演算，得出两层结论：

1. **资料与机制层高度互补（零冲突）**：va 版擅长版本核对、无障碍降级材质条件、前端长按手势时序、未 Token 化代码清单与学习场景克制取舍；hp 版擅长三主题完整色阶（含 Night Tinted HSB 派生）、新版液态玻璃架构、后端长按 Morph 管线、11 级触觉与 Undo Toast、Figma 社区文件内部实测与分阶段路线图。该部分合并**只增信息完整性，不损一致性**。
2. **决策与令牌改造层存在 7 项实质设计冲突（不可无原则拼凑）**：两版隐含了两套不同的产品演进哲学——va 版属于**“Speaker-First 克制微调派”**，hp 版属于**“Telegram 体系扩容派”**。若将两版建议直接并列采纳，会导致**深色炭黑 `#131313` 与纯黑 `#000000` 混用断层、主蓝按钮白字对比度倒退、四套次文口径并存的令牌膨胀、以及打破 `Tokens.swift` 既定 Figma 动效契约**等明显的一致性退化。

### 1. 实质设计冲突逐项清单（共 7 项）

| 编号 | 冲突维度 | va 版立场（克制微调） | hp 版立场（体系扩容） | 强行拼凑的一致性破坏与量化依据（WCAG 2.1 实测） |
| :-: | :--- | :--- | :--- | :--- |
| **C1** | **深色主强调色 `Colors.primary`** | 维持 `#007AFF` 不变，守护 Speaker 品牌与系统蓝统一性 | 深色态提亮至 `#3E88F7` 或 `#2E90FF` | **暗底蓝字与蓝底白字互斥**：现值 `#007AFF` 在 `#131313` 底上为 `4.63:1`（已达 AA 4.5:1），作主按钮配白字 `onPrimary(#FFFFFF)` 为 **`4.02:1`**；若改为 `#3E88F7` 或 `#2E90FF`，蓝字在 `#262626` 卡上虽从 `3.77:1` 升至 `4.37:1`/`4.71:1`，但主按钮白字对比度却会**倒退至 `3.46:1` / `3.21:1`**。单一 `primary` 令牌无法兼得，随意修改还会打破与 `surfaceBlue(#00254D)` 的既有配对。 |
| **C2** | **深色画布与多层表面海拔** | 维持两级炭黑体系：`background #131313` + `card #262626`（长时阅读护眼） | 新增 `groupedBackground`（浅 `#F2F2F7`/`#EFEFF4`、深 **`#000000`**）、`elevatedSurface`（深 `#2C2C2E`）、`scrim`、`floatingSurface` | **深色基调割裂**：在同一 App 中普通页用炭黑 `#131313`、分组/设置页突然切到 OLED 纯黑 `#000000`，会导致 Tab 切换与 Push 转场产生明显亮度跳变与视觉断层；且浅色 `#F2F2F7` 与 `#EFEFF4` 尚未定单一值。 |
| **C3** | **次级文字 `textSecondary` 策略与色值** | 倾向直接修正 `textSecondary` 为 `#6E6E73 ~ #8E8E93`（浅）/ `#98989E`（深） | 倾向新增 `textMuted`（浅 `#6D6D72` / 深 `#98989E`）逐步替换，保留旧 `textSecondary` 作禁用/极弱占位 | **令牌膨胀 + 浅色对比度隐患**：① 若既留 `textSecondary` 又增 `textMuted`，叠加现有 `textTertiary` 与业务页 `textPrimary.opacity(0.62~0.65)`，将形成**四套次文口径**；② 实测浅色 `#8E8E93` 在 `#FFFFFF` 上仅 **`3.26:1`**（未过 AA 4.5:1），而 `#6D6D72` 在 `#FFFFFF` 为 **`5.15:1`**、在 `#F8F8F8` 为 **`4.85:1`**（双底稳过 AA）；深色 `#98989E` 在 `#131313` / `#262626` 为 `6.48:1` / `5.28:1`。 |
| **C4** | **深色语义色 `success` / `error`** | 浅深保留 `success #38AD49`；仅建议深色微调 `error` 至 `#E5534B` 区间 | 深色同时拆分 `success`（`#4CD964`/`#48C762`）与 `error`（`#EB5545`） | **无必要改动 vs 真实可读性短板**：实测现值 `success #38AD49` 在 `#131313` 上 **`6.41:1`**、在 `#262626` 上 **`5.22:1`**，早已稳过 AA，无需变动；而现值 `error #D53F36` 在 `#131313` 上仅 **`4.06:1`**、在 `#262626` 上仅 **`3.31:1`**（不达 AA），提亮至 Telegram 官方 OLED 红 `#EB5545` 后升至 **`5.24:1` / `4.26:1`**（优于 `#E5534B` 的 `5.02:1` / `4.09:1`）。 |
| **C5** | **动画参数与既定 Figma 契约** | ① `Motion.tabSelection` **保留 `0.30s easeOut`**（尊重 `Tokens.swift:122-128` 注释契约），仅试验图标 `0.24s` 微压回弹；② `Motion.snappy` 取 `response: 0.30s, damping: 1.0` | ① `Motion.tabSelection` 可选改为 `.spring(0.32, 0.82)`；② `Motion.snappy` 取 `response: 0.28s, damping: 1.0`，同时新增 `interactive(0.30, 0.85)` | **违背既有契约 + 弹簧档位碎片化**：`Tokens.swift:126` 明确写入「Tab 专用动画独立于标准 spring，不能拿通用弹簧替换参考节点里的 ease-out」；且若同时保留 `0.28s`、`0.30s`、`0.32s`、`0.35s` 四档极接近的弹簧响应时长，会让全站节奏琐碎、失去统一物理人格。 |
| **C6** | **底栏材质、投影与圆角口径** | 底栏试验 `.thinMaterial` + 半透明底 + **强制 `accessibilityReduceTransparency` 降级**；`Radius` 维持 `16/12/18`，仅收口 `StudyFlashcardView` 15pt 硬编码 | 底栏升级 `.regularMaterial`（iOS 26+ `.glassEffect`）+ 轻投影 + 柔边；新增 `Radius.floating = 24pt`；合并 `bubble(18)` 与 `ChatCompactLayout(20)` 为 `18+6pt` 并加连续辅角 `8pt` | **风格语言拉扯与无障碍风险**：Speaker 当前采用平铺轻描边卡片风，底栏突然加重材质与投影易显突兀；若引入 Material 但不强制配套 `accessibilityReduceTransparency` 降级则会破坏辅助功能一致性。 |
| **C7** | **整体设计演进定位** | **守成微调**：以 Speaker 品牌基线与学习心流为最高优先，只修高痛点 | **体系扩容**：以 Telegram 完整工程设计系统为标杆，成套补齐层级与组件 | **执行标准摇摆**：若不先定路线，不同模块开发者会各自挑喜欢的条款落地，导致半个 App 像 Speaker、半个 App 像 Telegram。 |

### 2. 二选一裁决建议（推荐方案 A，严禁混搭）

| 决策选项 | 定位与适用前提 | 核心取舍规则 | 推荐结论 |
| :--- | :--- | :--- | :--- |
| **方案 A（默认推荐）：Speaker-First 渐进增强路线** | **以 va 版品牌守成边界为主干，只吸收 hp 版零冲突的工程高价值资产**。适合当前 `english-learning-ios` 聚焦稳定迭代、保留 Speaker 视觉识别与既有 XCTest 回归基线的现状。 | 1. **保品牌与深色基调**：`primary` 浅深维持 `#007AFF`（保主按钮 `4.02:1`）；深色画布维持炭黑 `#131313`（绝不混入纯黑 `#000000`）；`success` 维持 `#38AD49`。<br>2. **修真实短板不膨胀令牌**：原地修正 `textSecondary` 至浅 `#6D6D72` / 深 `#98989E`（双底稳过 AA，不另造 `textMuted`）；仅深色 `error` 提亮至 `#EB5545`；新增物理 1px `separator`（不改 `border` 柔和描边角色）。<br>3. **守动效契约且精简三档弹簧**：`tabSelection` 严守 `0.30s easeOut`（可试验图标 `0.24s` 微压）；弹簧只设 3 档：`standard(0.35, 0.85)`、`snappy(0.30, 1.0)`、`tracking(0.08, 0.85)`。<br>4. **全量吸收零冲突工程资产**：收口全部代码硬编码与双份漂移、统一 `.continuous` 圆角、落地 `AppHaptics` 分级触觉、`AppUndoToast` 5s 撤销条、长按左边缘 `8pt` 避让、以及 `.thinMaterial` + `accessibilityReduceTransparency` 无障碍降级；将 Figma `IC-Light/IC-Dark` 留作无障碍高对比度参考。 | **强烈推荐（本文默认唯一落地口径）** |
| **方案 B（备选）：Telegram-Aligned 视觉体系大改版** | **以 hp 版多层海拔与液态玻璃体系为主干**。仅在团队明确决策发起大版本视觉重构，并同步重写 `speaker-values` 规范、Figma 动效基线与 `UILayoutAndContrastRegressionTests` 时启用。 | 必须**成套切换**（禁止挑半套）：深色全局迁至 OLED `#000000` + L1 `#1C1C1D` + L3 `#2C2C2E`；拆分 `primaryFill(#007AFF)` 与深色 `accentText(#3E88F7)` 避免白字按钮劣化；底栏升为 `.regularMaterial`/iOS 26 `.glassEffect` + `EdgeEffect`；重签 `tabSelection` 弹簧契约；全量引入 `groupedBackground`/`elevatedSurface`/`scrim`/`Radius.floating(24)` 与气泡连续辅角 `8pt`。 | **仅大改版时整套启用（文中标 `[方案 B 备选]`）** |

> **治理纪律**：自本章之后，凡涉及本 App 改造建议，均以 **方案 A** 为唯一默认口径；属于 **方案 B** 的条目一律显式加注 `[方案 B 备选]`，严禁混用两套方案的互斥条款。

### 3. 已消解的上游事实口径差异（4 项，非设计矛盾）

在合并两版对 Telegram-iOS 同一 commit（`4334a02`）的源码摘录时，发现 4 处看似不同、实则源于观察不同模块或代际的事实差异，本文已统一口径如下：

| 差异项 | va 版摘录口径 | hp 版摘录口径 | 统一后的准确口径 |
| :--- | :--- | :--- | :--- |
| **正向/成功绿色** | 浅 `#00C900` / 已读勾 `#21C004`；深 `#08A723`（`DefaultDay:468,554`、`DefaultDark:412`） | 浅 `#35C759` / `#26972C`；深开关 `#67CE67` / 文字 `#28B772`（`DefaultDay:467,493,502`、`DefaultDark:411,425`） | 均为真实源码，但语义角色不同：分别为**正向指示/勾选绿**（`#00C900`/`#08A723`）、**开关轨道绿**（`#35C759`/`#67CE67`）与**文本强调绿**（`#26972C`/`#28B772`）。下文按角色分列。 |
| **TabBar 架构与尺寸** | `TabBarNode.swift`：竖排 `45pt`、角标 `18pt`、点击图标缩放 `0.24s`、材质走 `NavigationBackgroundNode` 条件模糊 | `TabBarComponent.swift` + `TabBarItemsLayout.swift`：悬浮玻璃胶囊总高 `62pt`（项高 `54pt` + 内距 `4pt`）、角标 `22pt`、`spring(0.40s)` + `LiquidLensView` | 同一仓库并存**两代实现**：前者为传统贴底 TabBar（旧系统/兼容路径），后者为 Telegram 13.x 现行悬浮液态玻璃胶囊 TabBar（与官方截图一致）。下文按代际分节标注。 |
| **长按菜单 Morph** | 核对了前端手势 `ContextGesture.swift`（`<8pt` 边缘忽略、`0.12s` 延迟、`0.20s` 蓄力、`takeView/putBack`），后端弹窗标「未核源码」 | 核对了后端呈现 `ContextControllerExtractedPresentationNode.swift` 等（比例补偿、Portal 跨层、`0.42s damping=104` 弹簧、二级右滑 `>20%`） | 首尾完美互补，合并为完整 **6 阶段端到端长按 Morph 管线**（见第 3.3 节）。 |
| **左边缘手势避让距离** | `< 8.0pt`（`ContextGesture.swift:131`） | `edgeWidth = 16.0pt`（`InteractiveTransitionGestureRecognizer.swift:105-135`） | 对应两个不同识别器：`16pt` 是**边缘返回手势的触发热区**，`8pt` 是**长按手势强制 fail 让权的绝对禁区**。 |

---

## 核心结论摘要（TL;DR）

1. **最值得按方案 A 立即落地的 4 项（零风格破坏、体感跃迁最大）**：
   - **修复次级文字与深色错误色对比度**：原地将 `Tokens.Colors.textSecondary` 从浅 `#D7D7D7`（`1.44:1`）/ 深 `#4C4C4C`（`2.16:1`）修正为浅 `#6D6D72`（`5.15:1`）/ 深 `#98989E`（`6.48:1`），消除业务页 `textPrimary.opacity(0.62~0.65)` 绕行；深色 `error` 提亮至 `#EB5545`（`5.24:1`）；新增物理 1px `separator`。
   - **收口 6 处未 Token 化硬编码与双份漂移**：统一 `StudyFlashcardView` 15pt 圆角、`ChatCompactLayout` 气泡圆角（20pt vs `Tokens` 18pt）、`RootTabView` 胶囊项高（50pt vs `Tokens` 46pt）与图标字号、`LessonsView` 1pt 分隔线、全站 `.continuous` 曲率圆角。
   - **精简三档物理弹簧 + 分级触觉 + Undo Toast**：在 `Tokens.Motion` 保留 `standard(0.35, 0.85)`，仅增 `snappy(0.30, 1.0)` 与 `tracking(0.08, 0.85)` 赋能闪卡拖动与弹窗；新增统一 `AppHaptics`（含 `prepare()` 预热）与 `AppUndoToast`（5s 可撤销替代破坏性 Alert）；课文长按查词增加左边缘 `8pt` 防误触区。
   - **条件模糊 + 无障碍降级规范**：后续为顶栏/胶囊底栏引入 `.thinMaterial` 时，严格复用 Telegram「开启模糊 ∧ 未开启降低透明度 ∧ 非不透明」三条件，用 `@Environment(\.accessibilityReduceTransparency)` 自动退回纯色。
2. **明确保留的 Speaker 品牌核心差异（方案 A 红线）**：
   - 保持浅/深主蓝 `#007AFF`、深色炭黑阅读底 `#131313`、卡片 `#F8F8F8/#262626`、成功绿 `#38AD49`、4pt 间距网格、3D 闪卡几何参数，以及 `Tokens.Motion.tabSelection`（`0.30s easeOut`）既定 Figma 契约。

---

## 0. 调研来源、版本核对、合规边界与公开视觉样本

### 0.1 来源与版本核对
- **Telegram-iOS 官方源码**：[`TelegramMessenger/Telegram-iOS`](https://github.com/TelegramMessenger/Telegram-iOS)，固定核对提交 SHA `4334a025cfdfcbf10ed5d98d5f07914797e7c19f`（仓库外稀疏检出，覆盖 `TelegramPresentationData`、`Display`、`ComponentFlow`、`TabBarUI`、`ContextUI`、`ChatListUI`、`ItemListUI`、`AvatarNode`、`UndoUI` 及 `TelegramUI/Components` 下玻璃材质、TabBar、导航、长按 Morph 子模块）。
- **App Store 公开预览图**：Telegram Messenger iOS `v13.5.1`（发布于 2026-12-14，通过公开 iTunes Lookup `id=686449807` 获取，2026-12-24 存档）：
  - 高清 5 图位于 `docs/design/v2/assets/`（本文直接嵌入展示）；
  - va 版原始 4 图位于 `docs/design/assets/telegram-ios-appstore-01..04.png`（与 v2 前 4 张场景对应，随 va 归档完整保留）。
- **Figma 社区公开参考（已实测内部数据）**：社区文件 `1342906900898425723`（作者 Nursey，[Figma Community 链接](https://www.figma.com/community/file/1342906900898425723)，协议 `CC BY 4.0`，基于 Telegram 26/2 临摹）。2026-12-24 通过已登录 Figma 编辑器提取其 29 页、1231 个组件、77 个 Variables（`Colors` 61 + `Kit` 16）与 5 张实测截图（`docs/design/v2/assets/figma-*.png`）。**凡与官方源码存在差异处，一律以官方源码为准**。
- **本仓库对照基线**：当前 `origin/main` commit `424ee6fdf833238837e3a2a7e902d05e87413b37`（va 版写作时为 `4841dad`，其间 PR #83/#84/#86 仅涉及 matching 底栏留白与 CI 配置，`Core/DesignSystem/Tokens.swift` 未变更）。

### 0.2 许可证与合规借鉴边界（红线）
1. **源码许可证现状**：`TelegramMessenger/Telegram-iOS` 仓库根目录**未提供标准 SPDX `LICENSE` / `COPYING` 文件**，仅 `README.md:12` 提醒 *"Please remember to publish **your** code too in order to comply with the licences"*（历史组件受 GPLv2/GPLv3 约束）。
2. **严禁项**：严禁复制、改写或移植任何 Telegram Swift / Objective-C / Metal 源码；严禁使用 Telegram 商标、纸飞机 Logo、内置壁纸或任何私有 UIKit / CoreAnimation API（如 `UIView.AnimationOptions(rawValue: 7 << 16)`、过滤 `UIVisualEffectView` 私有子层滤镜、`kCAMediaTimingFunctionSpring` 等）。
3. **允许项**：仅借鉴其**公开视觉层级梯度、色值对比度策略、几何比例、弹簧阻尼物理参数、触觉分级与交互状态机思路**；所有落地代码均须使用 SwiftUI / UIKit 公开 API 独立实现。

### 0.3 官方界面截图参考（Telegram iOS v13.5.1）

| 序号 | 预览图（引用 `v2/assets/` 高清归档） | 场景与观察重点 | 公开出处 / va 对应存档 |
| :-: | :-: | :--- | :--- |
| 1 | ![Telegram iOS 浅色对话列表与悬浮玻璃底栏](v2/assets/telegram-ios-chat-list-light.png) | **浅色对话列表（Day）**：60pt 圆形头像、高密度 2-3 行摘要、置顶行 `#F7F7F7` 轻底衬、物理 1px 左缩进分隔线、`#0088FF` 活跃角标 vs 静音灰角标、悬浮液态玻璃胶囊 TabBar + 右侧独立圆形搜索钮（与本 App `CapsuleTabBar` 形态高度契合）。 | App Store `id=686449807` #1（va 存档：`assets/telegram-ios-appstore-01.png`） |
| 2 | ![Telegram iOS 深色群聊与语音录制态](v2/assets/telegram-ios-chat-dark-voice.png) | **深色群聊（Night）+ 语音录制**：纯黑底上 `#1D1D1D@90%` 接收气泡与高饱和渐变发出气泡、语音波形卡片、顶部悬浮磨砂玻璃胶囊导航、右下角按住录音呼吸光晕与上滑锁定胶囊。 | App Store `id=686449807` #2（va 存档：`assets/telegram-ios-appstore-02.png`） |
| 3 | ![Telegram iOS 浅色私聊与玻璃输入栏](v2/assets/telegram-ios-chat-light-composer.png) | **浅色私聊 + 玻璃输入栏**：经典浅绿发出气泡（`#E1FFC7`）与纯白接收气泡、半透明玻璃返回与居中标题胶囊、底部独立圆形附件钮 + 胶囊输入框 + 语音钮的三段式玻璃组合。 | App Store `id=686449807` #3（va 存档：`assets/telegram-ios-appstore-03.png`） |
| 4 | ![Telegram iOS 深蓝着墨主题聊天](v2/assets/telegram-ios-chat-dark-tinted.png) | **深蓝着墨（Night Tinted）**：全界面基于强调色 `#2EA6FF` 经 HSB 乘法统一着墨（深蓝灰底 `#18232E`、卡片/顶栏 `#213040`、柔和蓝灰气泡），兼顾夜间护眼与品牌色温。 | App Store `id=686449807` #4（va 存档：`assets/telegram-ios-appstore-04.png`） |
| 5 | ![Telegram iOS 个人资料页分组卡片](v2/assets/telegram-ios-profile-grouped-cards.png) | **资料页分组卡片与分段胶囊**：顶部圆形透明玻璃操作钮、`blocksBackground` 灰底衬纯白圆角分组卡片、横向胶囊分段切换器与紧贴 3 列媒体网格。 | App Store `id=686449807` #6 |

---

## 1. 配色系统：三主题色值梯度与自适应保护

Telegram iOS 在 `PresentationTheme` 中将色彩按 `rootController`（导航/底栏）、`list`（分组列表）、`chatList`（会话列表）与 `chat`（气泡）四域组织，内置三套基准主题：`Default Day / Day Classic`、`Default Dark (Night OLED)` 与 `Night Tinted`。

### 1.1 浅色主题（Default Day / Day Classic）色值梯度

出处：`submodules/TelegramPresentationData/Sources/DefaultDayPresentationTheme.swift`

| 语义层级 | 令牌用途 | 色值（HEX / Alpha） | 源码出处 |
| :--- | :--- | :--- | :--- |
| **品牌强调色** | 默认主蓝 `defaultDayAccentColor` | `#0088FF` | `L56` |
| **画布层 L0** | 列表/对话纯白底 `plainBackgroundColor` | `#FFFFFF` | `L475, 540` |
| **画布层 L0-Grouped** | 分组页冷灰底 `blocksBackgroundColor` | `#EFEFF4` | `L473-474` |
| **表面层 L1** | 分组卡片白底 `itemBlocksBackgroundColor` | `#FFFFFF` | `L484-485` |
| **表面层 L1-Pinned** | 置顶对话轻灰底 `pinnedItemBackgroundColor` | `#F7F7F7` | `L543` |
| **输入框底色** | 行内输入框（占位符 `#B6B6BB`） | `#F2F2F7` | `L530` |
| **交互态 Highlight / Selected** | 列表按压高亮 `#E5E5EA`；列表选中淡蓝底 `#E9F0FA` | 见左 | `L486, 544, 546` |
| **导航/底栏玻璃与降级底** | 模糊叠色 `#F2F2F2 @ 90%`；关闭透明降级底 `#F7F7F7` 混 `14% #FFFFFF` | 见左 | `L419-420, 434` |
| **轻态表面透明阶梯** | 搜索/分段底 `#000000 @ 6%`；反应弱态 `Accent @ 10%`；麦克风电平 `Accent @ 20%`；文本选中 `Accent @ 30%` | 见左 | `L425, 448, 595, 626, 936` |
| **分割线** | 导航栏/列表/对话 `#C8C7CC`；Tab 栏 `#B2B2B2` | 见左 | `L421, 435, 487-488, 541` |
| **文字梯度 T1～T4** | T1 主文 `#000000`；T2 次文 `#8E8E93`（导航副标 `#787878`）；T3 分组头 `#6D6D72`；T4 Tab 未选 `#959595`、静音 `#A7A7AD`、箭头 `#BAB9BE`、占位 `#C8C8CE` | 见左 | `L415-416, 436, 477-478, 483, 489-491, 547-558, 568` |
| **语义色（按角色分列）** | 破坏/红点 `#FF3B30`；警告 `#FF9500`；开关轨道绿 `#35C759`；文本绿 `#26972C`；正向指示/勾选绿 `#00C900`（已读勾 `#21C004`）；在线绿 `#4CC91F` | 见左 | `L422, 467-468, 482, 493, 502, 554, 574` |
| **聊天气泡** | 接收 `#FFFFFF`（无壁纸 `#F1F1F4`，按压 `#D9F4FF`）；Classic 发出 `#E1FFC7`（按压 `#BAFF93`）；Day 发出蓝渐变 `[#57B2E0, #0088FF]` | 见左 | `L78, 96, 591-592, 646-647, 771, 813` |
| **长按 ContextMenu** | 遮罩 `#000A26 @ 20%`；卡片 `#F9F9F9 @ 78%`；分割线 `#3C3C43 @ 20%`；次文 `#000000 @ 50%` | 见左 | `L1043-1052` |

### 1.2 深色主题（Night 纯黑 OLED / Dark Color）6 级海拔梯度

出处：`submodules/TelegramPresentationData/Sources/DefaultDarkPresentationTheme.swift`

| 海拔层级 | 用途 | 色值（HEX / Alpha） | 源码出处 |
| :--- | :--- | :--- | :--- |
| **L0 底层纯黑** | 主画布 `blocksBackgroundColor` / `plainBackgroundColor` / `chatList.backgroundColor` | `#000000` | `L417, 419, 484` |
| **L0.5 输入槽/列表按压** | 行内输入框 `#0F0F0F`、列表按压 `#121212`、底部按钮板 `#141414 @ 85%` | `#0F0F0F ~ #141414` | `L474, 488, 716` |
| **L1 分组卡片/置顶/弹窗底** | `itemBlocksBackgroundColor` / `modalBlocksBackgroundColor` / `pinnedItemBackgroundColor` | `#1C1C1D` | `L376, 418, 428, 487, 750` |
| **L1.5 导航栏/接收气泡** | 模糊底与接收气泡 `#1D1D1D @ 90%`（无壁纸 `#1F1F1F`；不透明降级底 `#1D1D1D` 混 `10% #000000`） | `#1D1D1D @ 90%` | `L349-350, 364, 524, 530, 603` |
| **L2 悬浮菜单/搜索槽** | `contextMenu.backgroundColor` `#252525 @ 78%`；搜索栏 `#272728` | `#252525 ~ #272728` | `L456, 509, 772` |
| **L3 模态分组卡片/高亮态** | `itemModalBlocksBackgroundColor` `#2C2C2E`；按压高亮 `#313135`；开关关轨 `#39393D` | `#2C2C2E ~ #39393D` | `L409, 429-430` |
| **分割线** | 统一半透明暖灰 `separatorColor`（避免暗底刺眼白线） | `#545458 @ 55%` | `L351, 365, 431-432, 485` |
| **轻态表面叠层** | 分段底 `#FFFFFF @ 11%` / 选中 `#FFFFFF @ 36%`；半透明输入底 `#FFFFFF @ 14%` | 见左 | `L355-356, 673` |
| **文字梯度** | 主文 `#FFFFFF`；次文 `#98989E`（对话预览 `#8D8E93`）；禁用/占位 `#8F8F8F` / `#4D4D4D`；导航/气泡次文 `#FFFFFF @ 50%`；箭头 `#FFFFFF @ 28%` | 见左 | `L345-346, 421-427, 433, 474, 493` |
| **强调与语义色（按角色）** | 纯黑默认强调 `#FFFFFF` / Dark Color 主蓝 `#3E88F7`；发出蓝渐变 `[#61BCF9, #0088FF]`（或紫蓝 `#A256BF → #9047FF → #0771FF`）；**降刺眼错误红 `#EB5545`**；开关绿 `#67CE67`；文本绿 `#28B772`；正向勾选绿 `#08A723` | 见左 | `L7, 60-64, 411-412, 424-426, 568` |
| **ContextMenu 遮罩** | 背景压暗 `dimColor` | `#000000 @ 60%` | `L771` |

### 1.3 深蓝着墨主题（Night Tinted）HSB 算法派生体系

出处：`submodules/TelegramPresentationData/Sources/DefaultDarkTintedPresentationTheme.swift:6, 531-555`

以单一强调色（默认 `#2EA6FF`）通过 **HSB 乘数公式** 自动派生整套低饱和深色阶梯，无需手工维护多套皮肤表：

| 派生角色 | 源码 HSB 乘数公式（基于 `#2EA6FF`） | 换算实得 HEX | 源码行号 |
| :--- | :--- | :--- | :--- |
| 底层画布 `additionalBackgroundColor` | `H×1.024, S×0.573, B×0.18` | `#18232E` | `L533` |
| 卡片/导航/Tab 底 `mainBackgroundColor` | `H×1.024, S×0.585, B×0.25` | `#213040`（毛玻璃 `@90%`） | `L531, L575` |
| 按压高亮 `mainSelectionColor` | `H×1.030, S×0.585, B×0.12` | `#10171F` | `L532` |
| 分割线 `mainSeparatorColor` | `H×1.033, S×0.426, B×0.34` | `#384657` | `L534` |
| 次要文字基底 `mainSecondaryTextColor` | `H×0.956, S×0.170, B×1.00` 再 `@50%` | `#DBF5FF @ 50%` | `L537, L636` |
| 分组头文字 `mainFreeTextColor` | `H×1.019, S×0.097, B×0.56` | `#83898F` | `L538` |
| 输入框内底 `inputBackgroundColor` | `H×1.020, S×0.609, B×0.15` | `#131D26` | `L554` |
| 破坏/错误色 | 柔和珊瑚红（防暗底荧光眩光） | `#FF6767` / `#EF5B5B` | `L563, L640` |

### 1.4 配色自适应保护机制
- **强调色亮度钳制**：浅色主题若 `accentColor.lightness > 0.705`，强制压暗至 `min(B, 0.60)` 且饱和度 `×1.1`（`DefaultDay:106-109`）；深色非单色强调色强制下限 `max(B, 0.55)`（`DefaultDark:93-95`）。
- **气泡前景反色阈值**：浅色平均亮度 `> 0.705` 用黑字 `#000000`，否则用白字 `#FFFFFF` + 次文 `#FFFFFF@65%`（`DefaultDay:186, 230-231`）；深色阈值 `> 0.735` 切黑字（`DefaultDark:162-174`）。
- **同色相微渐变优于大跨度渐变**：发出气泡 `[#57B2E0 → #0088FF]`（浅）与 `[#61BCF9 → #0088FF]`（深）仅在明度与冷暖上微移，克制且具层次感。

---

## 2. 布局令牌与双代材质体系

### 2.1 对话列表行高、头像、字号与缩进（Dynamic Type 基准缩放）

出处：`submodules/ChatListUI/Sources/Node/ChatListItem.swift`、`submodules/ItemListUI/Sources/ItemListItem.swift`

| 维度 | Telegram 实测值 | 动态计算规则与说明 | 源码出处 |
| :--- | :--- | :--- | :--- |
| **标准字号基准** | `17.0pt`（7 档：`14/15/16/17/19/23/26pt`） | 副标签 7 档 `11/12/13/14/16/20/23pt`；分组头 `floor(base × 13/17)` ≈ `13pt` | `ItemListItem.swift:172-212` |
| **对话标题 / 预览** | 标题 `16.0pt Semibold`；预览 `15.0pt Regular` | `floor(base × 16/17)` / `floor(base × 15/17)` | `ChatListItem.swift:2601-2602` |
| **头像直径分级** | 标准 **`60.0pt`**；紧凑 `40.0pt`；侧栏内联 `18.0pt` | `min(60.0, floor(baseDisplaySize × 60/17))`（锁死上限防超大字号挤爆行宽）；首字母 `floor(d × 26/60)` ≈ `26pt` | `ChatListItem.swift:527, 2294-2304, 2874-2882` |
| **水平边距与左缩进** | 左外距 `16.0pt`（社区 `10.0pt`）；左内容总缩进 **`84.0pt`**（`24+60`）；紧凑 `57.0pt`（`17+40`）；右外距 `18.0pt` | 右侧略宽 `18pt` 为时间/角标留呼吸感；侧栏内容缩进 `18.0pt` | `ChatListItem.swift:529, 2875-2902, 4066` |
| **动态行高公式** | 常规 3 行 **≈ `76pt`**；2 行紧凑 `titleH + lineH×(1...2) + 24.0` | 常规：`8×2 + 1 - 21 + titleH + 3×lineH + (-1) + (-3)`，以轻微负间距收紧行盒提高信息密度 | `ChatListItem.swift:4457-4477` |
| **物理 1px 分割线** | **`1.0 / UIScreen.main.scale`**（@2x `0.5pt` / @3x `0.333pt`） | 非置顶行左缩进对齐文本列 `leftSeparatorInset`；末条置顶行通栏展示 | `ChatListItem.swift:586, 1129, 5929` |
| **高亮与角标** | 滑操高亮静止圆角 `24.0pt`（常态 `0pt`）；对话未读角标直径 `22.0pt`（定时 `24.0pt`） | 滑动展开时行底圆角化，强化卡片抽离空间感 | `ChatListItem.swift:2897-2898, 5994-5996` |

### 2.2 圆角与间距令牌

| 组件 / 场景 | 实测圆角 / 间距 | 源码出处 |
| :--- | :--- | :--- |
| **聊天气泡圆角** | 主圆角 `mainRadius = 16pt`；连续同人消息合并辅角 `auxiliaryRadius = 8pt`；完整尾角门槛 `14pt`；描边 `1.0pt` | `PresentationThemeSettings.swift:579, 594-595`；`ChatMessageBubbleImages.swift:29, 442-443, 467` |
| **分组列表区段间距** | 段顶/段底外距 `22.0pt`；首行顶距 `UIScreenPixel + 16.0pt` | `ItemListItem.swift:84, 90, 119` |
| **长按菜单** | 传统圆角 `14.0pt`；液态玻璃容器 **`min(30.0, height × 0.5)`**；项高亮胶囊 `min(20.0, height × 0.5)`；最小宽 `250.0pt`；分组分隔条高 `8.0pt` | `ContextActionsContainerNode.swift:89, 184, 191, 213`；`ContextControllerActionsStackNode.swift:1156, 1613` |
| **撤销提示条（Undo）** | 面板圆角 **`25.0pt`**；图标 `24×24pt` / 缩略图 `34×34pt` / 多头像 `28×28pt` | `UndoOverlayControllerNode.swift:186, 475, 1394, 1577` |
| **悬浮按钮/胶囊** | 真胶囊 `height × 0.5`；独立圆形关闭/搜索钮 `48×48pt` | `TabBarComponent.swift:186, 254, 290, 309` |

### 2.3 导航栏、TabBar 与两代材质架构（传统条件模糊 vs 新版液态玻璃）

同一仓库（`4334a02`）中并存两代栏实现，设计参考时必须区分代际：

1. **传统兼容代（`TabBarNode` + `ChatListNavigationBar` + `NavigationBackgroundView`）—— 核心借鉴无障碍三条件降级**：
   - 导航栏主内容高 `44.0pt`（附加分组栏 `46.0pt`）；Tab 栏竖排项高 `45.0pt`（横排 `34.0pt`），Pointer 热区 `90×50pt`，Lottie 图标区 `51×51pt`，角标最小高宽 `18.0pt`（`TabBarNode.swift:17,40,44,190,496`；`ChatListNavigationBar.swift:589,759,850`）。
   - **三条件无障碍模糊门控**（`NavigationBackgroundView.swift:5,35,67-95,218-245`）：栏背景并非无条件全开模糊，而是**同时满足** ① `enableBlur == true`、② `!UIAccessibility.isReduceTransparencyEnabled`（未开启系统降低透明度）、③ `(color.alpha > .ulpOfOne && color.alpha < 0.95) || forceKeepBlur`，否则自动降级为纯色底。
   - **SwiftUI 合规转译**：不复刻其过滤私有子层滤镜的实现，直接用 `.background(.thinMaterial)` 叠半透明主题色，并在 `@Environment(\.accessibilityReduceTransparency)` 为 `true` 时回退纯色 `Tokens.Colors.card` / `background`。
2. **现行 13.x 液态玻璃代（`TabBarComponent` + `TabBarItemsLayout` + `GlassBackgroundComponent` + `EdgeEffect`）**：
   - **悬浮胶囊尺寸**：胶囊总厚 `62.0pt`（内距 `4.0pt` + 单项选中胶囊 `54.0pt`）；最大宽 `min(500.0, availableWidth)`；侧边距随项数自适应（`≤4` 项 `24.0pt`、`>4` 项收窄至 `15.0pt`）；独立圆形搜索钮 `48×48pt`（间距 `8.0pt`）；Tab 角标 `12pt Medium`（上下 `2pt`/左右 `4pt`）；选中指示器为 `LiquidLensView` 透镜滑动（`TabBarItemsLayout.swift:14,84-86,108-111`；`TabBarComponent.swift:176,254,334,607,886`）。
   - **玻璃着墨与无缝混色**：`.regular` 浅色叠白 `@10%` / 深色叠白 `@2.5%`；`.clear` 深色补黑 `@28%` 保证白字可读；`TintColor.blended(from:to:fraction:isDark:)` 在 RGBA 线性插值防材质跳变（`GlassBackgroundComponent.swift:317-367`）。
   - **滚动边缘渐进模糊 `EdgeEffect`**：用 `EdgeEffectView` + `VariableBlurView`（默认 `blurRadius: 1.0, alpha: 0.75`）配合自定义 `GradientStop` 让列表内容在悬浮底栏与顶栏后柔和隐没（`EdgeEffect.swift:23-29,63-92`）。

---

## 3. 动画系统：物理弹簧、转场曲线与 6 阶段长按 Morph

### 3.1 物理弹簧参数总表（含 SwiftUI 精确换算）

出处：`Display/Source/NavigationTransitionSpring.swift:17-43`（源码直接给出与 SwiftUI `Spring(duration:bounce:)` 的换算：`response = duration`，当 `bounce ∈ [0, 1]` 时 `dampingRatio = (bounce == 0 ? 1.0 : 1.0 - bounce)`）。

| 场景档位 | Telegram 源码精确参数 | 等效 SwiftUI 公开写法 | 物理表现 | 源码出处 |
| :--- | :--- | :--- | :--- | :--- |
| **点击导航 Push/Pop（`.noninteractive`）** | `dampingRatio: 1.0, response: 0.30s` | `.spring(response: 0.30, dampingFraction: 1.0)` | **临界阻尼、零过冲**（$\omega \approx 20.94$，`stiffness≈438.6, damping≈41.89`） | `NavigationTransitionSpring.swift:29` |
| **手势松手续滑（`.interactive`）** | `dampingRatio: 0.85, response: 0.30s`（继承初速度） | `.interactiveSpring(response: 0.30, dampingFraction: 0.85)` | 轻微欠阻尼、自然承接松手惯性 | `NavigationTransitionSpring.swift:31`、`NavigationTransitionCoordinator.swift:861` |
| **拖拽跟手追踪（`.tracking`）** | `dampingRatio: 0.85, response: 0.08s`（`overshoots: false`） | `.interactiveSpring(response: 0.08, dampingFraction: 0.85)` | 80ms 极快响应，消除手指抖动且几乎零延迟 | `NavigationTransitionSpring.swift:33`、`NavigationTransitionCoordinator.swift:554` |
| **大卡片展开回位 / 新版 Tab 胶囊** | `duration: 0.40s, bounce: 0.12`（`dampingRatio = 0.88`）；Tab `spring(duration: 0.40)` | `.spring(duration: 0.40, bounce: 0.12)` | 大面积组件略长周期，避免生硬瞬移 | `NavigationTransitionCoordinator.swift:1040`、`TabBarComponent.swift:728` |
| **长按菜单提取与弹出** | `animateSpring(duration: 0.42, damping: 104.0)`；二级切换 `0.30s`/`0.45s .spring` | `.spring(response: 0.38, dampingFraction: 0.86)`（近似） | 高刚度大阻尼快速到位，极轻微收尾弹性 | `ContextControllerExtractedPresentationNode.swift:1656`、`ContextControllerActionsStackNode.swift:920,1588` |
| **通用自定义布局与左滑回弹** | `customSpring(mass: 5, stiffness: 900, damping)`；`ItemListRevealSpring(0.50s, 1.0)` | `Animation.interpolatingSpring(...)` | 32 槽位归一化采样缓存；静止门槛 `dx<0.001 && v<0.01` | `ContainedViewLayoutTransition.swift:49,235`、`ItemListRevealMotion.swift:9-38` |

### 3.2 转场曲线、视差与时长梯度矩阵

| 梯度 / 对象 | 时长与曲线 | 典型用途与细节 | 源码出处 |
| :--- | :--- | :--- | :--- |
| **极速显隐** | `0.05s ~ 0.14s`（`easeInOut`/线性） | 菜单初始淡入 `0.05s`、Portal 跨层交接 `0.10s`、Undo 倒计时刷新 `0.12s`、旧导航标题淡出 `0.14s`（退快进慢） | `ContextControllerExtractedPresentationNode:1701`、`UndoOverlayControllerNode:1763`、`ChatListNavigationBar:809` |
| **微反馈态** | `0.15s ~ 0.24s` | 菜单高亮进 `0.16s`/退 `0.20s`；旧版 Tab 图标微压回弹 **`1.0 → 0.87 (0.10s) → 1.0 (0.14s)`**（总 `0.24s`） | `ContextControllerActionsStackNode:1160,1208`、`TabBarNode.swift:595-597` |
| **常规状态切换** | `0.25s ~ 0.30s`（`easeInOut`） | 搜索框展开 `0.25s`、新标题淡入 `0.30s`、列表行高亮淡出 `0.30s` | `TabBarComponent:184`、`ChatListNavigationBar:881`、`ChatListItem:1435` |
| **标准滑动曲线 `.slide`** | `0.30s` **`cubic-bezier(0.33, 0.52, 0.25, 0.99)`** | 前段快启、后段极缓停靠（`y2 = 0.99`），用于导航推入与面板滑入 | `Transition.swift:174-176`、`ContainedViewLayoutTransition.swift:52-54` |
| **导航视差、遮罩与重抓** | 底页视差 `0.3`；遮罩 `black @ 10%`；顶页阴影 `radius 12, alpha 0.04, offset (0,-3)`；完成阈值 `0.5`；重抓防误触延迟 `0.25s` | 极克制阴影与压暗防脏污；转场中允许伸手「接住」切回 `.tracking` 弹簧反向拖回 | `NavigationTransitionCoordinator.swift:156-163,258,345,485,529` |

> **关键防抖与速度连续性工程经验**：
> - `ContainedViewLayoutTransition.swift:12-42`：禁止比对派生的 `CALayer.frame` 判断是否触发动画（浮点舍入如 `7/3` 会引发每帧重启动画抖动），应直接比对底层 `position` 与 `bounds`。
> - `NavigationSpringCurve.swift:15,83-85`：手势反向打断时调用 `retargeted(at:to:spring:)` **继承当前帧位置与瞬时速度**重算，绝不将初速度清零；静止收敛阈值 `abs(dx) < 0.0005 && abs(v) < 0.005`。

### 3.3 端到端 6 阶段长按 Morph 管线（va 前端 + hp 后端完整衔接）

1. **阶段 1 — 左边缘避让与防误触延迟（`0 ~ 120ms`）**：`ContextGesture.swift:77,131,137` 判断 `windowLocation.x < 8.0` 直接 `.failed` 让权给系统返回；`beginDelay = 0.12s` 过滤普通点击与快速滚动，期间界面零抖动。
2. **阶段 2 — 蓄力渐进预览（`120ms ~ 320ms`）**：`DisplayLinkAnimator(duration: 0.2, 0 → 1)`（`ContextGesture.swift:143,195-251`）逐帧驱动源视图轻微缩放前馈；`320ms` 前抬手或划走则平滑回弹原状。
3. **阶段 3 — 手势夺权与比例补偿提取**：进度达 `1.0` 立即 `cancelOtherGestures` / `cancelParentGestures`（`ContextGesture.swift:159-166`），通过 `takeView()`（`ContextController.swift:413-427`）提取节点；若源视图处于缩放 Sheet 中，计算 `detectedScale = visualWidth / modeledWidth` 施加 `CATransform3DMakeScale`，消除提取瞬间突然弹大的跳帧（`ContextControllerExtractedPresentationNode.swift:811-821`）。
4. **阶段 4 — Portal 跨层无缝交接**：克隆层提前淡入、源包装层延迟 `0.12 × duration` 淡出（单次淡变 `0.10s`，`L1698-1713`），杜绝镂空闪烁。
5. **阶段 5 — 液态形变与弹簧弹出**：源轮廓圆角平滑形变至菜单容器 `min(30.0, height × 0.5)`，位移与缩放走 `additive` 弹簧（`duration: 0.42s, damping: 104.0`），背景同步叠暗 `#000A26@20%`（浅）/ `#000000@60%`（深）与高斯模糊（`L1006-1065, 1656-1657`）。
6. **阶段 6 — 连续滑选与原位归还**：手指不抬即可滑选菜单项（高亮胶囊 `0.16s` 跟随）；二级子菜单右滑超过卡片宽 **`20%`** 可交互返回上一级（不足则 `0.45s .spring` 回弹，`ContextControllerActionsStackNode.swift:1574-1589`）；关闭时调用 `putBack()`（`ContextController.swift:428`）按原坐标交还列表。

---

## 4. 交互模式、触觉分级、Undo 机制与学习场景取舍

### 4.1 边缘返回仲裁与列表滑操力学
- **边缘返回手势仲裁**（`InteractiveTransitionGestureRecognizer.swift:5-59,83-200`）：边缘触发区默认 `edgeWidth = 16.0pt`（区别于长按绝对禁区 `< 8pt`），`delaysTouchesBegan = false` 不吞点击；普通区横向位移 `2.0pt` 触发，导航按钮可提高防漂移阈值；下拉关闭超过 `10.0pt` 锁定主轴；沿视图父链实施三级横向让权（`.none` 全屏返回 / `.some` 仅保留边缘返回、中段让给横向滚动 / `.strict` 彻底禁用）。
- **两段式列表滑操（Reveal Options）**（`ItemListRevealMotion.swift:47-76`）：按钮基准宽 `50pt`、间距 `10pt`、边缘距 `10pt`；**确认阈值**非破坏为 `max(open + 20, width × 0.525)`，破坏性（删除）刻意拉高至 `width - 29` 防误删；**武装阈值** `width × 0.75` 进入“松手即执行”；超拉阻尼采用 `0.7` 次幂非线性压缩，大屏边缘缓冲 `90pt`（375pt 屏 `75pt`）。

### 4.2 11 级触觉反馈体系与预热释放

出处：`submodules/Display/Source/HapticFeedback.swift:21-143`

| 触觉类型 | 对应 API 与强度 | 典型场景 |
| :--- | :--- | :--- |
| `tap()` | `UISelectionFeedbackGenerator.selectionChanged()` | 分段/标签切换、滚动选项刻度、句子轻点 |
| `veryLight` / `click05` | `UIImpactFeedbackGenerator` @ **`intensity: 0.3`** | 极轻机械咔哒（查词高亮、滑块刻度、微小吸附） |
| `click06` | `UIImpactFeedbackGenerator` @ **`intensity: 0.4`** | 克制确认（折叠/展开触发） |
| `light` / `soft` | `.light` / `.soft` | Tab 点击、长按预备提示、点赞/收藏反馈 |
| `medium` / `rigid(intensity)` | `.medium` / `.rigid` | 列表深滑武装态、闪卡划过阈值、录音上滑锁定 |
| `heavy` | `.heavy` | 破坏性确认、关键边界碰撞 |
| `success()` / `error()` | `UINotificationFeedbackGenerator`（`.success`/`.error`） | 听写/拼写/配对正误判定、同步成功/网络失败 |

> **关键工程细节**：手势进入前主动调用 `prepareTap()` / `prepareImpact(_:)` 预热 Taptic Engine 消除首震延迟；对象销毁时将底层实现延迟 `1.0s` 释放，防止触发瞬间实例销毁导致系统截断震动。

### 4.3 底部可撤销 Toast（Undo Overlay）与语音录制闭环
- **Undo Overlay**（`UndoOverlayControllerNode.swift:272,1153,1577-1581,1763`）：圆角 `25.0pt` 深色毛玻璃悬浮条，**普通提示展示 `3s`，带撤销按钮的破坏性操作（删除/归档）展示 `5s`**，配圆环倒计时与 `0.12s` 数字淡入。用“立即执行 + 5s 可撤销”取代高频二次确认 Alert，大幅减少打断心流。
- **语音录制闭环**（见图 2）：按住麦克风触发呼吸光晕与左滑取消轨，上滑进入独立悬浮锁头胶囊即可松手免提长录。

### 4.4 面向英语学习场景的克制取舍表

本 App 核心场景是**专注式阅读、听写、闪卡与口语练习**，并非重度社交 IM，所有借鉴均需过「学习心流」过滤器：

| Telegram 模式 | 本 App 学习场景适用度 | 明确取舍与落地边界（方案 A） |
| :--- | :---: | :--- |
| **可中断、可重抓的跟手弹簧** | 高（推荐） | 直接赋能闪卡拖拽（`StudyFlashcardView` / `StudyCardGesture`）与查词/语法 Sheet，保证动画中全程可打断。 |
| **8pt 边缘避让 + 极轻触觉长按** | 高（推荐） | 课文句行已有 `hold.minimumPressDuration = 0.2`（`LessonSentenceText.swift:112`），补齐左边缘 `8pt` 忽略区 + `veryLight(0.3)` 触觉，既防误触返回又提升查词确认感；普通菜单优先用系统 `.contextMenu`。 |
| **Undo Toast 5s 可撤销条** | 高（推荐） | 用于「移出生词本 / 删除对话历史 / 清空离线缓存」，替代阻断式 Alert。 |
| **条件模糊 + 无障碍降级** | 高（推荐） | 本 App 已在 `RootTabView`、`FlashcardView` 接入 `accessibilityReduceMotion`；后续引入 Material 必同步补齐 `accessibilityReduceTransparency`。 |
| **语音上滑免提锁定** | 中（局部参考） | 保留现有 `Tokens.Motion.recordingPulse`（2.0s）呼吸光晕，若未来支持长段口语跟读可叠加「左滑取消 + 上滑锁定」，但**必须保留显式停止按钮**。 |
| **双向列表隐藏滑操** | 低（审慎） | 课程列表/生词本至多试验单向轻滑「离线缓存 / 移除」，且**必须保留显式可见按钮入口**，不把学习主动作藏在纯手势里。 |
| **全屏手势劫持 / 花哨壁纸 / 下拉隐藏归档** | 不采纳 | 破坏学习界面安静感与系统原生可预期性，明确排除。 |

---

## 5. Figma UI Kit 内部实测数据与官方源码核对

本章节基于 2026-12-24 通过 Playwright 登录 Figma 编辑器实测打开社区文件 `1342906900898425723`（*Telegram IOS UI Kit* by Nursey，`CC BY 4.0`，基于 Telegram 26/2 非官方临摹）提取的第一手数据，并与第 1～4 章官方源码逐项校验。**差异项一律以官方源码为准**。

### 5.1 内部截图与资产总览（29 页 / 23 分类 / 1231 个组件）

| 序号 | Figma 内部实测截图（`v2/assets/`） | 观察重点 |
| :-: | :-: | :--- |
| F1 | ![Figma 编辑器总览与 Styles 面板](v2/assets/figma-telegram-uikit-editor-overview.png) | **编辑器总览与 Styles**：左侧 29 页（6 展示页 + 23 组件源页，共 1231 组件，SF Symbols + 自制 600+ 字符 `iostgico` 字体）；右侧 12 组 iOS Dynamic Type `Text styles`（Large Title ～ Caption2 + Symbols）。 |
| F2 | ![Figma Colors 变量表（61 项）](v2/assets/figma-telegram-uikit-variables.png) | **`Colors` 变量集合（61 项 × 4 模式）**：覆盖 `Light`、`Dark`、`IC - Light`（增强对比浅色）、`IC - Dark`（增强对比深色）四模式。 |
| F3 | ![Figma Kit 变量表与 Liquid Glass 参数（16 项）](v2/assets/figma-telegram-uikit-variables-kit.png) | **`Kit` 变量集合（16 项）**：含 `Scroll Edge Effect Blur Radius = 10` 及 7 项 Figma Liquid Glass 模拟参数（Light Angle `-45°` / Opacity `60` / Refraction `100` / Depth `16` / Dispersion `0` / Frost `7` / Splay `6`）。 |
| F4 | ![Figma Lists 组件源页](v2/assets/figma-telegram-uikit-lists-components.png) | **`Lists` 组件源页**：含 `Row - Chats`、`Row with Swipe Actions`（iOS 26 风格 3 枚独立圆钮滑操）、`Section Title`、`_Separator` 等原子件。 |
| F5 | ![Figma Chat List Examples 示例页](v2/assets/figma-telegram-uikit-chatlist-examples.png) | **`Chat List Examples` 页面**：5 组 `402×874`（iPhone 16 Pro）整屏范例，覆盖底栏、多选编辑、Contextual Menu、Stories + 归档与搜索展开态。 |

### 5.2 `Colors`（61 项）与关键几何尺寸：Figma 实测 vs 官方源码核对

实测证实：该社区稿的 `Colors` 本质上**直接继承 Apple iOS 26 HIG 系统四模式色板**，并非逐项照录 Telegram 源码；切勿直接用社区色值覆盖官方真值：

| 对比项 | Figma `Light` / `Dark` | Figma 高对比 `IC-Light` / `IC-Dark` | Telegram 官方源码实测（浅 / 深） | 核对判定（以官方为准） |
| :--- | :--- | :--- | :--- | :--- |
| **品牌主蓝** | `#0088FF` / `#0091FF` | `#1E6EF4` / `#5CB8FF` | `#0088FF` / `#3E88F7`（Tinted `#2EA6FF`） | 浅色一致 / **深色差异**（官方更柔和） |
| **语义红** | `#FF383C` / `#FF4245` | `#E9152D` / `#FF6165` | `#FF3B30` / `#EB5545`（Tinted `#FF6767`） | **差异**（官方 OLED 明显降饱和） |
| **语义绿** | `#34C759` / `#30D158` | `#008932` / `#4AE968` | 开关 `#35C759` / `#67CE67`；勾选 `#00C900` / `#08A723` | 浅近似 / **深色差异** |
| **主画布 / 分组底** | 主 `#FFFFFF`/`#000000`；分组 `#F2F2F7`/`#000000` | 分组 `#EBEBEF`/`#000000` | 主 `#FFFFFF`/`#000000`；分组 `#EFEFF4`/`#000000` | 主底一致 / **浅分组底差 3 色阶** |
| **卡片 / 模态表面** | `#FFFFFF`/`#1C1C1E`；模态 `#2C2C2E` | `#242426` / `#363638` | `#FFFFFF`/`#1C1C1D`；模态 `#2C2C2E` | 模态一致 / 深主卡微差 1 通道 |
| **次要文字** | `#3C3C43@60%` / `#EBEBF5@60%` | `@80%` / `@70%` | 实色 `#8E8E93` / `#98989E`（气泡 `#FFFFFF@50%`） | **差异**（半透明 vs 官方列表实色） |
| **分割线** | 实色 `#C6C6C8`/`#38383A`；透明 `000@12%`/`FFF@17%` | 同左 | `#C8C7CC` / `#545458@55%` | **差异**（官方深色更清晰） |
| **发出气泡默认色** | `#EFFEDD` / `#DB34F2` | `#B02FC2` / `#EA8DFF` | `#E1FFC7` / 蓝渐变 `[#61BCF9, #0088FF]` | **明显差异（以官方为准）** |
| **悬浮胶囊 TabBar 高度** | 本体 **`62pt`**（左右内距 `4pt`、上下 `3pt`、外侧距固定 `25pt`） | — | 本体 **`62.0pt`**（四边 `4.0pt`；`≤4` 项侧距 `24pt`，`>4` 项 `15pt`） | **总高完全一致** / 侧距官方自适应更合理 |
| **对话列表行高** | 固定 **`78pt`**（左距 `10pt`、右距 `16pt`） | — | 17pt 字号动态结算 **≈ `76pt`**（左缩进 `84pt`） | 微差（+2pt，官方动态弹性） |
| **底部工具栏按钮间距** | `Horizontal gap = 12pt`（容器 `402×68pt`） | — | 独立圆钮 `48×48pt` + 间距 `8.0pt` | 差异（12pt vs 官方 8pt） |

> **Figma 实测对本 App 的独特增量价值**：社区稿完整保留了 iOS 26 的 **4 模式无障碍高对比度映射（`IC - Light` / `IC - Dark`）**（如主蓝加深/提亮至 `#1E6EF4`/`#5CB8FF`、次文不透明度从 `60%` 抬至 `80%/70%`）。本 App 后续可借 SwiftUI `@Environment(\.colorSchemeContrast)` 按同样思路扩展高对比度无障碍模式。

---

## 6. 本 App Design Tokens 逐项对照、未 Token 化清单与路线图

> **本节执行统一裁决口径**：所有「默认建议」均严格遵循开篇裁定的 **方案 A（Speaker-First 渐进增强）**；涉及大改版互斥项以 `[方案 B 备选]` 单列，避免任何自相矛盾。现状基线核对自 `origin/main`（`424ee6f`）。

### 6.1 颜色令牌对照（`Tokens.Colors`）

| 令牌项 | 本 App 现值与出处 | Telegram 官方实测值 | 方案 A 默认建议 | `[方案 B 备选]` 差异项 |
| :--- | :--- | :--- | :--- | :--- |
| `Colors.primary` | 浅/深 `#007AFF`（`Tokens.swift:12`） | 浅 `#0088FF`；深 `#3E88F7` / Tinted `#2EA6FF` | **保留不变**：`#007AFF` 在 `#131313` 上 `4.63:1`，且保住白字主按钮 `4.02:1`（提亮会令按钮白字劣化至 `3.46:1`）。 | 拆分 `primaryFill(#007AFF)` 与深色链接色 `accentText(#3E88F7)`。 |
| `Colors.background` | 浅 `#FFFFFF` / 深 `#131313`（`Tokens.swift:13`） | 浅 `#FFFFFF` / 分组 `#EFEFF4`；深 `#000000` | **保留不变**：炭黑 `#131313` 降低长时英文阅读晕光与 OLED 拖影；**不在深色混入纯黑 `#000000`**。 | 全局深色迁至 OLED `#000000` 并新增 `groupedBackground`（浅 `#EFEFF4` / 深 `#000000`）。 |
| `Colors.card` | 浅 `#F8F8F8` / 深 `#262626`（`Tokens.swift:14`） | 浅 `#FFFFFF`；深 L1 `#1C1C1D` / L3 `#2C2C2E` | **保留不变**：Speaker 两级温和阶梯清晰稳定；仅在弹窗/查词浮层确需拉开层级时，于炭黑家族内补 `elevatedSurface`（浅 `#FFFFFF` / 深 `#2E2E2E`）。 | 深色 L1 改 `#1C1C1D`、L3 模态卡 `#2C2C2E` + `floatingSurface`。 |
| `Colors.surfaceBlue` | 浅 `#E6F2FF` / 深 `#00254D`（`Tokens.swift:15`） | 浅反应底 `Accent @ 10%` / 选中 `#E9F0FA` | **保留不变**：与 `#007AFF` 严格配对，多层卡片上比纯 alpha 更可控。 | — |
| `Colors.textPrimary` | 浅 `#131313` / 深 `#FFFFFF`（`Tokens.swift:16`） | 浅 `#000000` / 深 `#FFFFFF` | **保留不变**：`#131313` 较纯黑略柔和，适合长篇课文阅读。 | — |
| `Colors.textSecondary` | 浅 `#D7D7D7` / 深 `#4C4C4C`（`Tokens.swift:17`） | 浅 `#8E8E93`（分组头 `#6D6D72`）；深 `#98989E` | **P0 强烈建议原地修正**：现值对比度仅 `1.44:1` / `2.16:1`（卡片上 `1.76:1`），直接修正为 **浅 `#6D6D72`（`5.15:1` / 卡上 `4.85:1`）** 与 **深 `#98989E`（`6.48:1` / 卡上 `5.28:1`）**，同步清理业务页 `textPrimary.opacity(0.62~0.65)` 绕行；旧极弱灰仅留作显式禁用态（**不另造 `textMuted` 防令牌膨胀**）。 | 若短期受历史快照回归约束无法改原值，可设临时迁移期别名并定下线日期。 |
| `Colors.textTertiary` | Asset `TextTertiary`：浅 `#68736A` / 深 `#94A598`（`Tokens.swift:29`） | 无独立第三级色（以中性灰分层） | **P0 评估收敛中性灰**：消除历史遗留冷绿偏色，收敛至中性灰（浅 `#8E8E93` / 深 `#8D8E93`）并撤除 Asset Catalog 分散定义。 | — |
| `Colors.border` + 新增 `separator` | 浅 `#F2F2F2` / 深 `#393939`（`Tokens.swift:23`） | 浅 `#C8C7CC`；深 `#545458 @ 55%` | **保留 `border` 作柔和卡片描边**（注意浅色 `#F2F2F2` 在 `#F8F8F8` 卡上仅 `1.05:1`）；**新增 `separator`**（浅 `#C8C7CC @ 60%` / 深 `#545458 @ 55%`）配合物理 1px 用于列表分隔线。 | — |
| `Colors.success` / `error` | 均浅深同值：`#38AD49` / `#D53F36`（`Tokens.swift:25-26`） | 开关绿 `#35C759`/`#67CE67`；错误 `#FF3B30`/`#EB5545` | **`success` 保持不变**（深底已达 `6.41:1` / `5.22:1`）；**`error` 拆分深色态为 `#EB5545`**（将暗底对比度从 `4.06:1`/`3.31:1` 提升至 `5.24:1`/`4.26:1`）。 | 深色 `success` 同步提亮至 `#48C762`（`8.51:1`）。 |
| `Colors.playerControlsBackdrop` + `scrim` | `#131313 @ 32%`（`Tokens.swift:21-22`） | 媒体底 `#000000 @ 30%~45%`；菜单遮罩 `#000A26@20%` / `#000000@60%` | **保留 `playerControlsBackdrop`**；按需新增 `scrim`（浅 `#000A26 @ 18%` / 深 `#000000 @ 55%`）统一查词/录音蒙层。 | — |

### 6.2 布局、几何、动效与交互令牌对照

| 令牌 / 类别 | 本 App 现值与出处 | Telegram 官方实测值 | 方案 A 默认建议 | `[方案 B 备选]` 差异项 |
| :--- | :--- | :--- | :--- | :--- |
| `Radius`（`card`/`button`/`bubble`） | `16` / `12` / `18pt`（`Tokens.swift:48-50`） | 气泡 `16pt`（连续辅角 `8pt`）；Undo `25pt`；菜单 `14pt` / 新玻璃 `≤30pt` | **保留 `16/12/18` 不变**；全站统一 `.continuous` 曲率圆角；收口 `StudyFlashcardView` 15pt 与 `ChatCompactLayout` 气泡双份漂移（统一指向 `Tokens.Radius.bubble = 18` + `tail = 6`）。 | 新增 `Radius.floating = 24pt`；聊天页引入同发言者连续气泡辅角 `8pt`。 |
| `Spacing` & `Typography` & `Flashcard` | 4pt 网格 `4~32`；14 档 `Metrics` + 7 旧字号；3D 闪卡比例（`Tokens.swift:56-153`） | 17pt 基准 Dynamic Type 缩放；分组外距 `22pt` | **全部保留**：4pt 网格与闪卡参数极佳；列表分组距统一用 `lg(20)`/`xl(24)`，逐步淘汰 7 个旧字号接口。 | — |
| `TabBar` 几何与材质 | `Tokens.TabBar`: `iconSize=18, minimumItemHeight=46, minimumTouchSize=44`；`CapsuleTabBar` 实心底 + `1pt` 边框、单项 `50pt`（`RootTabView.swift:345-368`） | 旧代 `45pt` + 条件模糊；新代总高 `62pt`（`54+4×2`）+ 液态玻璃 + `EdgeEffect` | **P0 先消灭代码与令牌数值漂移**；**P2 局部试验 `.thinMaterial`** + 半透明底色并强制接入 `accessibilityReduceTransparency` 降级，不破坏现有 `RootTabLayout` 防遮挡架构。 | 升级 `.regularMaterial` / iOS 26 `.glassEffect` + 轻投影 + 滚动边缘渐隐 `EdgeEffect`。 |
| `Motion` 物理弹簧体系 | `standard`: `spring(0.35, 0.85)`；`pageTransition`: `easeInOut(0.25)`；`flashcard`: `easeOut(0.30)`；`recordingPulse`: `easeInOut(2.0)`（`Tokens.swift:109-139`） | `.noninteractive (0.30, 1.0)`、`.interactive (0.30, 0.85)`、`.tracking (0.08, 0.85)`、`.slide (0.33, 0.52, 0.25, 0.99)` | **精简 3 档弹簧防碎片化**：保留 `standard (0.35, 0.85)`、`flashcard`、`recordingPulse`；新增 **`snappy (0.30, 1.0)`**（临界阻尼，可试验替换 `pageTransition`）与 **`tracking (0.08, 0.85)`**（闪卡跟手拖动），松手续滑复用 `standard` 或带初速度 `snappy`。 | 再拆分 `snappy(0.28, 1.0)` 与 `interactive(0.30, 0.85)` 两档。 |
| `Motion.tabSelection` | `easeOut(duration: 0.30)` + `matchedGeometryEffect`（`Tokens.swift:122-128`，注记禁改弹簧） | 旧代图标按压 `0.24s`；新代透镜 `spring(0.40)` | **严守既有契约不改胶囊滑动曲线**；P2 可局部试验图标 `1.0→0.87→1.0`（`0.24s`）微压回弹（受 `reduceMotion` 约束）。 | 重签 Figma 动效契约后改为 `.spring(0.32, 0.82)`。 |
| 触觉体系 & Undo Toast | 业务分散、无统一令牌；删除多靠 Alert 或静默 | 11 级 `HapticFeedback` + `prepare()`；`UndoOverlay` `25pt` 3s/5s | **P1 强烈建议新增**：`AppHaptics`（`selection` / `softTick(0.3)` / `impactMedium` / `success` / `error` + `prepare()`）与轻量 `AppUndoToast`（圆角 `24pt`、暗色毛玻璃、5s 撤销）。 | — |

### 6.3 未 Token 化与代码数值漂移总清单（合并审计汇总）

以下 6 项在代码核对中确认为真实存在的硬编码或双份定义漂移，建议在 **P0 阶段优先收口**：

| 序号 | 现状位置 | 现存问题（硬编码 / 数值漂移） | 收口建议（方案 A） |
| :-: | :--- | :--- | :--- |
| 1 | `RootTabView.swift:345` vs `Tokens.swift:160-161` | `CapsuleTabBar` 硬编码 `.frame(minHeight: 50)` 且图标尺寸与 `Tokens.TabBar.minimumItemHeight(46)` / `iconSize(18)` 脱节 | 对齐单一真值，消除 `Tokens.TabBar` 与实际视图数值漂移 |
| 2 | `ChatCompactLayout.swift:16-18` vs `Tokens.swift:50` | `ChatCompactLayout.bubbleCornerRadius = 20` + `tail = 5` 与 `Tokens.Radius.bubble = 18` 双份定义 | 收敛至 `Tokens.Radius.bubble` 单一来源（如 `18pt` 主角 + `6pt` 尾角） |
| 3 | `StudyFlashcardView.swift:251,253` | 释义卡片硬编码 `cornerRadius: 15` | 收口至 `Tokens.Radius.card(16)` 或 `button(12)`，避免孤立数字 |
| 4 | `LessonsView.swift:534,586` | 分隔线硬编码 `.frame(height: 1)` 且填充过淡的 `Tokens.Colors.border` | 新增 `Tokens.Colors.separator` + `1 / displayScale` 物理 1px 线宽 |
| 5 | `RootTabView.swift:343`、`ChatCompactLayout.swift:27` 等 | 因 `textSecondary` 对比度过低，被迫以 `textPrimary.opacity(0.62~0.65)` 绕行 | 修正 `textSecondary` 后统一回切语义令牌，消除散落 opacity |
| 6 | `LessonSentenceText.swift:112` 与全站圆角 | 长按查词 `minimumPressDuration = 0.2` 缺少左边缘 `8pt` 防误触与统一触觉；全站仅局部显式 `.continuous` 曲率 | 长按增补 `x < 8pt` 忽略区 + `AppHaptics.softTick`；卡片/气泡统一 `.continuous` |

### 6.4 分阶段落地路线图（兼容 XCTest 回归测试）

所有视觉与交互改动均须同步保障既有对比度与布局回归测试（如 `Tests/UILayoutAndContrastRegressionTests.swift`）全绿：

1. **P0 — 令牌纠偏与硬编码收口（零布局破坏、收益最高）**
   - 修正 `Tokens.Colors.textSecondary`（浅 `#6D6D72` / 深 `#98989E`）、深色 `error`（`#EB5545`），收敛 `textTertiary` 至中性灰，新增 `separator`（含物理 1px）与按需 `scrim`。
   - 消灭第 6.3 节所列前 5 项硬编码/双份数值漂移；统一 `.continuous` 圆角。
2. **P1 — 物理动效精简分层、触觉统一与 Undo 机制（体感跃迁最大）**
   - 在 `Tokens.Motion` 增补 `snappy(0.30, 1.0)` 与 `tracking(0.08, 0.85)`，优先接入闪卡拖动与查词弹窗；保持 `tabSelection(0.30s easeOut)` 不变。
   - 落地 `AppHaptics`（含 `prepare()` 预热）并接入 Tab、闪卡、听写、拼写、长按查词；课文长按补齐左边缘 `8pt` 避让。
   - 落地 `AppUndoToast`（`24pt` 圆角暗色毛玻璃，5s 可撤销），优化生词本与对话记录删除体验。
3. **P2 — 条件材质与细节试验（经 A/B 验收后推广）**
   - 在 `CapsuleTabBar` 与课程列表局部试验 `.thinMaterial` + `accessibilityReduceTransparency` 无障碍降级、物理 1px 左缩进分隔线与 Tab 图标 `0.24s` 微压回弹，确认不损 Speaker 清爽学习氛围后再推广。
   - 评估基于 `@Environment(\.colorSchemeContrast)` 参考第 5 章 `IC-Light/IC-Dark` 补齐无障碍高对比度色板。

---

## 7. 参考来源与归档索引

1. **本仓库双版原始归档**：
   - va 版（PR #85，226 行）：`docs/design/telegram-ios-design-inspiration-20261224.md` + `docs/design/assets/telegram-ios-appstore-01..04.png`
   - hp 版（PR #88，449 行）：`docs/design/v2/telegram-ios-design-inspiration-20261224.md` + `docs/design/v2/assets/`（5 张 App Store 预览图 + 5 张 Figma 内部截图）
2. **Telegram-iOS 官方源码**（`https://github.com/TelegramMessenger/Telegram-iOS`，commit `4334a025cfdfcbf10ed5d98d5f07914797e7c19f`）：
   - 配色：`DefaultDayPresentationTheme.swift`、`DefaultDarkPresentationTheme.swift`、`DefaultDarkTintedPresentationTheme.swift`
   - 布局与材质：`ChatListItem.swift`、`ItemListItem.swift`、`PresentationThemeSettings.swift`、`ChatMessageBubbleImages.swift`、`ChatListNavigationBar.swift`、`TabBarNode.swift`、`NavigationBackgroundView.swift`、`TabBarItemsLayout.swift`、`TabBarComponent.swift`、`GlassBackgroundComponent.swift`、`EdgeEffect.swift`
   - 动效与长按 Morph：`NavigationTransitionSpring.swift`、`NavigationTransitionCoordinator.swift`、`NavigationSpringCurve.swift`、`ContainedViewLayoutTransition.swift`、`Transition.swift`、`ContextGesture.swift`、`ContextController.swift`、`ContextControllerExtractedPresentationNode.swift`、`ContextControllerActionsStackNode.swift`、`ContextActionsContainerNode.swift`
   - 交互、触觉与撤销：`InteractiveTransitionGestureRecognizer.swift`、`ItemListRevealMotion.swift`、`HapticFeedback.swift`、`UndoOverlayControllerNode.swift`、`ChatListNode.swift`
3. **公开 App Store 预览图**：Apple App Store `Telegram Messenger`（`id=686449807`，v13.5.1，发布于 2026-12-14）。
4. **Figma 社区公开参考（非官方）**：`https://www.figma.com/community/file/1342906900898425723/telegram-ios-ui-kit`（作者 Nursey，基于 Telegram 26/2，`CC BY 4.0`，2026-12-24 实测提取）。
5. **本 App 现行设计基线**（`origin/main` `424ee6f`）：
   - `Core/DesignSystem/Tokens.swift`、`AppCardStyle.swift`、`AppButtonStyle.swift`、`AppInputStyle.swift`、`AppToggleStyle.swift`
   - `App/RootTabView.swift`、`App/RootTabLayout.swift`
   - `Features/Chat/ChatCompactLayout.swift`、`Features/Study/StudyFlashcardView.swift`、`Features/Lessons/LessonsView.swift`、`Features/Lessons/LessonSentenceText.swift`
