# 方案 B 批次 B2（材质底栏与液态玻璃）实施计划

## 1. Context（背景、基线、分支同步与执行红线）

- **目标**：在方案 B 批次 B1（三主题色板与对比度守卫底座，已合入 `main`）的基础上，依据 `docs/design/telegram-design-merge-version-20261225.md` **第 2 章（布局令牌与双代材质体系）及第 2.3 节液态玻璃规范**，将全站底部胶囊导航栏与根布局升级为**悬浮液态玻璃胶囊架构**：
  1. 收口 `Tokens.TabBar` 与 `CapsuleTabBar` 的数值漂移，对齐 13.x 悬浮胶囊几何比例（本体 `62pt` = 项高 `54pt` + 四边内距 `4pt`，总占高精准守住 `65pt`）；
  2. 引入 `.regularMaterial`（iOS 16–25）+ iOS 26 `.glassEffect` **编译期与运行期双守卫** + 玻璃着墨与物理 1px 高光描边；
  3. 引入纯公开 API 的滚动边缘渐进隐没 `EdgeEffect` 与根容器安全区 `inset` 透底架构；
  4. 严格落实三条件无障碍门控与 `@Environment(\.accessibilityReduceTransparency)` 纯色降级；
  5. 明确全站 5 个主 Tab 导航栏（系统大标题栏 vs 自绘顶栏）的材质协调边界，并 100% 守住既有布局回归测试与容器身份测试基线。
- **代码基线与分支现状**（经只读核验）：
  - 远端主分支 `origin/main`：`e6ef9a0`（B1 已合入，新增 `Core/DesignSystem/ThemePalette.swift`、增量扩展 `Core/DesignSystem/Tokens.swift`、新增 `Tests/ThemeTokensContrastTests.swift` 与 `docs/plan/2026-12-25-telegram-theme-b-b1-plan.md`）；
  - 远端特性分支 `origin/feat/telegram-theme-b`：`3fcd278a`；
  - 审批后实施前置步骤：执行 `git fetch origin` → 切换 `feat/telegram-theme-b` → `git merge origin/main` 同步 `e6ef9a0`；并将本计划归档到 `docs/plan/2026-12-25-telegram-theme-b-b2-plan.md` 随分支提交。
- **批次 B2 明确边界与红线**：
  1. **不破坏 B1 与 Speaker 旧色板静态校验**：不修改 `Tokens.swift` 既有 10 对 `adaptive(light:dark:)` 颜色值（保持 `Scripts/validate_scaffold.py` 与 `UILayoutAndContrastRegressionTests` 颜色对比度用例全绿）；三主题全站切色、气泡连续辅角与弹簧契约重签按后续批次推进。
  2. **合规与公开 API 红线**：严禁复制 Telegram 源码或调用任何私有 UIKit / CoreAnimation API（如过滤 `UIVisualEffectView` 私有子层滤镜或私有可变模糊滤镜）；全部材质与边缘渐隐仅用 SwiftUI / UIKit 公开 API 独立实现。
  3. **容器与 CI 红线**：绝不向 5 个 Tab 的 `NavigationStack` 引入 `.id(...)` 或嵌套导航控制器；不触发 IPA 构建（不推 `v*` tag，不手动 dispatch `.github/workflows/ios-ipa.yml`）。

---

## 2. 只读调研结论（RootTabView / 底栏 / 导航栏 / 布局基线）

### 2.1 `RootTabView` 与底栏现状

