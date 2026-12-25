# G1 玻璃引擎与悬浮底栏实施计划

## 0. Context｜背景与审批边界

2026-12-25，`english-learning-ios`，本地 `feat/telegram-theme-b`，`511b0cc`，核查时工作区干净。B2 已完成悬浮底栏，但兼容档仅有系统材质与渐变细线，不能证明真实折射，也没有纯黑边光下限。G1 只升级这条路径：用 UIKit `GlassSurfaceView` 处理背景采样、折射和独立高光，SwiftUI 保持布局、导航与交互。

**状态：实现与 macOS 模拟器 XCTest 已通过；真机视觉/能耗准入未完成。** 本计划随 G1 PR 归档。最新 PR CI 使用 XcodeGen 生成工程并创建干净 iPhone Simulator，`EnglishLearningTests` 共运行 1303 项、0 失败。CI 通过不替代真实 Tab/DEBUG 导航宿主的采样坐标核验、OLED 黑底像素与低亮度观感、Instruments 资源预算以及 iOS 16 旧 SDK 分支验证。按第 6.1 节准入边界，局部采样默认关闭（仅 DEBUG `-G1Sample` 手动 A/B），不能把这次交付标为真实折射通过。未构建或导出 IPA。

## 1. 本地依据与现状

- `docs/design/telegram-ios-design-inspiration-20261224.md:31,114-117` 引用 Display 的 `NavigationBackgroundView`；`docs/design/v2/telegram-ios-design-inspiration-20261224.md:141-158` 与 `docs/design/telegram-design-merge-version-20261225.md:79,187-198` 分别说明传统门控及新版 `TabBarComponent`、`GlassBackgroundComponent`、`EdgeEffect` 分层。仅据本地资料和通用 UIKit 思路独立设计，未访问或验证 Telegram 远端；下述采样、公式、阈值均为本项目提案，不是 Telegram 实现。禁复制源码、资产、私有滤镜和私有视图探测。
- `docs/plan/2026-12-25-telegram-theme-b-b{1,2,3,4}-plan.md` 分别提供主题、底栏、动效和离线页面基线。B2 第 82–95 行为旧材质契约，当前布局以源码为准；B1 的 G1–G5 是对比度守卫，不是玻璃路线图。
- `Core/DesignSystem/AppGlassSurface.swift:9-104,109-231,240-318`：`AppGlassSurface` 是文件名。复用 `GlassRenderMode`、`GlassSurfacePolicy.resolve`、`AppGlassCapsuleModifier` 和 `.appGlassCapsule(enableBlur:tintAlpha:interactive:)`；仅替换 `regularMaterialSurface(for:)` 的默认实现，保留旧实现兜底。`.appChromeBarSurface` 未见外部调用，不迁移。
- `App/RootTabView.swift:158-190,364-487,599-602`：生产 `RootTabLayout → RootTabBarDock → CapsuleTabBar → .appGlassCapsule`，第 478 行为唯一直接业务调用；同文件预览及 `App/DebugSeed/DebugRouteHostView.swift:169-183` 复用 Dock。`Core/DesignSystem/AppScrollEdgeEffect.swift:38-145` 的 `BottomEdgeEffectBackdrop` 和 `.appBottomScrollEdgeEffect` 是独立护边，不是采样源。
- `App/RootTabLayout.swift:39-157,237-257,339-423` 已有内容与栏分层、实测占高和 `RootTabSafeAreaInsetBridge`。`App/AuthRootView.swift:57` 注入主题覆盖；`Core/DesignSystem/ThemePalette.swift:333-390,604-610` 的 `appPalette` 区分 OLED `#000000` 与 Tinted `#18232E`；`Core/DesignSystem/Tokens.swift:12-16` 的旧深色背景却是 `#131313`。不可用旧背景冒充纯黑。

## 2. 目标、非目标与通过条件

