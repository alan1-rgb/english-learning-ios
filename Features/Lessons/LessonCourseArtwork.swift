import SwiftUI

/// 课程封面的主题样式枚举：按课程 ID 确定性映射到三套原型海岸插画变体。
/// - 为什么要做确定性映射？
///   同一门课程会同时出现在「继续学习卡」「课程卡片」「课程目录横幅」三处，
///   使用固定算法按 courseId 计算主题后，三处画面始终保持一致，不会因为分页加载顺序或重启 App 而闪烁变样。
enum LessonCourseArtworkStyle: Int, CaseIterable, Equatable {
    /// 海岸灯塔主题：对应原型 `scene(0)`（透明天空叠加浅蓝底 + 灯塔与海湾）。
    case coast = 0
    /// 晨光山峦主题：对应原型 `scene(1)`（更大太阳、隐藏灯塔，突出远山与帆船）。
    case hills = 1
    /// 旅途航线主题：对应原型 `scene(2)`（浅蓝天空 + 更大太阳 + 海岸灯塔）。
    case voyage = 2

    /// 供 `HomeScene(type:)` 直接消费的场景编号（0 / 1 / 2），复用 P1 已落地的 Speaker 动态蓝白灰插画。
    var sceneType: Int { rawValue }

    /// 使用 FNV-1a 64 位确定性哈希把任意课程 ID 稳定映射到三个主题之一。
    /// 注意：不要使用 Swift 标准库的 `String.hashValue`，因为 Swift 每次启动进程都会为 `hashValue`
    /// 加入随机种子，会导致同一门课程在重启 App 后封面变化，也会让单元测试结果不稳定。
    static func style(for courseId: String) -> LessonCourseArtworkStyle {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in courseId.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        let all = Self.allCases
        let index = Int(hash % UInt64(all.count))
        return all[index]
    }
}

/// 课程与目录共用的视觉封面组件（零网络依赖、纯 Speaker 动态蓝白灰配色）。
/// - `.thumbnail`：用于「继续学习」卡与「全部课程」卡左侧，对齐原型 `.thumb`（常规 77×75，大字号 58×75，圆角 12pt）。
/// - `.banner`：用于「课程目录」页顶部横幅，对齐原型 `height: 155px` 横向满宽圆角封面（圆角 16pt）。
struct LessonCourseArtwork: View {
    enum Kind {
        case thumbnail
        case banner
    }

    let style: LessonCourseArtworkStyle
    let kind: Kind

    /// 读取系统动态字号，大字号下将缩略图宽度从 77pt 收缩到 58pt（对齐原型 `.phone.large .lessonCard .thumb`），
    /// 把更多横向空间留给课程标题和完成统计，避免文字被挤成极窄的多行。
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// 按课程 ID 初始化，自动算出稳定的封面样式。
    init(courseId: String, kind: Kind) {
        self.style = LessonCourseArtworkStyle.style(for: courseId)
        self.kind = kind
    }

    /// 按显式主题样式初始化，便于预览或复用已计算好的样式。
    init(style: LessonCourseArtworkStyle, kind: Kind) {
        self.style = style
        self.kind = kind
    }

    /// 是否处于大字号/辅助大字号区间（与 HomeCards 的判断阈值保持一致）。
    private var isLargeText: Bool { dynamicTypeSize >= .xxLarge }

    var body: some View {
        switch kind {
        case .thumbnail:
            // 复用 HomeScene 的纯 Speaker 动态配色插画；外层使用 surfaceBlue 衬底，
            // 确保 `sceneType == 0` 的透明天空在浅色/深色模式下都有柔和的蓝面底色。
            HomeScene(type: style.sceneType)
                .frame(width: isLargeText ? 58 : 77, height: 75)
                .background(Tokens.Colors.surfaceBlue)
                .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.button, style: .continuous))
                .allowsHitTesting(false)
                .accessibilityHidden(true)

        case .banner:
            // 课程目录顶部封面横幅：固定高度 155pt，宽度撑满内容区，圆角使用 Speaker 标准卡片圆角 16pt。
            HomeScene(type: style.sceneType)
                .frame(maxWidth: .infinity)
                .frame(height: 155)
                .background(Tokens.Colors.surfaceBlue)
                .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