| 模块 / 文件 | 关键行号 | 现状实现 | B2 需解决的问题 |
| :--- | :--- | :--- | :--- |
| `App/RootTabView.swift` | `L151-174` | `RootTabLayout` 包裹 5 静态分支 `TabView`（各分支与根层均 `.toolbar(.hidden, for: .tabBar)`），`bar` 槽位放 `CapsuleTabBar`，外层加 `.padding(.horizontal, 14).padding(.top, 5).background(Tokens.Colors.background)` | 外层实心 `.background(Tokens.Colors.background)` 与 `VStack` 兄弟占位阻断了滚动内容流到底栏背后，导致 `.regularMaterial` / `.glassEffect` 无法产生真实透底效果 |
| `App/RootTabView.swift` | `L321-374` | `CapsuleTabBar` 硬编码图标 `22pt`、单项 `.frame(minHeight: 50)`、外框 `.padding(5)`、实心底 `.background(Tokens.Colors.card, in: Capsule())` + `1pt` `Tokens.Colors.border` 描边；非选中态为 `textPrimary.opacity(0.65)`；仅接入 `accessibilityReduceMotion` | ① 与 `Tokens.TabBar`（`iconSize=18, minimumItemHeight=46`）存在**数值漂移**；② 无材质、无玻璃高光描边、无轻投影；③ 缺少 `accessibilityReduceTransparency` 降级 |
| `App/RootTabLayout.swift` | `L36-90` | `VStack(spacing: 0) { content; if !keyboardVisible && !pageHidesBar { bar } }` + 整容器 `.background(Tokens.Colors.background.ignoresSafeArea(.container, edges: .bottom))`；内置 `RootTabBarHiddenKey`（50ms 防抖 `restoreBarTask`）与可注入 `NotificationCenter` 键盘监听 | 必须保留键盘隐藏、50ms 防抖恢复及 `LessonHidesRootTabBar`（用于 `LessonView` / 听写页），同时演进为**内容透底 + 自动扣减安全区**架构，且不能让聊天输入框/学习评分条被遮挡 |
| `App/DebugSeed/DebugRouteHostView.swift` & `Tests/UILayoutAndContrastRegressionTests.swift` | `DebugRouteHostView:173-177`<br>`UILayout...:124-128,163-167,253-257,309-313` | 5 处重复手写 `CapsuleTabBar(...) + .padding(.horizontal, 14) + .padding(.top, 5) + .background(Tokens.Colors.background)` | 必须抽成统一外壳组件 `RootTabBarDock`，消除多处硬编码漂移并保证测试与截图宿主 100% 复用生产底栏 |
| `Core/DesignSystem/ThemePalette.swift` & `Tokens.swift`（`e6ef9a0` 已合入） | `ThemePalette.swift:283-392`<br>`Tokens.swift:52-70` | 已就绪 `Tokens.Separator.hairlineWidth(displayScale:)`、`Tokens.Radius.cornerStyle(.continuous)`、`Tokens.Colors.separator`、`floatingSurface`、`scrim`、`primaryFill`、`accentText` | B2 可直接复用物理 1px 线宽与语义表面色，不重复造轮子 |

### 2.2 全站导航栏（顶栏）现状调研

| 导航栏类型 | 覆盖页面与文件位置 | 现状实现 | B2 策略判定 |
| :--- | :--- | :--- | :--- |
| **系统原生大标题导航栏** | `Features/Lessons/LessonsView.swift:184-205`（「我的课程」）、`Features/Me/MeView.swift:89-90`（「我的」），以及全部二级详情页（`.toolbar(.visible, for: .navigationBar)`） | 未覆写 `.toolbarBackground`，完全遵循系统原生滚动模糊；iOS 16–25 自动提供系统模糊与 `reduceTransparency` 降级，iOS 26 原生自动呈现液态玻璃顶栏 | **保持原生不覆写**：严禁强加实色 `.toolbarBackground`，确保原生材质、大标题折叠与无障碍行为零退化 |
| **自绘单行/双排页头**（隐藏系统栏） | `Features/Home/HomeView.swift:104,154-180`、`Features/Study/StudyView.swift:71,112-144`、`Features/Chat/ChatView.swift:67,142-173`、`Features/Chat/ChatHistoryView.swift:215`、`Features/Lessons/LessonView.swift:288` | 位于 `VStack(spacing: 0)` 顶部、滚动区外部，纯色 `Tokens.Colors.background` 底；其中 `HomeView` 首屏垂直空间已紧缩至刚好容纳首条课程行 | **B2 仅沉淀复用底座、不改自绘顶栏占高与布局结构**：在 `Core/DesignSystem/` 统一提供顶栏条件材质/物理 1px 底分界线修饰器，避免破坏 `HomeView` / `StudyView` 精密首屏高度基线；业务页自绘顶栏翻新留后续页面视觉批次 |

### 2.3 CI 与工程环境约束（关键防坑）