- **真实折射**：在支持自绘的真机、真实根容器和离线条纹夹具上，固定模糊与着墨，开关位移后边带特征沿法线移动至少 1pt，中心偏移不超过 0.5pt；滚动时方向正确，停止后 100ms 内收敛或撤掉过期图。回退画面不计作折射通过。
- **OLED**：无文字、列表、阴影衬托的 `#000000` 上，@2x/@3x 的顶、底、左右端和四段圆弧连续可辨，不能靠整块泛灰。取同尺寸、同底色、仅关边光的对照图，转 sRGB 8 位，以 `Y′=0.2126R′+0.7152G′+0.0722B′` 计；沿轮廓每 1pt 取向内 2 个物理像素的峰值差，目标各段 ≥95% 样点 `ΔY′≥24`，顶段中位数 ≥40，无连续超过 2pt 的暗缺口；中心开关边光差 ≤2。阈值为拟定验收值，非实测。真机低亮度再看是否刺眼、断边。无采样兼容档仍须过边光；原生档独立核验，必要时只补缺失轮廓；不透明档验清晰实线，不强制光效。
- **不回归**：常规胶囊 62pt、Dock 65pt，辅助字号随实测增高；末项可见、五项可点、导航身份稳定、键盘和阅读页隐藏恢复正常。性能及无障碍须通过第 4–6 节。
- **非目标**：不重建 Tab/导航栈，不全站换皮，不加搜索钮、拖动透镜、动态光源、壁纸或第三方库，不把原生 iOS 26 玻璃统一改为截图方案。

## 3. UIKit 引擎设计（下述新符号均为拟新增）

### 3.1 显式内容源与刷新

1. 在 `RootTabLayout` 持有会话局部 `GlassBackdropSource`，只向 bar 子树注入。复用 `RootTabSafeAreaBridgeView` 已找到的顶层控制器候选，不改变其 inset 写入与撤销；单独弱引用唯一可见、同窗且覆盖采样区的内容容器 `viewIfLoaded`。排除栏本身、包含栏的祖先、根宿主、模态和不确定来源；不截 `UIWindow`，不临时隐藏栏，不另套 `UIHostingController`。纯 SwiftUI 预览、未挂载或无法隔离时直接走无采样档。
2. 主线程在布局提交后用 `convert` 转换胶囊到源坐标，按最大位移与模糊核外扩，限定交集；用小尺寸 `UIGraphicsImageRenderer` 平移、裁剪后 `drawHierarchy(in:afterScreenUpdates: false)`，保持源原比例，不把全页缩成一条。边界复制后裁回，透明处按当前画布合成。返回失败、空透明图、非法几何或不支持内容时丢弃；**有效纯黑不是失败**。小位图不保证遍历成本小，必须先测源。像素只存内存，不记录、不落盘、不跨会话。
3. 首次可见、尺寸/缩放/主题改变、切 Tab、页面切换完成、回前台、显式内容失效时合并请求。仅在已确认源内观察与胶囊相交的活动 `UIScrollView.contentOffset`，不接管 delegate；偏移事件唤醒限频 `CADisplayLink`，停止后补末帧并停表。视图更新不等于帧时钟。转场未稳定、无法可靠监听、内容持续变化又无失效信号时退到实时系统材质；不长期展示旧图。隐藏、离窗、后台、切源、登出立即失效，移除观察、取消任务并清纹理。用源/尺寸/主题代次丢弃迟到结果。

### 3.2 折射和 Fresnel 边光

- `GlassSurfaceView: UIView` 分开外部阴影、内裁剪材质、折射边带、主题着墨和独立高光。保留实时系统材质作中心及无采样底层，边带用处理后的局部源图替代对应区域，向中心羽化；同一区域不叠两套完整模糊、阴影或描边。护边不入采样图，边带按主题压制高频文字，防止露出锐利第二份列表。
- 以实际 `bounds` 计算胶囊半径 `min(w,h)/2`，同一圆角路径提供裁剪、`shadowPath` 与内描边。使用到胶囊中轴线段的最近点求外法线 `n` 和内距 `d`；仅在内侧宽 `b≈6–9pt` 有效。令 `t=clamp(d/b,0,1)`，向内采样 `p′=p−n·A·4t(1−t)`，初值 `A=2–3pt`，两端位移为零。缓存几何生成的 RG 位移图，用公开 Core Image `CIDisplacementDistortion` 配合轻量 `CIGaussianBlur`；中性向量、Y 轴、标度和 pt/px 用网格标定，位移图按数据而非颜色解释。串行后台任务复用 `CIContext`，只传不可变快照；主线程提交 `CALayer.contents`，禁止隐式动画。
- 用圆弧截面近似 `cosθ=√(1−(1−t)²)`，采用 Schlick Fresnel 近似 `F=0.04+0.96(1−cosθ)^5`；以法线与左上固定光向点积调节亮弧，底部保留柔反射。将光强映射为不依赖背景亮度的独立环境反射高光 alpha，正常 source-over 合成。OLED 初值：物理 1px 内圈白色 alpha 下限 0.16，主光约 0.35–0.50，内侧柔带迅速衰减至零。用 `Tokens.Separator.hairlineWidth(displayScale:)` 对齐半线宽；按真实屏幕倍率缓存轮廓，不随采样降分辨率。浅色补暗侧细线，Tinted 保留蓝灰底，增强对比度提高轮廓下限。沿用白色着墨 0.10/0.025，不靠加亮整个底栏解决黑底问题。

