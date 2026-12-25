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
        // 本任务指定的通用弹簧：response 决定响应速度，dampingFraction 控制回弹程度。
        static let springResponse: Double = 0.35
        static let springDampingFraction: Double = 0.85
        static let standard = Animation.spring(
            response: springResponse,
            dampingFraction: springDampingFraction
        )

        // 本任务指定的页面转场；先保留令牌，占位页不添加业务转场。
        static let pageTransitionDuration: Double = 0.25
        static let pageTransition = Animation.easeInOut(duration: pageTransitionDuration)

        // 来源：figma-cache/anim-refs/interactive-tab-bar.json。
        // 节点 133:295 → 133:257 → 133:294，以及 18:133 下的实例交互：
        // SMART_ANIMATE / EASE_OUT / duration 0.30000001192092896 秒（旧字段 300ms）。
        // SwiftUI 用 matchedGeometryEffect 对应形状移动，并按设计精度归一为 0.30 秒。
        // Tab 专用动画独立于标准 spring，不能拿通用弹簧替换参考节点里的 ease-out。
        static let tabSelectionDuration: Double = 0.30
        static let tabSelection = Animation.easeOut(duration: tabSelectionDuration)

        // flashcard-3d.json 1:88 ↔ 1:89、swipe-flipping-cards.json 21:936 → 21:937：
        // 两者都是 SMART_ANIMATE / EASE_OUT / 300ms，独立于通用 spring 和页面转场。
        static let flashcardDuration: Double = 0.30
        static let flashcard = Animation.easeOut(duration: flashcardDuration)

        // voice-recorder-anim.json 的呼吸光晕使用 EASE_IN_AND_OUT / 2 秒。
        // 音量波形跟随真实采样，用现有标准弹簧平滑；光晕不代表声音大小或识别进度。
        static let recordingPulseDuration: Double = 2.0
        static let recordingPulse = Animation.easeInOut(duration: recordingPulseDuration)
    }

    enum Flashcard {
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

    enum TabBar {
        // 方案 B 批次 B2 单一真值（对齐合并版设计规范 2.3 节 13.x 悬浮液态玻璃胶囊比例）：
        // - 单项最小高度 54pt + 四边内距各 4pt = 胶囊本体高度 62pt；
        // - 配合外部顶距 3pt、底距 0pt（紧贴 Home 指示条安全区上沿），总占高精确守住 65pt，
        //   与首页首条课程行、大屏/小屏闪卡（additionalSafeAreaInsets.bottom = 65）及配对 8 行回归基线零误差对齐；
        // - 图标 21pt + 2pt 间距 + 12pt 中文标签在 54pt 项内视觉居中，且使用 minHeight 允许 Dynamic Type 大字号自然撑高。
        static let iconSize: CGFloat = 21
        static let itemSpacing: CGFloat = 2
        static let minimumItemHeight: CGFloat = 54
        static let innerPadding: CGFloat = 4
        static let capsuleHeight: CGFloat = minimumItemHeight + innerPadding * 2 // 62pt
        static let topSpacing: CGFloat = 3
        static let bottomSpacing: CGFloat = 0
        static let totalDockHeight: CGFloat = capsuleHeight + topSpacing + bottomSpacing // 65pt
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
