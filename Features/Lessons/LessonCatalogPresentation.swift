import Foundation
import SwiftUI

/// 目录接口只有 title，没有 translation。仅拆出标题本来就包含的双语行，绝不生成译文。
struct LessonCatalogTitle {
    let title: String
    let translation: String?

    init(_ rawTitle: String) {
        // 只认显式分隔的“英文标题 / 中文标题”等形式；无法确认结构时保留完整原文。
        for separator in ["\n", " / ", " | ", " — "] {
            let parts = rawTitle.components(separatedBy: separator)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if parts.count == 2, !parts[0].isEmpty,
               parts[0].range(of: "[A-Za-z]", options: .regularExpression) != nil,
               parts[0].range(of: "\\p{Han}", options: .regularExpression) == nil,
               parts[1].range(of: "\\p{Han}", options: .regularExpression) != nil {
                title = parts[0]
                translation = parts[1]
                return
            }
        }
        title = rawTitle
        translation = nil
    }
}

/// 课程卡片副文案的纯格式化工具：把文本组装逻辑从 SwiftUI 视图里拆出来，便于单元测试直接校验。
enum LessonCatalogCourseSubtitle {
    /// 返回服务端真实的课时与已完成数统计，例如「共 3 课 · 已完成 1 课」。
    static func statsText(for course: LessonCourse) -> String {
        "共 \(course.lessonCount) 课 · 已完成 \(course.completedCount) 课"
    }