## 4. 桥接、兼容和资源预算

- 拟新增 `GlassSurfaceRepresentable: UIViewRepresentable` 与值配置，读取 `appPalette`、`colorScheme`、`displayScale`、对比度、降低透明度及动态效果偏好。`makeUIView` 建层一次；`updateUIView` 差量更新配置和源；`layoutSubviews` 更新尺寸与路径；`dismantleUIView` 断开所有观察和任务。作为 `.background`，不提供固有占高，不拦截触摸、不暴露辅助元素。业务 API 和默认参数不变。
- 保持三档公开语义，不给 `GlassRenderMode` 增加破坏穷举的分支。① `!enableBlur`、降低透明度或 `tintAlpha≥0.95` 优先纯色卡面、1pt 实线、无模糊/阴影/采样，护边同步纯色；② `compiler(>=6.2)` 且 iOS 26+ 保留 `.glassEffect` 与 `interactive`，不开采样；③ `.regularMaterial` 内部优先自绘，缺源、低电量、热压力、低性能或超时则系统材质＋独立静态边光。保留旧 SwiftUI 实现作紧急回滚，避免两条同时绘制。Reduce Motion 停交互动效，采用静态边光及实时材质，不做动态位移。
- 初始预算：局部图从 1px/pt 起步、最长边不超过 1024px，活动最高 30Hz，静止/隐藏/后台持续采样 0Hz；单任务在途、只保留最新待处理请求。目标主线程捕获与提交合计 p95 ≤2ms，后台每帧 p95 ≤8ms，额外常驻内存 ≤8MiB；同机对照 60 秒滚动，卡顿率增量 ≤1 个百分点，静止 60 秒无周期唤醒。用 Instruments 比较时间、内存和能耗。连续超预算先降至 15Hz，再停采样；严重热压力或低电量直接停。预算为准入条件，非性能承诺。

## 5. 底栏接入

- `App/RootTabView.swift` 保留五个静态分支、`effectiveHighlightedTab`、`selectTab` 及重选语义。`Tokens.TabBar`（`Core/DesignSystem/Tokens.swift:224-249`）维持单项最小 54pt、内距 4pt、顶距 3pt、底距 0、五项侧距 15pt、最大宽 500pt。只替换外壳背景，不给整栏套变形或裁掉按钮。
- 保留 `measuredBarHeight`、`activeBarInset`、UIKit `additionalSafeAreaInsets.bottom` 与 SwiftUI `.safeAreaInset` 互斥、`rootTabBarBottomInset`、键盘隐藏、阅读/听写隐藏及 50ms 恢复防抖。内容全屏滚过栏后，末项可停在栏上；`BottomEdgeEffectBackdrop` 保留 20pt 羽化和 Home 指示条延伸。仅在 Dock、护边和降级面局部按 `appPalette` 解析背景，避免旧 `#131313` 抬黑，不改全局 `Tokens.Colors`。
- 选中 `matchedGeometryEffect(id: "selected-tab")`、`Tokens.Motion.tabSelection`、回弹、触觉、非选中 0.65/增强 0.85 和原生选中 0.85/其余 1.0 继续沿用。核对实色与复杂背景的阅读对比，必要时仅调局部遮罩和前景；保留 `contentShape(Rectangle())`、≥44×44pt、`tab.<rawValue>`、`.isSelected`、主导航分组及 VoiceOver 顺序。Toast 与录音浮层不进入折射图。

## 6. 实施清单与验证（G1 PR 执行记录）

### 实施与静态验证状态

