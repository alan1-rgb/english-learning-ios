# G1 加强版实施计划：纯色可辨、滚动折射、选中胶囊不越界

## Context｜为什么做

基线已核实：`origin/main = 515c2e87817f46e89c6b36a34c119164dc0b2179`（含 PR #93），不是当前 `feat/telegram-liquid-glass-g1` 的提交。真机反馈纯黑、纯白底栏几乎隐形，选中胶囊有左溢，滚动缺少流动感。先解决**最终画面可见性、几何约束、生产采样是否生效**，再谈与 Telegram 的相似度。截图对应 iOS、编译器、实际渲染档、是否处于动画中均未验证，不预判单一根因。

本轮只出计划。实施时从 `515c2e8` 新建 `feat/telegram-liquid-glass-g1-strengthen`，将本计划归档为 **`docs/plan/2026-12-26-telegram-liquid-glass-g1-strengthen-plan.md`**，连同参数依据、验收记录与实现一起纳入该分支提交，不覆盖旧计划。不做 G2/G3、不重建 Tab/导航、不改业务、不加依赖，不复制 Telegram 源码、资产或私有滤镜。

## 1. 主线现状参数表

除特别说明，成对数据均按 **OLED 深色 / 浅色** 排列，alpha 为 0–1；pt 是逻辑点，px 为物理像素或明确注明的采样像素。

| 项目 | 515c2e8 实际生效值及依据 |
|---|---|
| 选档 | `Core/DesignSystem/AppGlassSurface.swift:52–85,182–225`：编译器 ≥6.2 且 iOS ≥26 才用 `.glassEffect(.regular.tint(...))`，非减弱动态时可交互；否则走兼容档。关闭模糊、减少透明度或 tint ≥0.95 优先用实底 + 1pt 描边。原生档不经过 `GlassSurfaceView`，没有 G1 自绘边光或自定义折射。 |
| 材质与阴影 | `AppGlassSurface.swift:33–43`、`GlassSurfaceView.swift:60–81`：白 tint 0.025 / 0.10；兼容 `.systemMaterial → band → tint → rim`，外层黑影 0.36 / 0.10、半径 14pt、偏移 (0,6)pt。原生系统内部半径、阴影未公开为本项目可调常量。`-G1Legacy` 的一像素渐变不是默认实现。 |
| 边光 | `Core/DesignSystem/GlassOptics.swift:26–31,46–77`：首 1 **px** 为核心，至 4px 截止，衰减 `exp(-1.35×max(dPx−1,0))` 另乘末端淡出；白边衰减前 `0.16 + 0.44×reflection`（增强对比基数 0.27），浅色背光半圈黑 0.20（增强 0.36）。@3x 实心部分只有约 0.33pt；白底迎光白边、黑底黑阴影都无法独立提供对比。 |
| 折射与模糊 | `GlassOptics.swift:11–23,95–98,133–178`：带宽 8pt，向内法线峰值 2.5pt，内外端为零；CI scale 16 是标定输入，不是 16pt 位移。仅动态带 `CIGaussianBlur` 半径 2.2 采样 px（1px/pt），画布洗色 0.58 / 0.46。系统材质半径未验证。 |
| 动态开关 | `Core/DesignSystem/GlassSurfaceRepresentable.swift:5–16,46–53`：兼容档仅 DEBUG `-G1Sample` 且未减少透明度/动态才采样；**Release 兼容档当前没有这层滚动位移**。`-G1NoDisplacement`、`-G1NoRim` 用于分离变量。原生由系统驱动，不能由此推断其无折射。 |
| 布局与动画 | `App/RootTabView.swift:365–490`、`Core/DesignSystem/Tokens.swift:156–157,193–195,232–247`：五按钮、零间距、每项 ≥44×54pt、内距 4pt、常规栏高 62pt、Dock 65pt、宽上限 500pt。选中背景在各按钮内用 `matchedGeometryEffect`，透明度原生 0.85、兼容/实底 1。弹簧 response 0.32、dampingFraction 0.82；图标按压 0.87、0.10/0.14s。玻璃背景的裁切不约束按钮内的选中背景。 |

## 2. Telegram 对照参数表与首轮目标

**证据状态：官方在线核验未完成，已按两轮上限停止。** 盒子现有 Playwright MCP 指向 `~/figma-profile`，非指定持久目录 `~/.config/playwright-mcp-profile`；指定目录的有头 MCP 只读调用在启动前被环境拦截。未使用错配目录、临时 profile、无头模式、WebSearch 或其他联网替代。未取到官方文件不等于官方没有参数。