- **`project.yml`**：`IPHONEOS_DEPLOYMENT_TARGET: "16.0"`，`SWIFT_VERSION: "5.0"`，仅支持竖屏 iPhone。
- **CI SDK 兼容性**：工程需同时支持在 Xcode 16（Swift 6.0/6.1 + iOS 18 SDK）与 Xcode 26（Swift 6.2 + iOS 26 SDK）下无报错编译，因此所有 iOS 26 新 API（`.glassEffect`、`.scrollEdgeEffectStyle`）**必须同时具备编译期守卫 `#if compiler(>=6.2)` 与运行期守卫 `if #available(iOS 26.0, *)`**。
- **增量测试与静态校验守卫**：修改 `Core/` 或 `App/` 会命中 `Scripts/select_xctest_targets.py` Level 1 触发全量 XCTest；任何新增的 `Tests/*Tests.swift` 必须同步登记至 `CORE_APP_TEST_FILES` 以通过零孤儿守卫。

---

## 3. 核心架构与详细设计方案

### 3.1 悬浮胶囊尺寸单一真值（精确守住 `65pt` 总占高）

合并文档 2.3 节实测 Telegram 13.x 悬浮胶囊本体高 `62.0pt`（单项 `54.0pt` + 四边内距 `4.0pt`）、最大宽 `500.0pt`、`>4` 项侧距 `15.0pt`（`≤4` 项 `24.0pt`）。经核算，本 App 现行总占高为 `50 + 5×2 + 5 = 65pt`（且 `StudyPageLayoutTests.swift:359`、`UILayoutAndContrastRegressionTests` 首页首条课程与配对第 8 行均强依赖此 `65pt` 高度预算）。

将 `Tokens.TabBar` 收敛为唯一真值，**100% 对齐 2.3 节 62pt 胶囊比例且总占高分毫不差维持 `65pt`**：

| 令牌名（`Tokens.TabBar`） | 旧值 / 现状漂移 | B2 单一真值 | 说明 |
| :--- | :--- | :--- | :--- |
| `minimumItemHeight` | 令牌 `46pt` / 视图硬编码 `50pt` | **`54pt`** | 对齐 2.3 节单项选中胶囊高度；保持 `minHeight` 允许 Dynamic Type 大字号自然撑高 |
| `innerPadding` | 无令牌 / 视图硬编码 `5pt` | **`4pt`** | 对齐 2.3 节四边内距 `4.0pt` |
| `capsuleHeight` | 隐含 `60pt` | **`62pt`**（`54 + 4×2`） | 精准对齐 2.3 节悬浮胶囊本体 `62.0pt` |
| `topSpacing` | 无令牌 / 视图硬编码 `5pt` | **`3pt`** | `62 + 3 = 65pt`，零像素侵占首页、闪卡与配对首屏高度 |
| `bottomSpacing` | `0pt` | **`0pt`** | 紧贴 Home Indicator 安全区上沿，满足 `RootTabLayoutTests` 贴底断言 |
| `totalDockHeight` | 隐含 `65pt` | **`65pt`**（`capsuleHeight + topSpacing`） | 与 `StudyPageLayoutTests` `additionalSafeAreaInsets.bottom = 65` 精确一致 |
| `iconSize` | 令牌 `18pt` / 视图硬编码 `22pt` | **`21pt`** | 与 12pt 标签（间距 `2pt`）在 `54pt` 胶囊内视觉居中均衡 |
| `minimumTouchSize` | `44pt` | **`44pt`**（保留） | 守住 Apple HIG 最小触控区 |
| `maxWidth` | 无上限 | **`500pt`** | 对齐 2.3 节 `min(500.0, availableWidth)` |
| `horizontalMargin(itemCount:)` | 视图硬编码 `14pt` | `itemCount > 4 ? 15 : 24` | 5 个主 Tab 实得 `15pt`，对齐 2.3 节自适应侧距规则 |

### 3.2 材质分层、iOS 26 `.glassEffect` 双守卫与 `reduceTransparency` 降级

新增 `Core/DesignSystem/AppGlassSurface.swift`，封装纯函数决策模型与 SwiftUI 公开修饰器：

