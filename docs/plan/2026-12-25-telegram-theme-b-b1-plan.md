# 方案 B 批次 B1（令牌层基础）实施计划

## 1. Context（背景、基线、分支同步与执行红线）

- **目标**：依据合并设计定稿 `docs/design/telegram-design-merge-version-20261225.md` 的**方案 B（Telegram-Aligned 视觉体系大改版）**条目与 `docs/design/v2/telegram-ios-design-inspiration-20261224.md` 第 1 章三主题规范，在 `Core/DesignSystem/` 建立完整的三主题与海拔/圆角/分割线令牌底座，并配套确定性 WCAG 2.1 对比度守卫单测，为后续分批视觉切换（B2～B5）奠定单一真值基础。
- **代码基线与分支现状**：
  - 主分支 `origin/main`：`7ba86e0`（含 PR #89 合并设计文档 `b4a96bf` 与 PR #87 CI 优化 `86268d4`）
  - 基线标签：`v2026.12.25-424ee6f`
  - 目标特性分支：`feat/telegram-theme-b`（当前远端指向 `424ee6f`，落后于 `origin/main`，**实施第一步必须先 `fetch` 并 `merge origin/main` 同步最新文档与 CI 配置**）
- **计划归档路径**：`docs/plan/2026-12-25-telegram-theme-b-b1-plan.md`（随 `feat/telegram-theme-b` 提交；在退出 Plan Mode 获批后由本计划文件复制落盘）。
- **批次 B1 绝对红线（只加令牌，不切页面视觉）**：
  1. **零页面视觉变动**：既有 `Tokens.Colors`（12 个静态成员）、`Tokens.Radius`（`card=16 / button=12 / bubble=18`）、`Tokens.Spacing`、`Tokens.Typography`、`Tokens.Motion`、`Tokens.Flashcard`、`Tokens.TabBar` 的现值与解析行为 **100% 保持不变**；不修改任何 `App/` 或 `Features/` 下的业务视图，也不更改 `AppDisplayPreferences` 当前持久化行为。
  2. **合规与测试红线**：全部代码使用 SwiftUI / UIKit 公开 API 独立编写，严禁搬运 Telegram 源码或私有 API；保持 `Scripts/validate_scaffold.py`、`Scripts/test_select_xctest_targets.py` 与既有 `Tests/UILayoutAndContrastRegressionTests.swift` 全绿。
  3. **CI 红线**：只通过常规 PR 触发 `.github/workflows/ios-tests.yml` 验收，**严禁触发 IPA 构建**（不打 `v*` tag，不手动 dispatch `.github/workflows/ios-ipa.yml`）。

---

## 2. 现状只读调研与关键工程约束

经只读核查 `Core/DesignSystem/`、`Resources/Assets.xcassets/`、`Scripts/` 与 `Tests/`，确认以下必须遵守的工程约束：

| 核查项 | 文件位置 | 现状与对 B1 的直接约束 |
| :--- | :--- | :--- |
| 现行令牌结构 | `Core/DesignSystem/Tokens.swift:8-164` | `enum Tokens` 内含 `Colors`（10 组 `adaptive(light:dark:)` 实测值 + `playerControlsBackdrop` + `Color("TextTertiary")`）、`Radius(16/12/18)`、`Spacing(4~32)`、`Typography`、`Motion`、`Flashcard`、`TabBar`。全仓生产代码共 **832 处**引用 `Tokens.Colors.*`。 |
| 静态脚本正则守卫 | `Scripts/validate_scaffold.py:47-70` | **关键约束 #1**：脚本用正则 `static let (\w+) = adaptive\(light: 0x([0-9A-F]{6}), dark: 0x([0-9A-F]{6})\)` 精确全等校验 `Tokens.swift` 中的 **10 对既有 Speaker 颜色**，且断言 `Color("...")` 仅包含 `{"TextTertiary"}`、Asset Catalog 保留 7 组 colorset。**B1 新增颜色令牌必须放在新文件 `ThemePalette.swift` 或使用不同构造函数（如 `resolvedDynamic(...)` / `ThemePalette` 结构体），严禁破坏上述 10 对既有声明**。 |
| 增量测试零孤儿守卫 | `Scripts/select_xctest_targets.py:341-365` | **关键约束 #2**：CI `plan` 阶段会运行 `test_select_xctest_targets.py`，强制要求 `Tests/` 下每个含 `XCTestCase` 的文件都有明确归属。**B1 新增 `Tests/ThemeTokensContrastTests.swift` 时必须同步登记到 `CORE_APP_TEST_FILES`**。改动 `Core/` 会命中 Level 1 触发完整 XCTest 回归。 |
| 现有对比度与开关守卫 | `Tests/UILayoutAndContrastRegressionTests.swift:25-88` | 已校验 `Tokens.Colors.textTertiary` 在明暗双模 `background` / `card` 上 ≥ `4.5:1`，并校验 `AppToggleStyle.trackFill` 依赖 `Tokens.Colors.primary`。B1 不改既有令牌即可天然 100% 兼容该测试。 |
| 现有外观偏好存储 | `Core/DesignSystem/AppDisplayPreferences.swift:9-69` | 仅保存 `darkModeOverride: Bool?`（`nil` 跟随系统 / `true` 深色 / `false` 浅色）。B1 不修改持久化结构，仅在 `ThemePalette.swift` 预留 `AppTheme` 三主题模型与 `EnvironmentValues` 注入骨架，供 B2 扩展设置页与根视图切换。 |

---

## 3. 方案 B 批次 B1 令牌架构与完整命名表