以下“摘录”仅指主线 `docs/design/telegram-design-merge-version-20261225.md:195–198,213,385–388` 和 `docs/design/v2/telegram-ios-design-inspiration-20261224.md:145–160,175` 指向的 [Telegram-iOS 固定提交 4334a02](https://github.com/TelegramMessenger/Telegram-iOS/tree/4334a025cfdfcbf10ed5d98d5f07914797e7c19f)，并非本轮一手验证。原文件定位：[材质](https://github.com/TelegramMessenger/Telegram-iOS/blob/4334a025cfdfcbf10ed5d98d5f07914797e7c19f/submodules/TelegramUI/Components/GlassBackgroundComponent/Sources/GlassBackgroundComponent.swift#L317-L367)、[布局](https://github.com/TelegramMessenger/Telegram-iOS/blob/4334a025cfdfcbf10ed5d98d5f07914797e7c19f/submodules/TelegramUI/Components/TabBarLayout/Sources/TabBarItemsLayout.swift#L84-L111)、[Tab 动效](https://github.com/TelegramMessenger/Telegram-iOS/blob/4334a025cfdfcbf10ed5d98d5f07914797e7c19f/submodules/TelegramUI/Components/TabBarComponent/Sources/TabBarComponent.swift#L728)。**目标是工程试调值，不宣称已复刻官方数值。**

| 项目 | Telegram 公开值核验状态 | 本项目现值 → 建议起点 |
|---|---|---|
| 常规材质 tint | 摘录 `.regular` 白 0.025 / 0.10 | 保持 0.025 / 0.10，不用整栏增白换轮廓。 |
| 边光宽度 | 未验证 | 1px 核心 / 4px 截止 → 1.0pt 核心、至 2.5pt 平滑收尾。按 displayScale 算覆盖率，内绘、抗锯齿，不加粗成实线框。 |
| 边光 alpha | 未验证 | 由单侧反光 → 深色全周白底线 0.24，主光峰 0.58，右下次峰 0.36；浅色全周黑底线 0.14，背光峰 0.26，另在内侧 1.0–2.5pt 放白高光峰 0.55，不能抵消外侧暗线。增强对比底线 0.32 / 0.22。峰值为该层最终上限，不叠加求和。 |
| 阴影 | 未验证 | 兼容黑影 0.36 / 0.10、14pt、y6 → 0.36 / 0.16、12pt、y4、x0；原生先不叠第二重阴影。黑底靠白边，不靠黑影。 |
| 位移 | 未验证 | 兼容动态 8pt / 2.5pt → 10pt / 3.5pt，峰在距边 5pt，保留平滑法线曲线与中心零偏移。原生系统值不声称等效。 |
| 模糊、洗色 | 摘录 `EdgeEffect.swift:23–29,63–92` 的 `blurRadius 1.0 / alpha 0.75` 属于滚动边缘，不是玻璃透镜半径；透镜值未验证 | 只改兼容采样带 2.2 → 1.8 采样 px，洗色 0.58 / 0.46 → 0.42 / 0.34，留住纹理。系统材质及 Dock 背衬先不动。 |
| 选中几何 | 摘录 62 / 54 / 4pt、宽 ≤500pt、五项侧距 15pt、`LiquidLensView`；填充 alpha 未验证 | 几何及现有填充透明度保持；从跨按钮匹配改为同一内框中单个可限位指示器。 |
| 弹簧 | 摘录 Tab `spring(duration: 0.40)`；Tab 阻尼、刚度、质量未验证，另一转场的 bounce 0.12 不当成 Tab 官方参数 | response 0.32 / 阻尼 0.82 → 初值 0.40 / 0.88，iOS 16+ 同一公开 SwiftUI 弹簧，实测约 0.40s 内稳定。`response` 不等同于官方 duration。图标按压保持。 |

## 3. 实施顺序及改动文件

1. **先复现、锁定实际档位。** `Tests/GlassTabBarBehaviorTests.swift` 增加 @2x/@3x 横向真实栏尺寸、纯黑/纯白、条纹、五项跳转和减弱动态用例。`App/DebugSeed/DebugRouteHostView.swift` 在 DEBUG 离线宿主提供纯底、等速网格、空栏及首末项切换夹具，诊断记录面板不得进入采样区。记录 iOS/编译器/`GlassSurfacePolicy.resolve`/采样是否成功、降级原因和频率，不记页面内容。先留 515c2e8 A/B，不能把未见原图或未复现的溢出写成弹簧已确诊。
2. **先修胶囊。** `App/RootTabView.swift` 的 `CapsuleTabBar` 保留 `HStack`、Button、选中绑定、重选、触觉、图标动画、无障碍和原有外围布局。移除按钮内跨视图匹配；在按钮层背景、玻璃材质前放唯一 `allowsHitTesting(false)` 指示器。取各按钮实际 bounds 锚点并转换到同一局部坐标，内框是外胶囊 inset 4pt，不再二次扣内距。以可动画标量插值中心和宽度，**每个呈现帧**先约束宽高，再把中心限制在内框可容纳范围，最后仅对指示器做内胶囊遮罩；不裁外影、文字或触控区。首末项静止时弧心贴合，动态字体使用实测高度；尺寸/RTL 改变重定位、减少动态直接落位。`Core/DesignSystem/Tokens.swift` 只改 Tab 专属弹簧，不改通用动效。
3. **静态轮廓与动态采样解耦。** 在 `Core/DesignSystem/GlassOptics.swift` 复用 `sample` 的距离与法线，独立边光衰减距离，不让折射带宽改变反射亮度。同步替换 `skipMiddle` 写死的 4/5px 跳行范围，避免 @3x 直边缺行。`Core/DesignSystem/GlassSurfaceView.swift`、`GlassSurfaceRepresentable.swift`、`AppGlassSurface.swift` 提炼同一份透明边光绘制与缓存，兼容档及原生 `.glassEffect` 后各合成一次非交互边光；原生只加透明光层，不加第二套材质、采样器或整栏裁切。按尺寸/scale/主题/对比度缓存，取消过期任务。保持实底、Legacy A/B、顶部 `AppChromeBarSurfaceModifier` 不变；阴影新值限底栏。检查原生双边与交互变形时的对齐。
4. **滚动只在可靠来源上做真实位移。** `GlassOptics.swift` 复用 `GlassFrameRenderer.calibrate/maps/render`，按新峰值校验两轴可编码范围、方向和实际偏移，防止 3.5pt 超出原 `abs(units) ≥6` 所保证的范围；不通过则禁用纹理而非截断。复用 `Core/DesignSystem/GlassBackdropSource.swift` 的 `region/scrollViews/capture`（现有 1×、外扩 10pt、上限 1024px），核实模糊与位移余量，拒绝错误来源、弹层、敏感输入、特殊渲染层及旧页面。`GlassSurfaceView` 延续滚动事件唤醒、单任务、失效作废；静止纯色没有纹理，禁止循环摆光假装折射。`Tests/RootTabLayoutTests.swift` 覆盖真实容器与 DEBUG 宿主、切页/弹层不残帧。`App/RootTabLayout.swift` 现有桥接和 `Core/DesignSystem/AppScrollEdgeEffect.swift` 只回归，不计划改变布局或全局背衬。
5. **生产准入单独提交。** 在 `GlassSurfaceRepresentable.swift` 分开 DEBUG 强制开关与 Release 策略。先以 DEBUG/内部构建在真机通过来源隔离、位移、功耗和帧预算，再将通过的兼容档默认启用滚动采样，保留独立停用开关及静态增强回退。原生走系统动态并独立验收；达不到流动阈值不得以兼容测试代替。无真机证据只交付已验证部分，标明动态未准入，不宣称目标全部完成。新改代码附面向新手的中文注释，解释单位、坐标、图层和降级条件。

## 4. 真机验收门槛（拟定，不是实测结果）

**肉眼是真正的通过条件，像素阈值是附加条件。** OLED 真机关闭自动亮度、原彩和夜览，亮度 20% 与 50%，正常手持约 35cm，静止 3s。纯 `#000000` / `#FFFFFF` 夹具去掉文字、列表、选中块和背衬干扰，再复测正常五项栏。两名观察者各自在 2s 内无需放大能指出顶底、两端和四段圆弧，辨出边光强弱而非一圈硬线；任一主题或亮度看不清均不通过。真机截图、录屏要能关联同一设备的视觉记录，截图本身不能证明低亮度 OLED 观感。

同机同档无损截图转 sRGB 8 位，用 `Y′=0.2126R′+0.7152G′+0.0722B′`（0–255 码值，非 WCAG 相对亮度）。沿外轮廓每 1pt 取法线，取内侧 0–1.25pt 的最大有向差；分别对纯底和同帧关闭边光图做比较。下表要求八区各自达标，不用全周均值掩盖局部缺口。

| 条件 | 纯黑 OLED | 浅色纯白 |
|---|---|---|
| 相对纯底的轮廓 | `Y′边−Y′底` 中位 ≥45，P10 ≥28 | `Y′底−Y′边` 中位 ≥28，P10 ≥18 |
| 相对关闭边光的贡献 | 亮边增量 ≥20 覆盖 ≥95% | 暗边增量 ≥12 覆盖 ≥95% |
| 连续性及方向光 | 两主题均不得连续缺失 >2pt；主光区与弱光区中位差 ≥12 码值 | 同左，暗线内侧能辨出高光过渡，不能只靠投影 |
| 中心及可读性 | 两主题空栏中心距边 ≥12pt，开关边光差 ≤2；与旧版同档中心差 ≤5；选中字对比度 ≥4.5:1 | 同左，另回归 `darkTinted`，不以加深整块背景达标 |

- **滚动**：两主题在相同滚动位置的离线网格与真实列表录屏对照。兼容档同模糊同洗色，仅切 `-G1NoDisplacement`，距边 4–6pt 的横竖特征法线位移中位 ≥2pt，中心 ≤0.5pt；原生用无透镜的同位置参考网格，边带 ≥1pt、中心 ≤0.5pt，分开报告。正反向连续滚动各 10s 可辨弯折随内容移动，无反向跳帧、重影、停后闪回或跨页残留。纯色不要求凭空出现折射。仅静态边光通过不算动态通过。
- **选中胶囊**：320/375/390/430pt、最大宽 500pt、@2x/@3x、RTL、常规与辅助字号。逐帧测试首末互跳、快速连点、中断、重选、旋转；内框外选中填充有效像素为 0（仅允许边界 1 物理 px 抗锯齿），静止首末距外缘 4pt ±1px，常规 54/62/65pt、触控 ≥44pt，放大字体不截字或压住页尾。关闭动画无中间帧。
- **真机矩阵**：优先反馈机复现，记录型号、实际 iOS 小版本、屏幕倍率、SDK/编译器、构建和实际档位；至少测 iOS 26+ 原生及 iOS 16–18 真机兼容档。低电量、热状态 serious/critical、来源/标定失败、预算耗尽、减少动态 → 兼容静态材质+增强边光；原生减少动态关闭交互，不承诺控制系统内部动画。减少透明度/禁用模糊/高 tint → 实底，不要求折射。反馈机实际降级档目前**未验证**。
- **模拟器仅辅助**：计划 iOS 18.5（兼容）与 iOS 26.0（原生，编译器 ≥6.2），非已运行版本；历史 CI 运行时小版本未验证。实施时用 `xcrun simctl list runtimes` 和实际启动设备信息核对，每张截图标注实际 iOS 版本、机型、倍率、渲染档及强制开关，缺少指定 runtime 明记替代版本或未测。不用模拟器截图代替 OLED、能耗和生产准入。

## 5. 预算、验证与风险

- **预算**：保留 `GlassFrameBudget` 的 30Hz 上限，主线程捕获+提交 P95 ≤2ms、后台 CI P95 ≤8ms；任一连续 3 帧超预算降 15Hz，再连续 3 帧停采。静止、隐藏、后台持续采样 0Hz；仅一个在途任务和最新待处理请求，旧纹理从捕获起 ≤100ms；静态边光 ≤1,048,576px、单边 ≤4096px，不逐帧生成。仅约束自绘路径，不把系统原生刷新率算作自绘采样率。
- **执行验证**：macOS 用 `xcodegen generate` 后以 `EnglishLearning` scheme、实际 simulator UDID 跑 `GlassTabBarBehaviorTests`、`RootTabLayoutTests` 再跑完整 `EnglishLearningTests`，做 Debug / Release 构建及 `git diff --check`。更新原测试写死的 8pt、4pt、峰值 <3.1 断言为新曲线独立预期，保留零位移、连续性、三主题对比和预算回退；加完整合成截图测试而非只查 alpha。回归 `home`、`lessons`、`chat-list`、`chat-detail`、`study-flashcard`、键盘/VoiceOver/隐藏栏。用 Release 等效签名构建、Instruments 的 `GlassFrame` signpost、Core Animation、Energy Log 做同机同内容基线与候选各 3×60s 滚动和 60s 静止；要求无持续高能耗、无热升级，掉帧率相对基线增加 ≤1 个百分点，记录失败/停采帧避免幸存样本偏差。
- **风险与回退**：原生双轮廓或动态错位 → 单独降低/关闭原生附加边光并重新验收；浅底白光消失 → 先校正外暗内亮覆盖，不放大整栏 tint；端点越界 → 先验证坐标和逐帧限位，不靠裁整栏掩盖；背景捕获为空、误采、性能超标 → 立即撤纹理保留静态档，禁止扩大到整窗。几何、静态边光、动态参数、生产开关分提交可独立回退。未核实的 Telegram 数值、真机视觉及能耗均保持“未验证”，不把建议值或历史 CI 当作验收结论。


## 6. 实施记录（以上为获批计划原文）

- 实施基线 `515c2e8`。指定持久目录 `~/.config/playwright-mcp-profile` 不存在，未启动其他 profile、无头浏览器或 WebSearch；Telegram 数值未一手核验。以下均为本项目试调，不引用或移植官方实现。
- 第 3 节第 5 步以用户本次明确指令为准：独立提交开启 Release 兼容档，供装 IPA 真机验收，不代表已通过设备准入。此分支不触发 IPA CI。
- 复现：按基线公式在纯底对顶/底/左/右法线计算 0–1.25pt 峰值（仅透明层合成，不是截图）。@2x 黑底 105/60/94/60、@3x 108/61/96/61；白底两倍率均 0/51/0/51，即迎光侧无暗线。原机档位、左溢原因未复现，不能归因于某个弹簧。完整 A/B 请用 `515c2e8` 与候选同机同档，不以 `-G1Legacy` 代替该提交。
- DEBUG 离线已登录宿主加 `-G1Fixture`：跟随浅色/深色显示白/黑，默认五项栏，顶部可切首末。加 `-G1Empty` 清空文字和选中块，`-G1Grid` 开启正反各 10s 的网格，`-G1Reference` 保留占位但无透镜。控制台记录系统、编译器区间、倍率、档位与开关，不记录页面内容。纯底观察应在稳定 3s 后进行。


## 7. 本分支进度与验收边界（2026-12-26）

- 分支基线：`515c2e8`。实现提交：`385a949`（离线夹具/归档）、`14e7cae`（单指示器逐帧限位）、`65038a6`（边光/透镜）、`5765edb`（采样门控与来源回归）、`5b412da`（单独打开 Release 采样）。本节归档待单独提交。
- Release 兼容档当前默认采样；启动参数 `-G1NoSampling` 立即保持实时材质并清掉旧纹理，静态边光继续显示。DEBUG 默认不采样，`-G1Sample` 单独强制 A/B；`-G1NoDisplacement` 只关位移、保留相同模糊/洗色。原生档只绘透明边光、从不接入兼容采样器；`-G1NoNativeRim` 可单独关闭附加光层。
- 新增离线 `-G1Fixture`：`-G1Empty`、`-G1Reference`、`-G1Grid` 分别对照纯底空栏、无透镜栏、实际 UIScrollView 网格；默认五项栏可切首末。诊断只写控制台。未在真实宿主中证明所有来源类型与跨页残帧已通过。
- XCTest 已添加按 2x/3x 和深浅纯底合成轮廓、八区亮度/覆盖/连续性/方向光、中心差、@2x/@3x 横栏尺寸、快速/越界插值、减少动态、来源拒绝、预算与选档用例。**截至本次归档这些测试尚未在 macOS CI 运行**；本 Linux 工作区无 `xcodebuild`、`xcrun`。CI 结论、实际计数与失败修复记录必须在运行完成后更新，不能先报通过。
- 本分支没有真实 iPhone/iPad、OLED、Instruments 或热/电量矩阵。边带 >=2pt 位移、低亮度肉眼、100ms/帧预算、60s 能耗、原生透明光层对齐、原机选中边界和全主题对比都保持**待真机验收**。Release 开启是用户明确指定的交付开关，不是设备准入证据，不把模拟器/离屏截图写成真机结论。
- 尚未声称满足计划第 4/5 节全体验收。CI 负责编译、XCTest 和已有自动化；需要用户装 IPA 的物理设备门槛应列入 PR/最终汇总，待实际机型记录后再结案。