1. **三条件无障碍门控（纯值模型 `GlassSurfacePolicy`，供视图与单测共用）**：
   - 输入：`enableBlur: Bool`（默认 `true`）、`reduceTransparency: Bool`（来自 `@Environment(\.accessibilityReduceTransparency)`）、`tintAlpha: Double`（默认浅 `0.10` / 深 `0.025`）、`supportsLiquidGlass: Bool`（编译期+运行期判定）。
   - 规则（转译自第 2.3 节三条件门控）：
     - 若 `!enableBlur || reduceTransparency || tintAlpha >= 0.95` → **`.opaqueFallback`**（强制不透明纯色降级，最高优先级）；
     - 否则若 `supportsLiquidGlass` → **`.nativeLiquidGlass`**（iOS 26+ 原生液态玻璃）；
     - 否则 → **`.regularMaterial`**（iOS 16–25 标准系统毛玻璃）。

2. **三档视觉实现明细（全部纯公开 API）**：

| 渲染档位 | 生效条件 | 背景材质与着墨 | 边框与投影 |
| :--- | :--- | :--- | :--- |
| **Tier 1：`.nativeLiquidGlass`** | `#if compiler(>=6.2)` 且 `if #available(iOS 26.0, *)` 且未开 `reduceTransparency` | `.glassEffect(.regular.tint(...).interactive(), in: Capsule())`；叠极轻着墨（浅色白 `@10%` / 深色白 `@2.5%`）；选中态胶囊采用 `Tokens.Colors.surfaceBlue.opacity(0.85)` 保持明确高亮识别与 `matchedGeometryEffect` 平滑滑动 | 由系统原生液态玻璃渲染折射高光边，不叠多余硬边框，轻投影由系统托管 |
| **Tier 2：`.regularMaterial`** | iOS 16–25（或低版本 SDK 编译）且未开 `reduceTransparency` | `.regularMaterial` 胶囊底 + 玻璃着墨层（浅色 `Color.white.opacity(0.10)` / 深色 `Color.white.opacity(0.025)`）；选中态胶囊沿用 `Tokens.Colors.surfaceBlue` | **物理 1px 高光内描边**：`Capsule().strokeBorder(rimGradient, lineWidth: Tokens.Separator.hairlineWidth(displayScale: displayScale))`（顶亮底柔的微高光渐变）+ **轻悬浮投影**：浅色 `.black.opacity(0.10)` / 深色 `.black.opacity(0.36)`，`radius: 14, y: 6` |
| **Tier 3：`.opaqueFallback`** | `accessibilityReduceTransparency == true` 或禁用模糊 | **完全移除 `.regularMaterial` 与 `.glassEffect`**，退回不透明纯色表面（`Tokens.Colors.card`） | 清晰 `1pt` 实线 `Capsule().strokeBorder(..., lineWidth: 1)`（高对比度下自动切换 `Tokens.Colors.separator`）；关闭投影避免模糊残影 |

3. **选中态动画与无障碍联动**：
   - 保持 `Tokens.Motion.tabSelection`（`0.30s easeOut`）与 `accessibilityReduceMotion` 既有逻辑不变（动效契约留 B4 批次处理）。
   - `CapsuleTabBar` 非选中态前景常态保持 `textPrimary.opacity(0.65)`，开启 `reduceTransparency` 或 `colorSchemeContrast == .increased` 时抬升至 `0.85`。

### 3.3 `EdgeEffect` 滚动边缘渐进隐没（纯公开 API）

新增 `Core/DesignSystem/AppScrollEdgeEffect.swift`，承接 2.3 节 `EdgeEffect` 视觉目标（让滚动内容在悬浮底栏后柔和隐没，消除硬裁切），并严守无私有 API 红线：