### 3.1 文件组织与零视觉干扰机制

1. **新增 `Core/DesignSystem/ThemePalette.swift`**（新建文件，核心真值底座）：
   - 定义 `enum AppTheme: String, CaseIterable, Identifiable, Codable, Sendable`：
     - `.light`（浅色 Day）
     - `.darkOLED`（深色纯黑 OLED / Night）
     - `.darkTinted`（深蓝着墨 / Night Tinted）
   - 定义不可变纯数据值类型 `struct ThemeColorSpec: Equatable, Sendable`（存储 `hex: UInt32` 与 `alpha: Double`，提供 `color: Color`、`uiColor: UIColor`、精确 WCAG 相对亮度/对比度计算与 Source-Over 合成辅助方法，支持无渲染副作用的确定性单元测试）。
   - 定义 `struct ThemePalette: Equatable, Sendable`，提供静态三套完整色板：
     - `ThemePalette.light`
     - `ThemePalette.darkOLED`
     - `ThemePalette.darkTinted`
     - `ThemePalette.palette(for theme: AppTheme) -> ThemePalette`
   - 定义 Night Tinted HSB 派生辅助（`ThemeColorDerivation`）：实现第 1.3 节 HSB 乘数派生验证与第 1.4 节强调色亮度钳制（浅色 `lightness > 0.705` 压暗 / 深色非单色 `B >= 0.55`）及气泡前景反色判定（浅 `> 0.705` / 深 `> 0.735`）。
   - 预留 SwiftUI 环境键 `EnvironmentValues.appTheme: AppTheme`（默认 `.light`，B1 不在任何页面消费，留 B2 接管根容器注入）。
2. **最小增量扩展 `Core/DesignSystem/Tokens.swift`**（只增不改既有成员）：
   - 原有 12 个 `Tokens.Colors.*`、`Radius(card/button/bubble)`、`Spacing`、`Typography`、`Motion`、`Flashcard`、`TabBar` **逐字节保留现值不变**。
   - 通过 `extension Tokens.Colors`（可放在 `ThemePalette.swift` 或 `Tokens.swift` 末尾，不触碰 `adaptive(light:dark:)` 正则）新增方案 B 语义增量令牌（默认基于 `ThemePalette.light` / `ThemePalette.darkOLED` 按系统明暗动态解析，并可通过 `Tokens.Theme.palette(for:)` 取三主题完整色板）：
     - 海拔梯度：`groupedBackground`、`elevatedSurface`、`floatingSurface`、`inputSurface`、`scrim`
     - 品牌拆分：`primaryFill`、`accentText`
     - 分割线：`separator`
     - 禁用灰语义保留：`textDisabled`
   - 在 `Tokens.Radius` 中新增：
     - `static let floating: CGFloat = 24`
     - `static let bubbleAuxiliary: CGFloat = 8`
     - `static let bubbleTail: CGFloat = 6`
     - `static let cornerStyle: RoundedCornerStyle = .continuous`
   - 新增 `enum Tokens.Separator`：
     - `static func hairlineWidth(displayScale: CGFloat) -> CGFloat { 1.0 / max(displayScale, 1.0) }`（`@2x = 0.5pt`、`@3x = 0.3333...pt`、`<= 0` 安全兜底为 `1.0pt`）。

### 3.2 三主题配色令牌命名表（浅色 / 深色 OLED / 深蓝着墨）

> 所有色值均核对自 `docs/design/telegram-design-merge-version-20261225.md`（方案 B）与 `docs/design/v2/telegram-ios-design-inspiration-20261224.md` 第 1 章，并经 WCAG 2.1 数学公式精确验证。其中浅色 `textSecondary` 与深蓝着墨 `textSecondary` 在严格遵守双底/三底 AA（≥ 4.5:1）前提下做了有据可查的对比度收敛（详见表注）。

