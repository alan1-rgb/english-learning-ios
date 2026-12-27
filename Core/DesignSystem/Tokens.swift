import SwiftUI
import UIKit

/// 集中存放视觉数值，页面通过语义名称取值，避免以后改主题时逐页寻找数字。
/// Speaker 颜色与新排版层级的唯一来源：/data/workspace/figma-read2/speaker-values-20261208.md。
/// 该文件记录的是 2026-12-07 的画布实测；没有读到的参数保留旧值，不按外观猜测。
/// 既有字号接口继续供页面使用；本阶段只补齐设计令牌，不迁移业务页面的排版调用。
enum Tokens {
    enum Colors {
        // 这里直接保存实测的浅色/深色配对，避免为换主题而修改 Asset Catalog 或业务页面。
        // 既有变量名不变；card 对应灰色 Surface，surfaceBlue 对应蓝色 Surface。
        static let primary = adaptive(light: 0x007AFF, dark: 0x007AFF)
        static let background = adaptive(light: 0xFFFFFF, dark: 0x131313)
        static let card = adaptive(light: 0xF8F8F8, dark: 0x262626)
        static let surfaceBlue = adaptive(light: 0xE6F2FF, dark: 0x00254D)
        static let textPrimary = adaptive(light: 0x131313, dark: 0xFFFFFF)
        static let textSecondary = adaptive(light: 0xD7D7D7, dark: 0x4C4C4C)
        static let onPrimary = adaptive(light: 0xFFFFFF, dark: 0xFFFFFF)
        // 播放器按钮底衬复用 Speaker 的深色 #131313，作为蓝底上的半透明叠层。
        // 两种外观都需要深底衬白图标，因此这里不会随 textPrimary 在深色模式下变白。
        static let playerControlsBackdrop = Color(uiColor: UIColor(textPrimary)
            .resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))).opacity(0.32)
        static let border = adaptive(light: 0xF2F2F2, dark: 0x393939)
        // 成功色按本次画布读数为 #38AD49，不能沿用旧调研中的 #3BAD49。
        static let success = adaptive(light: 0x38AD49, dark: 0x38AD49)
        static let error = adaptive(light: 0xD53F36, dark: 0xD53F36)

        // 实测没有第三级文字色，保留原 Asset 及数值，不将它冒充为 Speaker 的设计值。
        static let textTertiary = Color("TextTertiary") // light #68736A / dark #94A598；原有 iOS 补充。

        /// 用动态 UIColor 把两套实测值交给系统；切换外观时会重新选择，而非启动时固定一次。
        /// 输入是 0xRRGGBB：移位取出红、绿、蓝，再除以 255 转为 UIKit 所需的 0～1 范围。
        private static func adaptive(light: UInt32, dark: UInt32) -> Color {
            Color(uiColor: UIColor { traits in
                let hex = traits.userInterfaceStyle == .dark ? dark : light
                return UIColor(
                    red: CGFloat((hex >> 16) & 0xFF) / 255,
                    green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255,
                    alpha: 1
                )
            })
        }
    }

    enum Radius {
        // 卡片按本任务统一为 16；Web .mobile-card 当前为 18，明确保留这个有意的差异。
        static let card: CGFloat = 16
        static let button: CGFloat = 12 // 与 CSS 第 16 行按钮一致。
        static let bubble: CGFloat = 18 // 本任务指定，预留给后续对话气泡。

        // 方案 B（B1 令牌层增量）：以下为新增几何令牌，不改变上方既有圆角值，留 B2/B3 视图批次切换。
        /// 悬浮大卡（如学习主卡）、Undo Toast 与浮层容器圆角（24pt）。
        static let floating: CGFloat = 24
        /// 聊天页同发言者连续消息合并时的相邻辅角圆角（8pt）。
        static let bubbleAuxiliary: CGFloat = 8
        /// 单条消息气泡指向说话人的尾角圆角（6pt），与主气泡圆角 18pt 配套。
        static let bubbleTail: CGFloat = 6
        /// 全站统一使用的平滑连续曲率圆角样式（Squircle），比默认 `.circular` 过渡更自然。
        static let cornerStyle: RoundedCornerStyle = .continuous
    }

    enum Separator {
        /// 计算当前屏幕分辨率下的物理 1 像素线宽（单位：pt）。
        /// 例如：`@2x` 屏返回 `0.5pt`，`@3x` 屏返回 `1/3 ≈ 0.3333pt`；
        /// 若传入非法缩放值（`<= 0`），通过 `max(displayScale, 1.0)` 安全兜底为 `1.0pt`，避免除零或过粗。
        static func hairlineWidth(displayScale: CGFloat) -> CGFloat {
            1.0 / max(displayScale, 1.0)
        }
    }

    enum Spacing {
        // 4 来自 BottomNav.vue 的 padding；8/12/16/20/24 来自 mobile.css。
        // 32 是为未来大区块补充的阶梯，不声称 Web 已定义该全局令牌。
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 8
        static let sm: CGFloat = 12
        static let md: CGFloat = 16
        static let lg: CGFloat = 20
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    enum Typography {
        /// 一组实测排版参数；字号、整行高度及字距均以 iOS 逻辑点保存。
        /// lineHeight 是整行的目标高度，不是 SwiftUI lineSpacing 的额外行间距，不能直接互换。
        /// 字距照录画布的数值；此处只定义数据，尚未对现有页面施加行高或字距。
        struct Metrics {
            let size: CGFloat
            let lineHeight: CGFloat
            let letterSpacing: CGFloat
        }

        // 实测标题为 SF Pro Text；继续使用 designFont 内的系统字体（SF Pro），不加载替代字体。
        // 画布没有给出字重，因此 Metrics 不设置 weight，既有调用中的 .regular/.bold 等保持不变。
        // 以下名称逐项对应实测表的 14 个样式，不因字号相同而合并语义不同的层级。
        static let headlineLarge = Metrics(size: 40, lineHeight: 48, letterSpacing: -0.3)
        static let headlineMedium = Metrics(size: 32, lineHeight: 40, letterSpacing: -0.3)
        static let headlineSmall = Metrics(size: 24, lineHeight: 32, letterSpacing: -0.3)
        static let headlineExtraSmall = Metrics(size: 20, lineHeight: 24, letterSpacing: -0.3)

        static let titleLarge = Metrics(size: 24, lineHeight: 32, letterSpacing: -0.3)
        static let titleMedium = Metrics(size: 20, lineHeight: 24, letterSpacing: -0.3)
        static let titleSmall = Metrics(size: 18, lineHeight: 24, letterSpacing: -0.3)
        static let titleExtraSmall = Metrics(size: 16, lineHeight: 20, letterSpacing: -0.3)

        static let labelLarge = Metrics(size: 20, lineHeight: 24, letterSpacing: -0.4)
        static let labelMedium = Metrics(size: 16, lineHeight: 20, letterSpacing: -0.4)
        static let labelSmall = Metrics(size: 14, lineHeight: 20, letterSpacing: -0.4)

        static let bodyTextLarge = Metrics(size: 20, lineHeight: 24, letterSpacing: -0.3)
        static let bodyTextMedium = Metrics(size: 16, lineHeight: 20, letterSpacing: -0.3)
        static let bodyTextSmall = Metrics(size: 14, lineHeight: 20, letterSpacing: -0.3)

        // 兼容旧页面：实测表没有定义以下旧接口与新样式的完整映射，本阶段保留名称和数值。
        // 这些旧值来自原 mobile.css，不属于上面的 Speaker 实测层级；后续页面迁移再明确选择样式。
        static let captionSize: CGFloat = 12
        static let footnoteSize: CGFloat = 13
        static let labelSize: CGFloat = 14
        static let bodySize: CGFloat = 16
        static let subheadingSize: CGFloat = 17
        static let headingSize: CGFloat = 20
        static let titleSize: CGFloat = 28

        // 使用处仍通过 designFont(_:relativeTo:weight:) 关联系统文字样式，保留 Dynamic Type 缩放。
    }

    enum Motion {
        // MARK: - 方案 B 弹簧体系（精确对齐合并版第 3.1 / 3.2 / C5 / 6.2 节，全部兼容 iOS 16.0+ 公开 API）

        /// 通用稳重弹簧：适用于开关、建议展开时的主动定位与常规状态过渡。
        static let standardSpec = SpringSpec(response: 0.35, dampingFraction: 0.85)
        static let standard = standardSpec.animation

        // 旧接口仍可单独读取响应和阻尼，但数值只在 standardSpec 里填写一次，避免新旧入口不一致。
        static let springResponse = standardSpec.response
        static let springDampingFraction = standardSpec.dampingFraction

        /// 临界阻尼零过冲弹簧（0.28 / 1.0）：适用于按钮按压、分段切换、筛选切态与状态保存即时反馈。
        static let snappySpec = SpringSpec(response: 0.28, dampingFraction: 1.0)
        static let snappy = snappySpec.animation

        /// 手势松手续滑弹簧（0.30 / 0.85，`.interactiveSpring`）：继承松手惯性，适用于闪卡回弹、浮层滑走复位。
        static let interactiveSpec = SpringSpec(response: 0.30, dampingFraction: 0.85, isInteractive: true)
        static let interactive = interactiveSpec.animation

        /// 80ms 极快跟手追踪弹簧（0.08 / 0.85，`.interactiveSpring`）：消除手指微抖，适用于卡片拖拽与录音左滑/上滑跟手。
        static let trackingSpec = SpringSpec(response: 0.08, dampingFraction: 0.85, isInteractive: true)
        static let tracking = trackingSpec.animation

        // 两个角色只共用一份不可变的物理参数，不共享选中项、展开状态或布局尺寸。
        // 页面仍按用途选用各自的动画，以后只改其中一种手感时，不必让另一个角色跟着变。
        private static let selectionAndExpansionSpec = SpringSpec(response: 0.40, dampingFraction: 0.88)

        /// 仅驱动底栏指示器。response 不是动画结束计时器，快速改选时仍要逐帧限制指示器边界。
        static let tabSelectionSpec = selectionAndExpansionSpec
        static let tabSelection = tabSelectionSpec.animation

        /// 卡片展开与回位、撤销 Toast 进出。保留原来 duration 0.40、bounce 0.12 换算后的手感。
        static let cardExpandSpec = selectionAndExpansionSpec
        static let cardExpand = cardExpandSpec.animation

        /// 高刚度大阻尼形变弹簧（0.38 / 0.86，近似原规范 `0.42s, damping: 104.0`）：
        /// 用于聊天录音脉冲圆、锁头落锁弹跳与锁定态控制栏形变。
        static let contextMorphSpec = SpringSpec(response: 0.38, dampingFraction: 0.86)
        static let contextMorph = contextMorphSpec.animation

        // MARK: - 非弹簧时序曲线与既有保留令牌（对齐合并版第 3.2 节）

        /// 标准 `.slide` 贝塞尔曲线（前快后极缓停靠 `y2 = 0.99`），用于面板滑入与抽屉滑出。
        static let slideSpec = TimingCurveSpec(c0x: 0.33, c0y: 0.52, c1x: 0.25, c1y: 0.99, duration: 0.30)
        static let slide = slideSpec.animation

        /// 极速显隐梯度（0.05s 浮层初显 / 0.10s 跨层交接 / 0.12s Undo 倒计时数字淡入）。
        static let fastFadeDuration: Double = 0.05
        static let fastFade = Animation.easeInOut(duration: fastFadeDuration)

        static let portalSwapDuration: Double = 0.10
        static let portalSwap = Animation.easeInOut(duration: portalSwapDuration)

        static let undoDigitDuration: Double = 0.12
        static let undoDigit = Animation.easeInOut(duration: undoDigitDuration)

        /// 微反馈进快退慢高亮（0.16s 进入 / 0.20s 退出）。
        static let highlightInDuration: Double = 0.16
        static let highlightIn = Animation.easeInOut(duration: highlightInDuration)

        static let highlightOutDuration: Double = 0.20
        static let highlightOut = Animation.easeInOut(duration: highlightOutDuration)

        /// Tab 图标微压回弹实测参数（合并版 3.2 节）：`1.0 → 0.87 (0.10s) → 1.0 (0.14s)`，总时长 `0.24s`。
        static let tabIconPressDownDuration: Double = 0.10
        static let tabIconPressUpDuration: Double = 0.14
        static let tabIconPressedScale: CGFloat = 0.87

        /// 既有页面转场基数：`AppProgressViewStyle` 使用 `pageTransitionDuration * 4` 作为加载圈旋转周期。
        static let pageTransitionDuration: Double = 0.25
        static let pageTransition = Animation.easeInOut(duration: pageTransitionDuration)

        /// 闪卡 3D 翻面基础节奏（既有保留，300ms easeOut）。
        static let flashcardDuration: Double = 0.30
        static let flashcard = Animation.easeOut(duration: flashcardDuration)

        /// 录音麦克风呼吸光晕周期（2.0s easeInOut，合并版 4.4 节明确保留；光晕不代表识别进度）。
        static let recordingPulseDuration: Double = 2.0
        static let recordingPulse = Animation.easeInOut(duration: recordingPulseDuration)
    }

    enum Flashcard {
        /// 非沉浸正面相对居中位置最多上移的距离，实际值由可用空白决定。
        static let frontLift: CGFloat = 24
        // flashcard-3d 的卡面为 300×400、圆角 16；iPhone 以可用宽度等比放大。
        static let aspectRatio: CGFloat = 300.0 / 400.0
        static let flipAngle: Double = 180
        // Figma 未规定三维轴与透视；绕 Y 轴和 0.45 透视是 iOS 的交互适配值。
        static let perspective: CGFloat = 0.45
        // swipe-cards 首张滑出中心位移约 (-400.1032, 68.1796)，参考屏宽 390。
        // 按屏宽归一化，适配不同 iPhone；退出倾角来自节点 13:644。
        static let exitXRatio: CGFloat = -400.1032 / 390
        static let exitYRatio: CGFloat = 68.1796 / 390
        static let exitAngle: Double = -19.4845
        static let rearAngle: Double = 7
    }

    /// 设置、课程目录和同构的入口行共用；不改闪卡、聊天气泡或全屏表单尺寸。
    enum CompactList {
        static let pageGutter: CGFloat = 12
        static let rowPadding: CGFloat = 12
        static let minimumRowHeight: CGFloat = 52
        static let iconSize: CGFloat = 29
        static let iconRadius: CGFloat = 8
        static let iconSpacing: CGFloat = 8
        static let groupSpacing: CGFloat = 12
        static let headerSpacing: CGFloat = 8
        static let cardRadius: CGFloat = 14
        // 分隔线从文字的首字符开始；图标或边距调整后，分隔线会一起移动。
        static let textInset = rowPadding + iconSize + iconSpacing
    }

    enum TabBar {
        // 保留五等分按钮的触摸范围，选中底色只包住实际图文，不参与分配按钮宽度。
        static let selectionHorizontalPadding: CGFloat = 8
        static let selectionVerticalPadding: CGFloat = 3
        static let selectionClearance: CGFloat = 5
        static let lightSelection = ThemeColorSpec(hex: 0x243B53, alpha: 0.10)
        static let darkSelection = ThemeColorSpec(hex: 0xFFFFFF, alpha: 0.22)
        static let iconSize: CGFloat = 21
        static let itemSpacing: CGFloat = 2
        static let minimumItemHeight: CGFloat = 54
        static let innerPadding: CGFloat = 4
        static let capsuleHeight: CGFloat = minimumItemHeight + innerPadding * 2 // 62pt
        static let topSpacing: CGFloat = 3
        // 底距是留白，不是下移量。它计入页面需要避开的高度，字号变大时由根布局实测实际高度。
        static let bottomSpacing: CGFloat = 4
        static let totalDockHeight: CGFloat = capsuleHeight + topSpacing + bottomSpacing // 69pt

        /// 从安全区上沿向屏幕底部计算胶囊可下移的距离。系统只提供安全区高度，不提供白条的实际边框。
        /// 竖屏底部预留 18pt 保护 Home 指示条，最多借用安全区上方的 16pt，避免额外 inset 把底栏拉得过低。
        /// 标准 34pt 安全区下，留白由 8pt 减到 4pt，胶囊就从下移 8pt 变为下移 12pt；空间不足时不下移。
        static func capsuleDrop(safeBottom: CGFloat) -> CGFloat {
            let homeIndicatorReserve: CGFloat = 18
            let maximumDepth: CGFloat = 16
            let availableDepth = min(maximumDepth, safeBottom - homeIndicatorReserve)
            return max(0, availableDepth - bottomSpacing)
        }
        static let minimumTouchSize: CGFloat = 44
        /// 悬浮胶囊最大宽度上限（对齐规范 2.3 节 `min(500.0, availableWidth)`），避免在宽容器中过度拉长。
        static let maxWidth: CGFloat = 500
        /// 超过 4 个入口（如全站 5 个主 Tab）时的紧凑水平外边距（15pt）。
        static let compactHorizontalMargin: CGFloat = 15
        /// 4 个及以下入口时的舒展水平外边距（24pt）。
        static let regularHorizontalMargin: CGFloat = 24

        /// 按 Tab 数量返回自适应水平外边距：超过 4 项收窄至 15pt，否则保持 24pt。
        static func horizontalMargin(itemCount: Int) -> CGFloat {
            itemCount > 4 ? compactHorizontalMargin : regularHorizontalMargin
        }
    }
}