| 环境 / 无障碍态 | 实现方式 | 视觉与交互约束 |
| :--- | :--- | :--- |
| **iOS 26+（未开 `reduceTransparency`）** | 在 `#if compiler(>=6.2)` + `if #available(iOS 26.0, *)` 下对根容器/主滚动页接入公开 API `.scrollEdgeEffectStyle(.soft, for: .bottom)`，并在悬浮胶囊下方保留极轻底部渐隐护边 | 与原生 `.glassEffect` 协同，列表内容自然柔化入底栏 |
| **iOS 16–25（未开 `reduceTransparency`）** | 在 `RootTabBarDock` 底层 `.background` 铺设 `BottomEdgeEffectBackdrop`（`.allowsHitTesting(false)`，向下 `.ignoresSafeArea(.container, edges: .bottom)` 延伸覆至 Home Indicator，顶部向上额外羽化 `20pt`）：<br>① 底层 `.ultraThinMaterial` 叠加竖向 `LinearGradient` 蒙版（`0.0 → .clear`, `0.55 → .black`, `1.0 → .black`）模拟渐进磨砂；<br>② 顶层背景色多停点柔渐隐（`0.0 → 0.0`, `0.30 → 0.35`, `0.65 → 0.72`, `1.0 → 0.90`）柔和吸收穿透文字 | 绝不拦截滚动或点击触摸；零私有 API；不改变底栏自身布局占高（`65pt`） |
| **`reduceTransparency == true`** | 彻底关闭渐进磨砂与半透明渐隐，退回不透明纯色 `Tokens.Colors.background` + 顶部物理 1px 分界线（`Tokens.Colors.separator`，高 `Tokens.Separator.hairlineWidth(displayScale:)`） | 与系统降低透明度规范完全一致，杜绝文字重影 |

### 3.4 安全区 `inset` 架构演进与 `UITabBarController` 防坑双预案

- **首选架构（方案 1A：SwiftUI 原生 `.safeAreaInset(edge: .bottom, spacing: 0)`）**：
  - `RootTabLayout.body` 由 `VStack(spacing: 0)` 升级为 `.safeAreaInset(edge: .bottom, spacing: 0)`，保留键盘隐藏、50ms `restoreBarTask` 防抖与 `RootTabBarHiddenKey`。
  - `ScrollView` / `List` 内容区向下延伸至屏幕底端，滚动时真实流经 `RootTabBarDock` 背后，同时系统自动追加 `65pt` 底部 `contentInset`；非滚动底部栏与子页 `.safeAreaInset` 自动对齐 `bar.minY`。
- **防坑兜底（预案 1B：若 CI Simulator 实测 `UITabBarController` 吞掉外层 `.safeAreaInset`）**：
  - 通过 PR 触发 `.github/workflows/ios-tests.yml` 在真实 macOS Simulator 上跑 `RootTabLayoutTests` 实测验证；
  - 若暴露 `UITabBarController` 吞外层 inset，则切为 `ZStack(alignment: .bottom)` + `EnvironmentValues.rootTabBarBottomInset` 内层安全区透传模式（位于 `UITabBarController` 子槽位内部、`NavigationStack` 外侧，不改变 `NavigationStack` 身份）。
- **统一外壳封装 `RootTabBarDock`**：
  - 组合 `CapsuleTabBar` + 水平自适应外边距（`15pt`）+ `maxWidth(500)` + 顶部 `3pt` 留白 + `BottomEdgeEffectBackdrop` 背景。
  - `RootTabView`、`DebugRouteHostView` 与 `UILayoutAndContrastRegressionTests`（4 处）全部统一改用 `RootTabBarDock`。

---

## 4. 合并文档第 2 章（含 2.3 液态玻璃）逐项勾销清单

> 逐项对照 `docs/design/telegram-design-merge-version-20261225.md` 第 2 章（`2.1`、`2.2`、`2.3`）全部 22 项设计条目，标注**本批（B2）/ 后续 / 不适用**。

### 4.1 第 2.1 节：对话列表行高、头像、字号与缩进