| 分组 | 令牌名（`ThemePalette` / `Tokens.Colors`） | 语义与海拔角色 | 浅色（`.light`） | 深色 OLED（`.darkOLED`） | 深蓝着墨（`.darkTinted`） | 设计依据与备注 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **海拔梯度** | `background` | L0 主画布底色 | `#FFFFFF` | `#000000` | `#18232E` | Day `L475` / Dark `L417` / Tinted `L533`（HSB `B×0.18`） |
| **海拔梯度** | `groupedBackground` | L0-Grouped 分组页底色 | `#EFEFF4` | `#000000` | `#18232E` | Day `L473`（定单一值 `#EFEFF4` 消除与 `#F2F2F7` 歧义） |
| **海拔梯度** | `inputSurface` | L0.5 行内输入槽/按压底 | `#F2F2F7` | `#0F0F0F` | `#131D26` | Day `L530` / Dark `L474` / Tinted `L554`（HSB `B×0.15`） |
| **海拔梯度** | `card` | L1 分组卡片/主要表面 | `#FFFFFF` | `#1C1C1D` | `#213040` | Day `L484` / Dark `L418` / Tinted `L531`（HSB `B×0.25`）；浅色普通页兼容灰卡留作 `cardSubtle` (`#F8F8F8`) |
| **海拔梯度** | `elevatedSurface` | L3 模态卡片/弹窗分组面 | `#FFFFFF` | `#2C2C2E` | `#2B3E52` | Dark `L429`；Tinted 按同色相蓝灰上抬 L3 阶梯 |
| **海拔梯度** | `floatingSurface` | L2 悬浮菜单/Toast 面板底 | `#F9F9F9 @ 88%` | `#252525 @ 88%` | `#213040 @ 90%` | 参考 Day `L1044` / Dark `L772` / Tinted `L575`（配合无障碍降级不透明兜底） |
| **海拔梯度** | `scrim` | 弹窗/查词/长按压暗遮罩 | `#000A26 @ 20%` | `#000000 @ 60%` | `#081018 @ 60%` | Day `L1043` / Dark `L771` / Tinted 深蓝压暗防发灰 |
| **品牌拆分** | `primaryFill` | 主按钮/选中胶囊填充蓝 | `#007AFF` | `#007AFF` | `#007AFF` | **C1 拆分解耦**：三主题统一 `#007AFF`，守住配白字 `4.02:1`（绝不用 `#3E88F7`/`#2EA6FF` 作白字按钮底） |
| **品牌拆分** | `accentText` | 文字链接/选中图标强调色 | `#007AFF` | `#3E88F7` | `#2EA6FF` | **C1 拆分解耦**：OLED `#3E88F7` 双底 `6.07/4.92:1`；Tinted `#2EA6FF` 双底 `6.05/5.13:1` |
| **品牌拆分** | `onPrimary` | 主按钮前景色 | `#FFFFFF` | `#FFFFFF` | `#FFFFFF` | 全主题纯白 |
| **品牌拆分** | `surfaceBlue` | 弱强调蓝底（选中态/图标底） | `#E6F2FF` | `#00254D` | `#1E3A58` | 浅/OLED 沿用 Speaker；Tinted 配对 `#213040` 卡面 |
| **文字梯度** | `textPrimary` | T1 标题与正文 | `#131313` | `#FFFFFF` | `#FFFFFF` | 浅色沿用 Speaker `#131313` 柔和护眼；深色纯白 |
| **文字梯度** | `textSecondary` | T2 副标题/时间/说明（双底 AA） | `#6C6C70` | `#98989E` | `#92ACC4` | **见下方注 1 & 注 2**：全三主题在 `background` / `groupedBackground` / `card` 全部稳过 AA ≥ 4.5:1 |
| **文字梯度** | `textTertiary` | T3 弱提示/分组注记/图标 | `#8E8E93` | `#8D8E93` | `#83898F` | 去冷绿偏色，收敛至 Telegram 中性灰（Tinted `L538`） |
| **文字梯度** | `textDisabled` | 显式禁用态极弱灰 | `#C8C8CE` | `#4D4D4D` | `#536577` | 承接原 `textSecondary` 的极弱禁用语义，避免混淆可读次文 |
| **分割与描边** | `separator` | 列表/导航物理 1px 分隔线 | `#C8C7CC @ 60%` | `#545458 @ 55%` | `#384657` | Day `L421` + 合并文档 6.1 / Dark `L351` / Tinted `L534` |
| **分割与描边** | `border` | 柔和卡片描边（1pt） | `#F2F2F2` | `#2C2C2E` | `#384657` | 保留与 `separator` 的语义分离 |
| **语义色** | `success` | 正向/答对/完成语义绿 | `#38AD49` | `#48C762` | `#48C762` | 浅色保 Speaker；深色/Tinted 依方案 B 提亮至 `#48C762`（`9.62/7.80:1` & `7.30/6.16:1`） |
| **语义色** | `error` | 破坏/错题/失败降眩光红 | `#D53F36` | `#EB5545` | `#FF6767` | 浅色保 Speaker；OLED `L425` `#EB5545`（`5.92/4.80:1`）；Tinted `L563` `#FF6767`（`5.60/4.73:1`） |
| **语义色** | `warning` | 警告提示橙 | `#FF9500` | `#FF9F0A` | `#FF9F0A` | Day `L482` + iOS 深色提亮 |
| **气泡预留** | `incomingBubble` | AI 接收气泡底色（B3 消费） | `#F1F1F4` | `#1D1D1D` | `#213040` | Day 无壁纸 `L591` / Dark `L524` / Tinted `L531` |
| **气泡预留** | `outgoingBubbleStart` / `End` | 用户发出气泡同色相微渐变 | `#007AFF` / `#007AFF` | `#1C88FF` / `#007AFF` | `#2EA6FF` / `#007AFF` | 预留给 B3，落地时受 `1.4` 前景反色与白字对比度守卫约束 |

> **表注 1（浅色 `textSecondary = #6C6C70`）**：经精确计算，`#6D6D72` 在 `#FFFFFF`（`5.15:1`）与 `#F8F8F8`（`4.85:1`）达 AA，但在方案 B 新增的 `groupedBackground (#EFEFF4)` 上仅 **`4.49:1`**（差 `0.01`）。仅压暗 1 个色阶至 `#6C6C70`（视觉几乎无感），即可在 `#FFFFFF`（`5.23:1`）、`#F8F8F8`（`4.92:1`）与 `#EFEFF4`（`4.56:1`）**三底全过 AA ≥ 4.5:1**。
>
> **表注 2（深蓝着墨 `textSecondary = #92ACC4`）**：Telegram 源码 `Night Tinted` 原生次文 `#DBF5FF @ 50%` 合成到 `#213040` 卡上仅 **`4.18:1`**（`#83898F` 仅 `3.83:1`），未过 WCAG AA。收敛为同色相实色蓝灰 `#92ACC4` 后，在 `#18232E`（`6.77:1`）、`#213040`（`5.71:1`）、`#2B3E52`（`4.66:1`）**三层海拔全过 AA**，同时保留 `#83898F` 作为 `textTertiary`。

### 3.3 几何与分割线新增令牌表（只增不改既有值）