- **已实现**：会话局部、弱引用的 UIKit 来源桥接；只在显式 DEBUG `-G1Sample` 下遍历候选容器与采样。默认实时 `UIVisualEffectView` 与独立静态边光，不能宣称默认画面含折射。
- **已实现**：折射法线/位移曲线、Core Image 位移图校准、模糊/主题压制、独立物理像素 Fresnel 边光；`-G1NoDisplacement`、`-G1NoRim` 与 `-G1Legacy` 供离线对照。
- **已实现**：玻璃几何、黑底边光与三主题选中态对比度、30→15→停采样预算的 XCTest；旧测试目标清单原已包含 `GlassTabBarBehaviorTests.swift`，没有新增测试文件。
- **已通过**：新增与修改 Swift 文件的 tree-sitter Swift 语法解析；`Scripts/validate_scaffold.py .`；`Scripts/test_select_xctest_targets.py`（25 项通过）；`git diff --check`。
- **已通过（PR CI）**：GitHub Actions `iOS XCTest` run `51798833843` 在 macOS 上成功执行 XcodeGen 工程生成、干净 iPhone Simulator 创建与 `EnglishLearningTests`，共 1303 项、0 失败（`** TEST SUCCEEDED **`）。本地仍通过 tree-sitter Swift 语法解析、`Scripts/validate_scaffold.py .`、`Scripts/test_select_xctest_targets.py`（25 项）与 `git diff --check`。
- **未执行/未覆盖**：iOS 16 旧版 Xcode SDK 编译、真实 Tab 与 DEBUG 导航宿主采样可行性、真机截图位移网格标定、OLED 像素阈值与低亮度观感、VoiceOver/键盘/阅读页真机回归、Instruments 60 秒功耗与内存测试。
- **处理方式**：由于真实来源隔离与真机性能准入尚无设备证据，默认不打开 `-G1Sample`，不将合成/静态边光或系统材质写成“折射通过”。目标真机完成上述未测项目后，再按结果决定是否移除 DEBUG 门控并默认启用。

1. **基线与采样可行性**：在 `Tests/GlassTabBarBehaviorTests.swift`、`Tests/RootTabLayoutTests.swift` 增加纯黑、彩条、滚动、异色浮层夹具；拟新增 `Core/DesignSystem/GlassBackdropSource.swift`，在 `App/RootTabLayout.swift` 暴露受限源。先验证真实 Tab 与 DEBUG 导航宿主坐标、无自采样、源撤销和耗时。若主路径无法隔离或达标，停止默认启用并报告，不以渐变冒充折射。
2. **光学与资源**：拟新增 `Core/DesignSystem/GlassSurfaceView.swift`、`Core/DesignSystem/GlassOptics.swift`；扩充 `Tests/GlassTabBarBehaviorTests.swift`，测中性位移、中心零位移、曲面连续、倍率、黑底像素、失败切档、迟到帧及停表。复用现有测试文件；若拆新测试须同步 `Scripts/select_xctest_targets.py:342` 的 `CORE_APP_TEST_FILES`。
3. **桥接与接入**：拟新增 `Core/DesignSystem/GlassSurfaceRepresentable.swift`，修改 `Core/DesignSystem/AppGlassSurface.swift`、`App/RootTabView.swift`、`Core/DesignSystem/AppScrollEdgeEffect.swift`，按第 4–5 节接线。先用内部开关对照旧版，通过后仅兼容档默认启用。核对 `enableBlur=false`、0.95 边界、运行时无障碍切换、无源预览与原生双守卫。新增代码写面向新手的中文注释。
4. **回归与准入**：`project.yml:1-27,65-87` 已收录 App/Core/Tests，iPhone iOS 16+，不手改生成工程。未来获准构建后在离线 macOS/Xcode 环境用 XcodeGen 和 `EnglishLearning` scheme 做 Debug 模拟器构建及 `EnglishLearningTests`；覆盖旧 SDK 与 Xcode 26 原生分支。重点运行 `GlassTabBarBehaviorTests`、`RootTabLayoutTests`、`RootTabNavigationContainerTests`、`UILayoutAndContrastRegressionTests`、`ThemeTokensContrastTests`，另跑 `Scripts/validate_scaffold.py` 与 `Scripts/test_select_xctest_targets.py`。不导出 IPA。
5. **视觉与能耗**：复用 `App/DebugSeed/DebugRouteHostView.swift` 与 B4 离线路由 `home`、`lessons`、`chat-list`、`chat-detail`、`study-flashcard`；覆盖浅色、OLED、Tinted、纯黑空底、明暗条纹、快速滚动、切页、键盘、阅读返回、辅助大字号、VoiceOver、强对比度和省电。固定设备、倍率和内容对照旧版/自绘/关位移/关高光，记录实际渲染档和性能，不记录业务图像。模拟器看几何，OLED 真机看黑位与低亮度，较低性能真机看降档及功耗。未测项目明确标为待验证。

## 7. 风险与后续边界

源树不可隔离、特殊渲染层缺图或主线程遍历过重时，回到实时系统材质＋静态边光，不抓全窗、不读私有层；需要显式业务页提供纹理或重组容器时另案评估。滚动错位、重影、代次冲突先撤掉位移层；边光过强只调光带，不改背景黑位。若真实主路径只剩降级，标记 G1 折射未通过。

G1 交付引擎、桥接、底栏和验收依据。顶栏、聊天输入栏、播放控件、Toast、菜单、多表面共享采样与交互透镜留待后续独立定范围；本地未核实已有玻璃 G2/G3 编号或承诺，不预设排期。