| 编号 | 原文章节与条目 | 状态标注 | 决策依据与落点说明 |
| :-: | :--- | :---: | :--- |
| **2.1-01** | 标准字号基准 `17pt`（7 档 Dynamic Type 缩放体系与副标签/分组头比例） | **后续** | 本 App 已用 `designFont(_:relativeTo:)` 原生支持 Dynamic Type；旧 7 字号接口收敛与列表排版统一归后续列表/排版批次 |
| **2.1-02** | 对话标题 `16pt Semibold` / 预览 `15pt Regular` 比例 | **后续** | 属聊天列表与课程列表内容行排版调整，归后续业务页面视觉批次 |
| **2.1-03** | 头像直径分级（`60pt` / 紧凑 `40pt` / 内联 `18pt` 与 `min(60, ...)` 上限锁死） | **不适用** | 本 App 无社交联系人 60pt 圆形头像列表（对话页为 AI 情景卡片、课程页为封面图）；防大字号上限钳制思路在卡片/底栏继续沿用 |
| **2.1-04** | 水平边距（左 `16pt` / 右 `18pt`）与文本列左缩进（`84pt` / 紧凑 `57pt`） | **后续** | `16pt` 水平外距已对齐 `Tokens.Spacing.md`；文本列左缩进随列表分隔线在后续列表批次按实际图标宽适配 |
| **2.1-05** | 常规 3 行动态行高公式（≈ `76pt`）与负行盒间距收紧 | **后续** | 需结合中英双语混排行高避免中文裁切，归后续课程/聊天列表专项评估 |
| **2.1-06** | 物理 1px 分割线（`1.0 / UIScreen.main.scale`）与左缩进规则 | **本批（局部） / 后续（全仓）** | **本批（B2）**：在底栏玻璃内描边、`reduceTransparency` 降级顶部 `EdgeEffect` 分界线及通用顶栏底座率先采用 `Tokens.Separator.hairlineWidth(displayScale:)`；**后续**：全仓 27+ 处业务列表分隔线替换 |
| **2.1-07** | 列表左滑操作高亮静止圆角 `24pt` 与对话未读角标 `22pt`/`24pt` | **不适用** | 本 App 无未读消息角标业务，且遵循第 4.4 节红线不把核心学习动作藏在重度滑操中 |

### 4.2 第 2.2 节：圆角与间距令牌

| 编号 | 原文章节与条目 | 状态标注 | 决策依据与落点说明 |
| :-: | :--- | :---: | :--- |
| **2.2-01** | 聊天气泡主圆角 + 连续同人消息合并辅角 `8pt` + 尾角 + 描边 `1pt` | **后续** | 令牌（`bubbleAuxiliary=8`, `bubbleTail=6`）已在 B1 落地；聊天页气泡分组渲染归后续聊天页批次 |
| **2.2-02** | 分组列表区段间距（段顶/底 `22pt`、首行顶距 `pixel + 16pt`） | **后续** | 沿用现有 4pt 网格 `Tokens.Spacing.lg(20)`/`xl(24)`，随分组页切色批次统一调整 |
| **2.2-03** | 长按菜单容器圆角（`14pt` / 液态玻璃 `min(30, h×0.5)` / 项胶囊 `min(20, h×0.5)` / 最小宽 `250pt`） | **后续** | 属长按交互与弹窗批次（优先使用系统原生 `.contextMenu`） |
| **2.2-04** | 撤销提示条 Undo 面板圆角（`25pt` → 收口 `Tokens.Radius.floating = 24pt`） | **后续** | 归后续 `AppUndoToast` 交互组件批次 |
| **2.2-05** | 悬浮胶囊真圆角（`height × 0.5` 即 `Capsule()`） | **本批（B2）** | `CapsuleTabBar` 外框、选中指示器及玻璃材质裁剪全面使用真 `Capsule()` |
| **2.2-06** | 悬浮底栏旁独立圆形搜索/关闭钮（`48×48pt`，间距 `8pt`） | **不适用** | 本 App 5 个固定主 Tab 满排且搜索入口位于首页搜索框与课程顶栏，无需右侧拆出独立圆钮 |

### 4.3 第 2.3 节：导航栏、TabBar 与两代材质架构（含液态玻璃）