| 命名空间 | 令牌名 | 数值 / 定义 | 既有值对照 | 语义用途与归属批次 |
| :--- | :--- | :--- | :--- | :--- |
| `Tokens.Radius` | `floating` | `24` (`CGFloat`) | 新增（既有 `card=16, button=12, bubble=18` 不动） | 悬浮大卡（对齐 `StudyCardChrome` 24pt）、Undo Toast、浮层容器；B1 落地令牌，B2/B3 迁移视图 |
| `Tokens.Radius` | `bubbleAuxiliary` | `8` (`CGFloat`) | 新增 | 聊天同发言者连续消息气泡合并辅角（依据 Telegram `auxiliaryRadius = 8pt`）；B1 落地令牌，B3 接入 `ChatBubbleShape` |
| `Tokens.Radius` | `bubbleTail` | `6` (`CGFloat`) | 新增 | 单条消息气泡指向尾角（收口 `ChatCompactLayout.bubbleTailCornerRadius = 5` 与 `bubble = 18` 配套）；B1 落地令牌，B3 切换 |
| `Tokens.Radius` | `cornerStyle` | `.continuous` | 新增 | 全站统一平滑连续曲率圆角常量；B1 落地令牌，B2/B3 补齐 87 处非 `.continuous` 矩形 |
| `Tokens.Separator` | `hairlineWidth(displayScale:)` | `1.0 / max(displayScale, 1.0)` | 新增 | 物理 1px 线宽函数（`@2x -> 0.5pt`，`@3x -> 0.3333...pt`）；B1 落地函数，B2/B3 替换全仓 27+ 处 `1pt` 线 |

---

## 4. WCAG 2.1 对比度守卫规格与测试设计

新增测试文件 `Tests/ThemeTokensContrastTests.swift`（并同步登记至 `Scripts/select_xctest_targets.py` 的 `CORE_APP_TEST_FILES`），复用标准 WCAG 2.1 相对亮度 + Source-Over 合成公式，固化以下 5 组确定性断言：

### 4.1 精确对比度验算矩阵（测试守卫真值）

| 守卫项 | 主题 | 前景色 | 背景色 | 精确 WCAG 比值 | 断言门槛 | 守卫目的 |
| :--- | :--- | :--- | :--- | :---: | :---: | :--- |
| **G1 主按钮白字** | `.light` / `.darkOLED` / `.darkTinted` | `onPrimary` (`#FFFFFF`) | `primaryFill` (`#007AFF`) | **`4.017:1`**（约 `4.02:1`） | 四舍五入两位 `≥ 4.02`（原始值 `≥ 4.015`） | 严防误用 `#3E88F7`（`3.46:1`）、`#0088FF`（`3.52:1`）或 `#2EA6FF`（`2.62:1`）作白字按钮底 |
| **G2a 次文双底 AA** | `.light` | `textSecondary` (`#6C6C70`) | `background` (`#FFFFFF`) / `card` (`#FFFFFF`) / `cardSubtle` (`#F8F8F8`) / `groupedBackground` (`#EFEFF4`) | `5.23` / `5.23` / `4.92` / `4.56:1` | 全底 **`≥ 4.5:1`** | 消除旧 `textSecondary` (`1.44:1`) 不可读缺陷并覆盖浅色分组灰底 |
| **G2b 次文双底 AA** | `.darkOLED` | `textSecondary` (`#98989E`) | `background` (`#000000`) / `card` (`#1C1C1D`) / `elevatedSurface` (`#2C2C2E`) | `7.32` / `5.94` / `4.86:1` | 全底 **`≥ 4.5:1`** | 保障纯黑 OLED、L1 卡片、L3 模态卡全层级 AA 可读 |
| **G2c 次文双底 AA** | `.darkTinted` | `textSecondary` (`#92ACC4`) | `background` (`#18232E`) / `card` (`#213040`) / `elevatedSurface` (`#2B3E52`) | `6.77` / `5.71` / `4.66:1` | 全底 **`≥ 4.5:1`** | 修复 Telegram 原生 `#DBF5FF@50%` (`4.18:1`) 在 Tinted 卡上未过 AA 的问题 |
| **G3 主文与强调字** | 三主题全部 | `textPrimary` | `background` & `card` & `elevatedSurface` | `≥ 12.0:1` | **`≥ 7.0:1`**（AAA） | 保障长篇英文课文核心阅读对比度 |
| **G3 暗底链接色** | `.darkOLED` / `.darkTinted` | `accentText` (`#3E88F7` / `#2EA6FF`) | `background` & `card` | `6.07/4.92` & `6.05/5.13:1` | 双底 **`≥ 4.5:1`** | 验证 C1 拆分后的暗底链接可读性达标 |
| **G4 语义状态色** | `.darkOLED` / `.darkTinted` | `error` (`#EB5545` / `#FF6767`) & `success` (`#48C762`) | `background` & `card` | `error`: `5.92/4.80` & `5.60/4.73`<br>`success`: `9.62/7.80` & `7.30/6.16` | 双底 **`≥ 4.5:1`** | 保障暗底错题标红与答对标绿不眩光且稳过 AA |
| **G5 不切旧视觉 & 工具** | B1 隔离校验 | 既有 `Tokens.Colors` 10 对 Speaker 值、`Radius(16/12/18)`、`Separator.hairlineWidth`、1.4 亮度钳制/反色 | — | 精确相等 | 精确匹配 | 防止 B1 意外修改旧页面视觉；验证 `hairlineWidth(2)=0.5`、`hairlineWidth(3)=1/3`、`hairlineWidth(0)=1.0` |

