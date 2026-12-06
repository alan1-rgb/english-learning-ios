import SwiftUI

/// 集中存放视觉数值，页面通过语义名称取值，避免以后改主题时逐页寻找数字。
/// 来源：english-learning/frontend/src/clients/mobile/styles/mobile.css（2026-12-05）。
/// 颜色与 Web 共用语义；CSS 像素按 iOS 逻辑点映射，字号再交给 Dynamic Type 缩放。
/// 提供的 frontend/src/styles/ 路径不存在；未读取其他路径，也未修改 Web 源码。
enum Tokens {
    enum Colors {
        // 颜色的实际 light/dark 值放在 Resources/Assets.xcassets；Color 按系统外观自动选择。
        // Web 当前只定义浅色。以下深色值均为 iOS 初始化补充，不代表已有 Web 深色规范。
        static let primary = Color("Primary")              // light #245C43 / dark #9AC8AB；CSS 第 5 行 --primary。
        static let background = Color("Background")        // light #F6F7F2 / dark #121A16；CSS 第 5 行 --bg。
        static let card = Color("Card")                    // light #FFFFFF / dark #1C2821；CSS 第 5 行 --surface。
        static let textPrimary = Color("TextPrimary")      // light #202E29 / dark #EDF3EE；CSS 第 5 行 --text。
        static let textSecondary = Color("TextSecondary")  // light #637067 / dark #B4C2B7；CSS 第 5 行 --muted。
        // Web 未定义第三级文字色；这里补充柔和灰绿，用于次要提示，不用透明度叠加背景。
        static let textTertiary = Color("TextTertiary")      // light #68736A / dark #94A598；iOS 补充。
        static let onPrimary = Color("OnPrimary")          // light #FFFFFF / dark #12271B；浅色来自 CSS 第 16 行。
    }

    enum Radius {
        // 卡片按本任务统一为 16；Web .mobile-card 当前为 18，明确保留这个有意的差异。
        static let card: CGFloat = 16
        static let button: CGFloat = 12 // 与 CSS 第 16 行按钮一致。
        static let bubble: CGFloat = 18 // 本任务指定，预留给后续对话气泡。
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
        // 数值来源分别是 CSS 的 tag、small、label、body、h3、h2、h1（第 5–43 行）。
        static let captionSize: CGFloat = 12
        static let footnoteSize: CGFloat = 13
        static let labelSize: CGFloat = 14
        static let bodySize: CGFloat = 16
        static let subheadingSize: CGFloat = 17
        static let headingSize: CGFloat = 20
        static let titleSize: CGFloat = 28

        // 使用处通过 designFont(_:relativeTo:weight:) 把基准字号关联到系统文字样式。
        // 这样既保持 Web 的基准尺寸，也能响应用户在系统设置中调整的文字大小。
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
        // 图形结构参考 tab-bar-18-133.png、tab-bar-133-295.png 的悬浮胶囊与滑动选中态。
        // 原稿只有图标；此处为五个中文入口增加文字，以下为适配 iPhone 的初始尺寸。
        static let iconSize: CGFloat = 20
        static let minimumItemHeight: CGFloat = 56
        static let minimumTouchSize: CGFloat = 44
    }
}