| 编号 | 原文章节与条目 | 状态标注 | 决策依据与落点说明 |
| :-: | :--- | :---: | :--- |
| **2.3-01** | 传统兼容代 `TabBarNode`（竖排 `45pt` / 横排 `34pt` / Pointer 热区 `90×50pt` / Lottie `51×51pt` / 角标 `18pt`） | **不适用** | 本 App 为纯竖屏 iPhone SwiftUI 应用，已直接采用现代悬浮胶囊 TabBar，无 iPadOS Pointer、无 Lottie、无角标 |
| **2.3-02** | 三条件无障碍模糊门控（`enableBlur && !isReduceTransparencyEnabled && alpha < 0.95`，否则退回不透明纯色） | **本批（B2）** | 落地 `GlassSurfacePolicy` 纯状态机与 `@Environment(\.accessibilityReduceTransparency)` 强制降级，覆盖底栏胶囊与 `EdgeEffect` |
| **2.3-03** | 过滤 `UIVisualEffectView` 私有子层滤镜与自定义模糊半径 | **不适用** | 明确合规红线，严禁使用私有 API；以 SwiftUI 公开 `.regularMaterial` + iOS 26 `.glassEffect` 合规替代 |
| **2.3-04** | 13.x 悬浮胶囊尺寸（本体 `62pt` = 单项 `54pt` + 四边内距 `4pt`；最大宽 `500pt`；侧距 `≤4` 项 `24pt` / `>4` 项 `15pt`；消除 `Tokens.TabBar` 与 `RootTabView` 数值漂移） | **本批（B2）** | 完整落地于 `Tokens.TabBar` 与 `CapsuleTabBar` / `RootTabBarDock`，配合 `3pt` 顶距精准保持 `65pt` 总占高 |
| **2.3-05** | Tab 数字角标（`12pt Medium`，上下 `2pt` / 左右 `4pt`） | **不适用** | 当前 5 个学习 Tab 无未读计数角标业务需求，避免在学习界面引入社交焦虑红点 |
| **2.3-06** | 选中指示器透镜滑动与 Tab 弹簧重签 | **本批（部分） / 后续** | **本批（B2）**：iOS 26+ 启用 `.glassEffect(.regular.tint(...).interactive(), in: Capsule())` 叠加 `matchedGeometryEffect` 选中胶囊；**后续**：Tab 弹簧契约重签归动效批次 |
| **2.3-07** | 玻璃着墨与无缝混色（`.regular` 浅色叠白 `@10%` / 深色叠白 `@2.5%`、高光描边、轻投影） | **本批（B2）** | 落地于 `Core/DesignSystem/AppGlassSurface.swift`，同步配套浅/深外观与降级态边界 |
| **2.3-08** | 滚动边缘渐进模糊 `EdgeEffect`（公开 API 替代方案：iOS 26 `.scrollEdgeEffectStyle(.soft, for: .bottom)` + iOS 16–25 渐隐蒙版 + `reduceTransparency` 降级） | **本批（B2）** | 落地于 `Core/DesignSystem/AppScrollEdgeEffect.swift` 并挂载到 `RootTabBarDock` / `RootTabView` / `DebugRouteHostView` |
| **2.3-09** | 导航栏（顶栏）材质架构：系统大标题导航栏保留原生模糊/液态玻璃，自绘顶栏沉淀共用底座 | **本批（基线与底座） / 后续（业务页翻新）** | `LessonsView` / `MeView` / 二级页保持系统原生导航材质；自绘顶栏页本批不改高度与布局，通用顶栏条件材质修饰器 `appChromeBarSurface` 随 `AppGlassSurface.swift` 就位 |

### 4.4 第 2 章勾销统计摘要（共 22 项，无遗漏）

- **本批（B2）落地**：**8 项**
  - 本批完整落地（5 项）：`2.2-05`、`2.3-02`、`2.3-04`、`2.3-07`、`2.3-08`
  - 本批落底座/核心、后续批次扩展（3 项）：`2.1-06`、`2.3-06`、`2.3-09`
- **后续批次**：**8 项**（`2.1-01`、`2.1-02`、`2.1-04`、`2.1-05`、`2.2-01`、`2.2-02`、`2.2-03`、`2.2-04`）
- **不适用**：**6 项**（`2.1-03`、`2.1-07`、`2.2-06`、`2.3-01`、`2.3-03`、`2.3-05`）

---

## 5. 变更文件清单