> **精度提示**：`#007AFF` 配 `#FFFFFF` 的精确 WCAG 比值为 `4.01698:1`（四舍五入至两位小数为 `4.02:1`）。单元测试同时断言 `(ratio * 100).rounded() / 100 >= 4.02` 与 `ratio >= 4.015`，并在注释中注明实测精确值，避免因 0.003 浮点边界导致误报。

---

## 5. 全仓硬编码颜色与圆角收口清单（只读审计全貌，B1 不改业务页）

经对全仓生产代码（排除 `Tests/`）只读扫描，整理全部硬编码/绕行项及后续收口批次如下：

### 5.1 硬编码颜色字面量（4 处）

| 位置 | 现存写法 | 性质与目标收口方案 | 归属批次 |
| :--- | :--- | :--- | :---: |
| `Features/Chat/ChatImagePreviewView.swift:14, 20, 23, 41` | `Color.black` / `.foregroundStyle(.white)` / `.backgroundColor = .black` | 大图预览沉浸媒体底；评估收口为 `Tokens.Colors.scrim`（不透明态）+ `onPrimary` 或保留媒体纯黑底白名单 | B3 |
| `Features/Chat/ChatImagePayload.swift:36` | `UIColor.white.setFill()` | 导出图片透明背景填白底，属图像编码语义而非 UI 主题色 | **豁免** |

### 5.2 `Tokens.Colors.*.opacity(...)` 次文绕行与临时叠层（共 43 处）

| 类别 | 数量 | 代表文件与行号 | 现存问题 | 收口目标令牌 | 归属批次 |
| :--- | :-: | :--- | :--- | :--- | :---: |
| **次文对比度绕行** | 20 处 | `App/RootTabView.swift:343`（`0.65`）、`Features/Chat/ChatCompactLayout.swift:27`（`secondaryTextOpacity = 0.62`，被 `ChatView`/`ChatHistoryView`/`ChatCreationView`/`ChatOptionsSheet`/`ChatImageInputView` 共 18 处引用）、`Features/Hubs/PracticeEntryGrid.swift:7`（`0.72`） | 因旧 `textSecondary` 对比度过低而被迫用 `textPrimary.opacity(...)` 绕行 | 统一回切方案 B `textSecondary` | **B2** |
| **弱态/禁用态 `opacity`** | 11 处 | `ChatView.swift:158,264,350`、`ChatHistoryView.swift:399,421,459`、`ChatOptionsSheet.swift:147,152`、`ChatCreationView.swift:177`、`LessonSentenceText.swift:95`、`LessonCatalogPresentation.swift:332` | 散落 `0.25~0.85` 魔法透明度 | 区分收口至 `textTertiary` / `textDisabled` | **B2** |
| **自定义深色浮层底** | 2 处 | `Features/Chat/ChatImageInputView.swift:190-191`（`0.86`）、`Features/Chat/ChatHistoryView.swift:302-303`（`toastBackdrop 0.90`） | 手工 `resolvedColor(.light).opacity(...)` 拼装深色浮层 | 收口至 `floatingSurface` / Undo Toast 令牌 | **B2 / B4** |
| **遮罩/把手/渐变底** | 4 处 | `Features/Lessons/LessonReaderPanels.swift:97,104`、`Features/Chat/ChatRecordingOverlay.swift:72-73` | 手工 `textPrimary.opacity(1/3)` 遮罩与 `background.opacity(...)` | 收口至 `scrim` / `floatingSurface` | **B2 / B3** |
| **语义色轻态底衬** | 8 处 | `Core/DesignSystem/AppStateView.swift:183`、`Features/Matching/MatchingView.swift:407`、`Features/Chat/ChatHistoryView.swift:808,813`、`Features/Lessons/LessonCatalogPresentation.swift:317`、`Features/Me/OfflineContentView.swift:374,629`、`Features/Study/StudyRatingButtons.swift:115,124` | `error/success.opacity(0.08~0.14)` | B2 评估统一轻态语义表面或维持规范比例 | **B2** |
| **插画/既有单测绑定** | 15 处 | `Features/Home/HomeScene.swift:56-187`（Canvas 风景层）、`Core/DesignSystem/AppToggleStyle.swift:9-18`（已绑定 `UILayoutAndContrastRegressionTests`） | 插画层保留；Toggle 轨道色待 B2 切页时与回归测试同步更新 | 插画**豁免** / Toggle 归 **B2** | 豁免 / B2 |

### 5.3 硬编码圆角数值与 `.continuous` 曲率（29 处数字 + 87/120 处缺 `.continuous`）

