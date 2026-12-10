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

/// 两级目录和全局搜索共用行展示，颜色来自支持深浅外观的 Speaker Tokens。
struct LessonCatalogLessonRow: View {
    let lesson: LessonSummary
    let number: Int
    var courseTitle: String? = nil

    var body: some View {
        let text = LessonCatalogTitle(lesson.title)
        HStack(alignment: .top, spacing: Tokens.Spacing.sm) {
            Text(String(format: "%02d", number))
                .monospacedDigit()
                .foregroundStyle(Tokens.Colors.primary)
                .frame(minWidth: 28, alignment: .leading)
            VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                Text(text.title).fontWeight(.semibold)
                if let translation = text.translation {
                    Text(translation)
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                }
                if let courseTitle = courseTitle {
                    Text(courseTitle)
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .caption)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if lesson.completed {
                Image(systemName: "checkmark")
                    .foregroundStyle(Tokens.Colors.success)
                    .accessibilityLabel("已完成")
            }
        }
        .foregroundStyle(Tokens.Colors.textPrimary)
        .padding(.vertical, Tokens.Spacing.xs)
        .accessibilityElement(children: .combine)
    }
}

struct LessonCatalogCourseRow: View {
    let course: LessonCourse

    var body: some View {
        HStack(spacing: Tokens.Spacing.sm) {
            Image(systemName: "book.closed")
                .foregroundStyle(Tokens.Colors.primary)
                .padding(Tokens.Spacing.sm)
                .background(Tokens.Colors.surfaceBlue, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                Text(course.title).fontWeight(.semibold)
                Text("\(course.lessonCount) 课 · 已完成 \(course.completedCount) 课")
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                    .foregroundStyle(Tokens.Colors.textTertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if course.isCompleted {
                Image(systemName: "checkmark")
                    .foregroundStyle(Tokens.Colors.success)
                    .accessibilityLabel("课程已完成")
            }
        }
        .foregroundStyle(Tokens.Colors.textPrimary)
        .padding(.vertical, Tokens.Spacing.xs)
        .accessibilityElement(children: .combine)
    }
}