    /// 过滤纯空白简介：只有服务端返回了有意义的课程简介时才展示，避免多出一行空白占位。
    static func trimmedDescription(for course: LessonCourse) -> String? {
        let trimmed = course.description.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// 「我的课程」页顶部「继续学习」卡片的纯展示模型。
/// - 设计目的：
///   1. 无本机历史时返回 `nil`，不在界面上凭空编造一门课程；
///   2. 有本机历史但服务端详情尚未返回（或网络失败）时，也能立即显示真实标题并允许一键进入阅读；
///   3. 绝不伪造百分比：只有服务端详情算出的真实 `loadedPercent` 或已明确完成的快照才显示进度条。
struct LessonResumeSummary: Equatable {
    let lessonId: String
    let courseId: String
    let lessonTitle: String
    /// 传入 `LessonView(courseTitle:)` 的参数；未知课程名时传 `"课程"`，让阅读页自动分页补查真实名称。
    let navigationCourseTitle: String
    /// 卡片顶部的小字上下文（如「海岸故事 · 第 2 课」或「继续学习」）。
    let contextLabel: String
    /// 0...100 的真实进度百分比；未知时为 `nil`，视图不绘制虚假进度条。
    let percent: Int?
    /// 当 `percent == nil` 时补充显示的真实状态提示（如「学习中」「最近打开」）。
    let statusText: String?
    /// 与课程卡、目录横幅保持同源的主题封面样式。
    let artworkStyle: LessonCourseArtworkStyle

    init?(
        history: [LessonHistoryEntry],
        courses: [LessonCourse],
        loadedDetail: LessonDetail? = nil,
        loadedCourseTitle: String? = nil,
        loadedLessonNumber: Int? = nil,
        loadedPercent: Int? = nil
    ) {
        // 本机没有任何打开记录时不显示继续学习卡。
        guard let recent = history.first else { return nil }

        // 只有当已加载的服务端详情与当前最新历史是同一篇课文时，才能采信它的标题、课次与百分比，
        // 避免快速切换课文后把上一篇课文的进度串到新课文卡片上。
        let matchesLoaded = loadedDetail?.id == recent.id
        let resolvedCourseId = matchesLoaded ? (loadedDetail?.courseId ?? recent.courseId) : recent.courseId
        let resolvedTitle = matchesLoaded ? (loadedDetail?.title ?? recent.title) : recent.title

        // 课程名优先取服务端详情解析出的名称，其次从已加载的课程列表中按 courseId 匹配。
        let trimmedLoadedCourse = matchesLoaded
            ? loadedCourseTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let matchedCourseTitle = (trimmedLoadedCourse?.isEmpty == false ? trimmedLoadedCourse : nil)
            ?? courses.first(where: { $0.id == resolvedCourseId })?.title

        lessonId = recent.id
        courseId = resolvedCourseId
        lessonTitle = resolvedTitle
        navigationCourseTitle = matchedCourseTitle ?? "课程"

        // 顶部小字：有课程名时拼接课次（如「海岸故事 · 第 1 课」）；课程名暂未命中时回退「继续学习」。
        if let matchedCourseTitle {
            if matchesLoaded, let number = loadedLessonNumber, number > 0 {
                contextLabel = "\(matchedCourseTitle) · 第 \(number) 课"
            } else {
                contextLabel = matchedCourseTitle
            }
        } else {
            contextLabel = "继续学习"
        }

        // 进度与状态口径：
        // 1. 服务端详情已算出的真实百分比优先级最高；
        // 2. 尚未拿到详情时，仅当本机快照明确为 .completed 才显示 100%；
        // 3. 学习中或仅打开过的快照绝不猜测百分比，改用文字说明真实状态。
        if matchesLoaded, let loadedPercent {
            percent = min(100, max(0, loadedPercent))
            statusText = nil
        } else if recent.status == .completed {
            percent = 100
            statusText = "已完成"
        } else if recent.status == .learning {
            percent = nil
            statusText = "学习中"
        } else {
            percent = nil
            statusText = "最近打开"
        }

        artworkStyle = LessonCourseArtworkStyle.style(for: resolvedCourseId)
    }
}

/// 课程目录单篇课文的真实展示状态：服务端完成态优先，其次回退本机打开历史，绝不编造未存储的句号进度。
enum LessonCatalogLessonStatus: Equatable {
    case completed
    case learning
    case opened
    case unread

    init(lesson: LessonSummary, history: [LessonHistoryEntry]) {
        // 服务端返回的 completed 字段是当前用户是否完成的唯一权威来源。
        if lesson.completed {
            self = .completed
            return
        }

        // 严格同时匹配 lesson.id 与 courseId（与 LessonCatalogFilter 保持完全一致的跨课程隔离口径）。
        if let entry = history.first(where: { $0.id == lesson.id && $0.courseId == lesson.courseId }) {
            // 如果服务端当前为未完成，即便本机旧版本历史记过 .completed 也不能冒充已完成，
            // 保守降级为「本机打开过」，避免误导学习者。
            self = entry.status == .learning ? .learning : .opened
        } else {
            self = .unread
        }
    }

    /// 展示在副文案里的中文状态短语。
    var label: String {
        switch self {
        case .completed: return "已完成"
        case .learning: return "学习中"
        case .opened: return "本机打开过"
        case .unread: return "未读"
        }
    }

    /// 左侧 40×40 图标块使用的 SF Symbol（对齐原型已完成 check / 未完成 book）。
    var symbol: String {
        switch self {
        case .completed: return "checkmark"
        case .learning, .opened, .unread: return "book.closed"
        }
    }

    var isCompleted: Bool { self == .completed }

    /// 生成目录行或全局搜索行的副文案，例如「第 2 课 · 已完成」或「海岸故事 · 第 2 课 · 学习中」。
    func subtitle(number: Int, courseTitle: String? = nil) -> String {
        let trimmedCourse = courseTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedCourse, !trimmedCourse.isEmpty {
            return "\(trimmedCourse) · 第 \(number) 课 · \(label)"
        }
        return "第 \(number) 课 · \(label)"
    }
}

/// 「我的课程」页顶部的「继续学习」大卡片（对齐原型 `resumeCard`：左缩略图 + 中信息/进度条 + 右圆形播放钮）。
/// 纯展示视图：外层由 `NavigationLink` 包裹完成跳转，因此内部不嵌套 Button，避免手势冲突。
struct LessonResumeCard: View {
    let summary: LessonResumeSummary
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// 大字号下标题缩小一档并允许自然换行，防止长英文课文标题被截断。
    private var isLargeText: Bool { dynamicTypeSize >= .xxLarge }

    var body: some View {
        let parsedTitle = LessonCatalogTitle(summary.lessonTitle)
        HStack(spacing: 13) {
            LessonCourseArtwork(style: summary.artworkStyle, kind: .thumbnail)

            VStack(alignment: .leading, spacing: 4) {
                Text(summary.contextLabel)
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .lineLimit(2)

                Text(parsedTitle.title)
                    .designFont(isLargeText ? 15 : 17, relativeTo: .headline, weight: .bold)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                if let percent = summary.percent {
                    // 复用首页同款 6pt 进度条 HomeTrack，视觉跨页一致，颜色全取 Speaker 主色令牌。
                    HStack(spacing: 10) {
                        HomeTrack(fraction: Double(percent) / 100, title: "阅读进度")
                        Text("\(percent)%")
                            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                            .foregroundStyle(Tokens.Colors.textTertiary)
                            .monospacedDigit()
                            .fixedSize()
                    }
                    .padding(.top, 3)
                } else if let statusText = summary.statusText {
                    // 尚未拿到服务端句号百分比时，展示真实状态而非虚假数字。
                    Text(statusText)
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .medium)
                        .foregroundStyle(Tokens.Colors.primary)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 右侧 40×40 圆形浅蓝播放图标：纯视觉引导，整张卡片由外层 NavigationLink 统一响应点击。
            Image(systemName: "play.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Tokens.Colors.primary)
                .frame(width: 40, height: 40)
                .background(Tokens.Colors.surfaceBlue, in: Circle())
                .accessibilityHidden(true)
        }
        .padding(Tokens.CompactList.rowPadding)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.CompactList.cardRadius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Tokens.CompactList.cardRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// 「全部课程」与搜索结果中的独立圆角课程卡片（对齐原型 `.lessonCard.card`）。
/// 左侧展示 77×75 主题封面（大字号缩为 58×75），中间展示标题、真实完成统计与可选课程简介，右侧展示导航箭头。
struct LessonCatalogCourseRow: View {
    let course: LessonCourse
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isLargeText: Bool { dynamicTypeSize >= .xxLarge }

    var body: some View {
        HStack(spacing: 13) {
            LessonCourseArtwork(courseId: course.id, kind: .thumbnail)
                .uiLayoutProbe("catalog.course.artwork")

            VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                Text(course.title)
                    .designFont(isLargeText ? 15 : 17, relativeTo: .headline, weight: .bold)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                Text(LessonCatalogCourseSubtitle.statsText(for: course))
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                if let description = LessonCatalogCourseSubtitle.trimmedDescription(for: course) {
                    Text(description)
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 课程下全部课文均已完成时，在右箭头旁附加 Speaker 成功色勾选标记，清晰传达完成态。
            if course.isCompleted {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Tokens.Colors.success)
                    .accessibilityLabel("课程已完成")
            }

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Tokens.Colors.textTertiary)
                .accessibilityHidden(true)
        }
        .padding(Tokens.CompactList.rowPadding)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.CompactList.cardRadius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Tokens.CompactList.cardRadius, style: .continuous))
        .uiLayoutProbe("catalog.course.row")
        .accessibilityElement(children: .combine)
    }
}

/// 课程目录单张圆角分组卡与全局搜索共用的课文行（对齐原型 `.item`）。
/// - 最小高度 60pt，允许辅助大字号自然撑高；
/// - 左侧 40×40 圆角图标块随完成状态切换：已完成显示 Speaker 绿色勾选，未完成显示浅蓝底蓝色书本；
/// - 中间显示主标题、可选双语拆分译文，以及「第 N 课 · 状态」副文案；
/// - 右侧显示辅助引导箭头。
struct LessonCatalogLessonRow: View {
    let lesson: LessonSummary
    let number: Int
    var courseTitle: String? = nil
    /// 本机打开历史默认空数组，保证既有调用点无需改参也能编译；目录页与搜索页传入实时历史以展示真实状态。
    var history: [LessonHistoryEntry] = []

    var body: some View {
        let text = LessonCatalogTitle(lesson.title)
        let status = LessonCatalogLessonStatus(lesson: lesson, history: history)

        HStack(spacing: Tokens.Spacing.sm) {
            // 左侧 40×40 圆角图标块：仅使用 Speaker 成功色与主色/浅蓝面令牌，绝不复制原型多彩色块。
            Image(systemName: status.symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(status.isCompleted ? Tokens.Colors.success : Tokens.Colors.primary)
                .frame(width: 40, height: 40)
                .background(
                    status.isCompleted ? Tokens.Colors.success.opacity(0.14) : Tokens.Colors.surfaceBlue,
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.button, style: .continuous)
                )
                .accessibilityHidden(true)
                .uiLayoutProbe("catalog.lesson.icon")

            VStack(alignment: .leading, spacing: 3) {
                Text(text.title)
                    .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                if let translation = text.translation {
                    Text(translation)
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                        .foregroundStyle(Tokens.Colors.textPrimary.opacity(0.85))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text(status.subtitle(number: number, courseTitle: courseTitle))
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(status.isCompleted ? Tokens.Colors.success : Tokens.Colors.textTertiary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Tokens.Colors.textTertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, Tokens.CompactList.rowPadding)
        .padding(.vertical, 10)
        .frame(minHeight: 60)
        .contentShape(Rectangle())
        .uiLayoutProbe("catalog.lesson.row")
        .accessibilityElement(children: .combine)
    }
}