| 类别 | 数量 | 位置与现存数值 | 收口目标令牌 | 归属批次 |
| :--- | :-: | :--- | :--- | :---: |
| **悬浮大卡 24pt** | 1 处 | `Features/Study/StudyCardChrome.swift:20`（`24, .continuous`） | `Tokens.Radius.floating`（24pt） | **B2** |
| **聊天气泡与输入栏漂移** | 5 处 | `Features/Chat/ChatCompactLayout.swift:16,18,22,84,186`（`20 / 5 / 20 / 13`） | `Tokens.Radius.bubble(18)` + `bubbleTail(6)` + `bubbleAuxiliary(8)` + `button(12)` | **B3** |
| **孤立 15pt 圆角** | 5 处 | `Features/Study/StudyFlashcardView.swift:251,253`、`StudyRatingButtons.swift:59`、`HomeCards.swift:63`、`LessonSentenceSheets.swift:65` | `Tokens.Radius.card(16)` 或 `button(12)` | **B2** |
| **其余散落孤立圆角** | 18 处 | `HomeCards.swift:93,132,155`（`23/13/19`）、`HomeView.swift:194`（`14`）、`PracticeEntryGrid.swift:137`（`19`）、`StudyView.swift:180,185,567`（`12/10/13`）、`SpellingCardView.swift:178,270`（`13`）、`DictionaryView.swift:139`（`13`）、`ChatHistoryView.swift:446`（`14`）、`LessonTransportControls.swift:85`（`14`）、`LessonHeaderView.swift:151`（`14`）、`LessonView.swift:276,504`（`16/20`）、`NotebookView.swift:137-145`（`10`）、`MeSharedComponents.swift:33-41`（`10`） | 归入 `Tokens.Radius` 阶梯（`button 12` / `card 16` / `bubble 18` / `floating 24`） | **B2 / B3** |
| **缺失 `.continuous` 曲率** | 87 / 120 处 | 覆盖 `AppCardStyle.swift:10`、`AppButtonStyle.swift:24`、`AppInputStyle.swift:28,31`、`AppTag.swift:36,38` 及各 Feature 视图 | 统一使用 `RoundedRectangle(cornerRadius: ..., style: Tokens.Radius.cornerStyle)` | **B2 / B3** |

### 5.4 硬编码分隔线与 TabBar 数值漂移

| 类别 | 数量 | 位置与现存问题 | 收口目标令牌 | 归属批次 |
| :--- | :-: | :--- | :--- | :---: |
| **硬编码 `1pt` / `0.5pt` 分隔线与 `Divider()`** | 27 处直接定义 + 3 个复用组件 | `LessonsView.swift:534,586`（`CatalogGroupDivider`）、`SettingsView.swift:561`（`SettingsDivider`）、`MeSharedComponents.swift:118`（`SpeakerGroupDivider`）、`LessonTransportControls.swift:35`（`0.5pt`）、`LessonLookupCard.swift:207`（`Divider()`），及 `MatchingView` / `NotebookView` / `ChatOptionsSheet` / `ChatHistoryView` / `Grammar*` / `WordbookView` / `DictionaryWordDetailView` / `DictationView` / `StatisticsView` / `LearningHubView` / `PracticeEntryGrid` / `SpeakingTask*` | `Tokens.Colors.separator` + `Tokens.Separator.hairlineWidth(displayScale:)`（物理 1px） | **B2 / B3** |
| **TabBar 尺寸漂移** | 1 组 | `App/RootTabView.swift:336,345,363`（图标 `22pt` / 项高 `50pt` / 内距 `5pt`）vs `Tokens.TabBar`（`18 / 46`） | 与 B3 悬浮玻璃胶囊 TabBar 重构一并对齐单一真值 | **B3** |

---

## 6. 逐项勾销清单（合并文档第 1 章与第 6 章方案 B 全量条目）

> 批次路线规划说明：**B1** 令牌层与对比度守卫（本批，不切页面）→ **B2** 三主题切换器（`AppDisplayPreferences`）与全站颜色/海拔/次文/1px 分隔线接入 + 回归测试更新 → **B3** 玻璃材质 TabBar（`.regularMaterial` / iOS 26 `.glassEffect` + `EdgeEffect`）与气泡辅角/全站 `.continuous` 圆角收口 → **B4** 方案 B 弹簧动效契约、`AppHaptics`、`AppUndoToast` 与 8pt 长按避让 → **B5** 无障碍高对比度（`IC-Light/IC-Dark` via `colorSchemeContrast`）。

### 6.1 合并文档第 1 章（配色系统：三主题色值梯度与自适应保护）

| 编号 | 来源章节 | 条目内容 | 状态标注 | 说明 |
| :-: | :--- | :--- | :---: | :--- |
| **1-01** | `1.1` | 浅色主题核心海拔与文字色阶（L0 `#FFFFFF`、L0-Grouped `#EFEFF4`、L1 `#FFFFFF`、输入槽 `#F2F2F7`、次文 AA `#6C6C70`、分割线 `#C8C7CC@60%`、遮罩 `#000A26@20%`） | **本批落地 (B1)** | 完整写入 `ThemePalette.light` 并通过对比度单测；页面切换归 B2 |
| **1-02** | `1.1` | 浅色主题列表交互子色（置顶 `#F7F7F7`、按压 `#E5E5EA`、选中 `#E9F0FA`、模糊底 `#F2F2F2@90%`、轻态 `000@6%`） | **后续批次 (B2/B3)** | 随分组列表样式与材质组件接入时按需补齐 |
| **1-03** | `1.1` | 浅色经典绿发出气泡 `#E1FFC7` / 社交壁纸配色 | **不适用** | 偏重 IM 社交壁纸风，不符合本 App 专注学习视觉定位；发出气泡沿用品牌蓝系 |
| **1-04** | `1.2` | 深色 OLED 主题 6 级海拔梯度与核心色阶（L0 `#000000`、L0.5 `#0F0F0F`、L1 `#1C1C1D`、L2 `floatingSurface #252525`、L3 `elevatedSurface #2C2C2E`、分割线 `#545458@55%`、次文 `#98989E`、强调字 `#3E88F7`、错误 `#EB5545`、遮罩 `#000000@60%`） | **本批落地 (B1)** | 完整写入 `ThemePalette.darkOLED` 并通过对比度单测；页面切换归 B2 |
| **1-05** | `1.2` | 深色发出气泡蓝微渐变 `[#61BCF9, #0088FF]` 与高饱和紫蓝社交渐变 | **后续批次 (B3) / 紫蓝不适用** | B1 预留同色相微渐变起止色位；B3 聊天页验证白字可读性后决定；紫蓝社交渐变不适用 |
| **1-06** | `1.3` | 深蓝着墨主题（Night Tinted）HSB 派生体系（基准 `#2EA6FF`、L0 `#18232E`、L1 `#213040`、L3 `#2B3E52`、输入槽 `#131D26`、分割线 `#384657`、次文 AA `#92ACC4`、弱文 `#83898F`、错误 `#FF6767`、遮罩 `#081018@60%`） | **本批落地 (B1)** | 完整写入 `ThemePalette.darkTinted` 与 HSB 派生验证函数；设置页切换入口归 B2 |
| **1-07** | `1.4` | 配色自适应保护机制（强调色亮度钳制 `0.705 / 0.55`、气泡前景反色阈值 `0.705 / 0.735`、深色降眩光红） | **本批落地 (B1)** | 在 `ThemeColorDerivation` 落地纯函数与单元测试；不建设自由调色盘皮肤编辑器（不适用） |