1. **新增** `Core/DesignSystem/AppGlassSurface.swift`
2. **新增** `Core/DesignSystem/AppScrollEdgeEffect.swift`
3. **修改** `Core/DesignSystem/Tokens.swift`（仅收敛 `Tokens.TabBar`）
4. **修改** `App/RootTabLayout.swift`（升级为 `.safeAreaInset(edge: .bottom, spacing: 0)` 透底架构）
5. **修改** `App/RootTabView.swift`（改造 `CapsuleTabBar`、提取 `RootTabBarDock`、挂载 `.appBottomScrollEdgeEffect()`）
6. **修改** `App/DebugSeed/DebugRouteHostView.swift`（`DebugDetailRouteShell` 复用 `RootTabBarDock`）
7. **修改** `Tests/UILayoutAndContrastRegressionTests.swift`（4 处底栏构造点统一改用 `RootTabBarDock`）
8. **新增** `Tests/GlassTabBarBehaviorTests.swift`
9. **修改** `Scripts/select_xctest_targets.py`（`CORE_APP_TEST_FILES` 登记 `"GlassTabBarBehaviorTests.swift"`）
10. **新增** `docs/plan/2026-12-25-telegram-theme-b-b2-plan.md`（本归档计划）

---

## 6. 布局回归基线与验收标准

- **Linux 本地静态门禁**：
  - `python3 -I Scripts/validate_scaffold.py .` 通过；
  - `python3 -I -m unittest discover -s Scripts -p 'test_select_xctest_targets.py' -v` 通过；
  - 变更 diff 零私有 API 调用。
- **macOS Simulator 全量 XCTest（PR 触发 `.github/workflows/ios-tests.yml`）**：
  - 修改 `Core/` 与 `App/` 自动触发 Level 1 `scope=full`，运行含 `GlassTabBarBehaviorTests`、`RootTabLayoutTests`、`RootTabNavigationContainerTests`、`UILayoutAndContrastRegressionTests`、`StudyPageLayoutTests`、`ThemeTokensContrastTests` 在内的全量测试，要求 `failed == 0 && skipped == 0`。
- **IPA 红线**：不推送 `v*` tag，不触发 `.github/workflows/ios-ipa.yml`。

---

## 7. 实际实施记录与偏差说明

- **分支同步结果**：已从 `origin/feat/telegram-theme-b` 检出并 fast-forward 合并 `origin/main`（`e6ef9a0`，含 B1 合入），零冲突。
- **与原计划的细微偏差 / 增强**：
  1. **高对比度无障碍增强**：在计划原有 `@Environment(\.accessibilityReduceTransparency)` 降级之外，额外联动 `@Environment(\.colorSchemeContrast)`——开启「降低透明度」或「增强对比度」时，非选中态前景色不透明度由 `0.65` 抬升至 `0.85`，降级态外框描边在高对比度下自动切为更清晰的 `Tokens.Colors.separator`；不改变任何布局高度与既有颜色令牌值。
  2. **原生液态玻璃着墨传参**：在 iOS 26+ 分支中，通过 `.glassEffect(.regular.tint(glassTintColor).interactive(), in: Capsule())` 直接经 SwiftUI 公开 `.tint(_:)` 注入浅色 10% / 深色 2.5% 玻璃着墨，避免额外在 `.glassEffect` 上叠无关遮罩层破坏系统折射质感。
  3. **测试测量锚点稳健化**：`GlassTabBarBehaviorTests` 使用 `UIViewRepresentable` 探针分别实测 `RootTabBarDock`（`65pt`）、`CapsuleTabBar` 本体（`62pt` 高度与 `500pt` 最大宽上限）、不透明降级态与 `.accessibility3` 辅助大字号避让，避免依赖 SwiftUI `Button` 的 `accessibilityIdentifier` 底层 UIView 映射差异。
- **环境限制与待验证项**：
  1. 当前实施环境为 Linux（无 Xcode / iOS Simulator），无法本地执行 `xcodegen` 与 `xcodebuild test`；全量 Swift 编译与 Simulator 布局/容器回归测试需由 PR 触发 `.github/workflows/ios-tests.yml`（`macos-15-intel`）验证；
  2. 若 CI 中 `RootTabLayoutTests` 暴露 `UITabBarController` 吞掉外层 `.safeAreaInset(edge: .bottom, spacing: 0)`，应立即按第 3.4 节预案 1B 切换至内层安全区透传模式；
  3. 当前默认 CI runner 为 `macos-15-intel`（iOS 18 SDK），因此 iOS 26+ `#if compiler(>=6.2)` 分支的真实编译与真机液态玻璃折射/边缘柔化效果需在 Xcode 26 / iOS 26 模拟器或真机上二次确认；同时「降低透明度」系统开关在真机/模拟器上的实际视觉切换也需人工目视确认。