### 6.2 合并文档第 6 章（含冲突裁决 C1–C7 全部方案 B 条目）

| 编号 | 来源章节 | 方案 B 条目内容 | 状态标注 | 说明 |
| :-: | :--- | :--- | :---: | :--- |
| **6-01** | `6.1 / C1` | 拆分 `primaryFill(#007AFF)` 与深色 `accentText(#3E88F7)` / Tinted `accentText(#2EA6FF)`，保住白字按钮 `≥ 4.02:1` | **本批落地 (B1)** | 写入三主题色板 + `Tokens.Colors.primaryFill`/`accentText` + G1/G3 对比度守卫单测 |
| **6-02** | `6.1 / C2` | 深色画布迁至 OLED `#000000` 并新增 `groupedBackground`（浅 `#EFEFF4` / OLED `#000000` / Tinted `#18232E`） | **本批落地令牌 (B1)** | B1 新增令牌与三主题值；业务页全局切换归 **B2** |
| **6-03** | `6.1 / C2` | 深色 L1 卡片 `#1C1C1D`、L3 模态卡 `elevatedSurface(#2C2C2E)` 与 `floatingSurface` | **本批落地令牌 (B1)** | B1 新增令牌与三主题值；卡片与弹窗迁移归 **B2** |
| **6-04** | `6.1` | `surfaceBlue` 三主题配对（`#E6F2FF` / `#00254D` / `#1E3A58`）与 `textPrimary`（`#131313` / `#FFFFFF` / `#FFFFFF`） | **本批落地令牌 (B1)** | 写入三主题色板；既有静态成员不动 |
| **6-05** | `6.1 / C3` | `textSecondary` 对比度修正与双底 AA 守卫（`#6C6C70` / `#98989E` / `#92ACC4`）+ 禁用灰 `textDisabled` 独立语义 | **本批落地令牌与守卫 (B1)** | B1 写入三主题色板并加 G2 全底 AA 单测；旧 `Tokens.Colors.textSecondary` 原地切换与清理 20+ 处 `opacity` 绕行归 **B2** |
| **6-06** | `6.1` | `textTertiary` 收敛中性灰（去冷绿偏色）并撤除 Asset Catalog 分散定义 | **本批定义新值 / 清理归 B2** | B1 在三主题色板写入中性灰且保留旧 `TextTertiary.colorset` 通过 `validate_scaffold.py`；B2 切页时统一撤除旧 Asset 并同步更新登录页与回归测试 |
| **6-07** | `6.1` | 保留 `border` + 新增 `separator` 语义色与物理 1px 线宽（`1 / displayScale`） | **本批落地令牌 (B1)** | B1 新增 `separator` 与 `Tokens.Separator.hairlineWidth(displayScale:)`；全仓 27+ 处 `1pt` 线替换归 **B2/B3** |
| **6-08** | `6.1 / C4` | 深色/Tinted 语义色：`success` 提亮至 `#48C762`、`error` 改为降刺眼 `#EB5545` / `#FF6767` | **本批落地令牌与守卫 (B1)** | B1 写入三主题色板 + G4 双底 AA 单测；旧页面切换归 **B2** |
| **6-09** | `6.1` | 保留 `playerControlsBackdrop` + 新增 `scrim` 统一蒙层 | **本批落地令牌 (B1)** | B1 新增 `scrim`；业务遮罩替换归 **B2/B3** |
| **6-10** | `6.2 / C6` | 新增 `Radius.floating = 24pt`、气泡连续辅角 `Radius.bubbleAuxiliary = 8pt`、尾角 `bubbleTail = 6pt` 与 `.continuous` 曲率常量 | **本批落地令牌 (B1)** | B1 只加令牌不动既有 `16/12/18`；连续气泡分组渲染与 29 处圆角 + 87 处 `.continuous` 收口归 **B2/B3** |
| **6-11** | `6.2` | `Spacing`（4pt 网格）、`Typography`（14 档 Metrics + 逐步淘汰 7 旧字号）、`Flashcard`（3D 几何参数） | **后续批次 (B3+) / 保持不变** | 现有 4pt 网格与闪卡参数完整保留；7 个旧字号接口淘汰留后续批次 |
| **6-12** | `6.2 / C6` | `TabBar` 尺寸漂移收口 + 升级 `.regularMaterial` / iOS 26 `.glassEffect` + 轻投影 + 滚动边缘渐隐 `EdgeEffect` + `accessibilityReduceTransparency` 降级 | **后续批次 (B3)** | 需配合底栏容器与无障碍降级专项验证，本批不触碰 `RootTabView` |
| **6-13** | `6.2 / C5` | 方案 B 弹簧体系扩容（`snappy(0.28, 1.0)`、`interactive(0.30, 0.85)`、`tracking(0.08, 0.85)`）+ 重签 `tabSelection` 弹簧契约（`.spring(0.32, 0.82)`） | **后续批次 (B4)** | 需同步重签 Figma 动效基线与闪卡/Tab 交互验收，本批不改 `Tokens.Motion` |
| **6-14** | `6.2` | `AppHaptics` 分级触觉（含 `prepare()` 预热）+ `AppUndoToast`（24pt 圆角、5s 可撤销）+ 课文长按左边缘 `8pt` 避让 | **后续批次 (B4)** | 交互组件与手势专项，依赖 B1 的 `Radius.floating(24)` 与 `floatingSurface` |
| **6-15** | `6.3` | 未 Token 化硬编码与数值漂移收口（第 5 章全仓审计 5 大类清单） | **后续批次 (B2/B3)** | B1 完成审计建账与目标令牌就位；B2 清颜色/次文/分隔线，B3 清圆角/气泡/TabBar |
| **6-16** | `6.4 / C7` | 同步重写 `speaker-values` 规范与 `UILayoutAndContrastRegressionTests` 旧色板基线、补齐高对比度 `IC-Light/IC-Dark`（`colorSchemeContrast`） | **后续批次 (B2 / B5)** | B2 切页时同步更新 `validate_scaffold.py` 与旧回归测试；无障碍高对比度 4 模式归 **B5** |
| **6-17** | `0.2 / 4.4` | 搬运 Telegram 源码/私有 API、全屏手势劫持、花哨动态壁纸、下拉隐藏归档、无显式按钮的隐藏滑操 | **不适用** | 合规红线与专注学习心流红线，明确永久排除 |

**勾销统计摘要（共 24 项）**：
- **本批落地 (B1)**：13 项（含 3 项完整落地色板/算法/单测 + 10 项令牌层与守卫落地、页面接入按计划承接至 B2/B3）
- **后续批次 (B2～B5)**：9 项（业务页切色与旧测试更新 B2、材质/圆角/气泡/TabBar B3、动效/触觉/Undo B4、高对比度 B5）
- **不适用**：2 项（经典绿/社交壁纸与合规/心流红线项；另 1-05 中紫蓝社交渐变局部不适用）

---

## 7. 实施步骤与端到端验证方案（获批后执行）

### 7.1 分支同步与计划归档（前置步骤）
```bash
git fetch origin
git checkout feat/telegram-theme-b
git merge origin/main
mkdir -p docs/plan
cp /data/home/.claude/plans/b-b1-tingly-island.md docs/plan/2026-12-25-telegram-theme-b-b1-plan.md
```

### 7.2 B1 变更文件清单（严格限定 5 个文件，0 业务视图改动）
1. **新增** `Core/DesignSystem/ThemePalette.swift`：定义 `AppTheme`、`ThemeColorSpec`、`ThemePalette`（三主题完整色板）、`ThemeColorDerivation`（HSB 派生与亮度/反色保护）、`EnvironmentValues.appTheme`，以及 `extension Tokens.Colors` 新增方案 B 语义令牌（`groupedBackground`、`elevatedSurface`、`floatingSurface`、`inputSurface`、`scrim`、`primaryFill`、`accentText`、`separator`、`textDisabled`），全程补充面向新手的中文注释。
2. **修改** `Core/DesignSystem/Tokens.swift`：仅新增 `Tokens.Radius.floating`（`24`）、`Tokens.Radius.bubbleAuxiliary`（`8`）、`Tokens.Radius.bubbleTail`（`6`）、`Tokens.Radius.cornerStyle`（`.continuous`）与 `enum Tokens.Separator`（`hairlineWidth(displayScale:)`）；**逐字节保留所有既有颜色、圆角、间距、排版、动效、闪卡、TabBar 成员不变**。
3. **新增** `Tests/ThemeTokensContrastTests.swift`：实现第 4 章 G1～G5 全套对比度守卫、三主题色值精确性、HSB 派生/反色保护、物理 1px 线宽及“旧令牌零变化”断言。
4. **修改** `Scripts/select_xctest_targets.py`：在 `CORE_APP_TEST_FILES` 中登记 `"ThemeTokensContrastTests.swift"`，保证零孤儿测试守卫通过。
5. **新增** `docs/plan/2026-12-25-telegram-theme-b-b1-plan.md`：同步留存本计划文档。

### 7.3 验收矩阵（不触发 IPA）
1. **Linux 本地静态门禁**：
   - `python3 -I Scripts/validate_scaffold.py .`（验证 `project.yml`、既有 10 对 Speaker 实测色未被破坏、7 组 Asset Catalog 完整）
   - `python3 -I -m unittest discover -s Scripts -p 'test_select_xctest_targets.py' -v`（验证零孤儿守卫与增量/全量判定脚本全绿）
   - `git diff --stat` 核验 **0 处** `App/` 或 `Features/` 业务页面被修改
2. **macOS Simulator XCTest（通过 PR 触发 `.github/workflows/ios-tests.yml`）**：
   - 确认因修改 `Core/` 自动进入 `scope=full`，完整编译生成工程并在干净 Simulator 上跑完含 `ThemeTokensContrastTests` 与 `UILayoutAndContrastRegressionTests` 在内的全量测试，确保 `failed == 0 && skipped == 0`。
3. **IPA 红线核查**：不推送 `v*` tag，不手动触发 `.github/workflows/ios-ipa.yml`。
