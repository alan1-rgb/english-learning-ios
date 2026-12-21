import SwiftUI

/// 学习统计页顶部的双段切换选项：在两份已有的真实只读接口视角之间切换，零额外网络请求。
/// 后端不提供“本周/上周”按日新词历史接口，因此严格以真实数据视角复用原型的分段与表格布局。
enum StatisticsTab: String, CaseIterable, Identifiable {
    case overview
    case forecast

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "学习概览"
        case .forecast: return "复习预报"
        }
    }
}

/// 复用来源页（学习页或“我的”）的 NavigationStack，不新增 Tab。
/// 页面独立持有统计状态，返回时保留原学习卡片；不改动 StatisticsModel 与 StatisticsService 业务口径。
@MainActor
struct StatisticsView: View {
    @StateObject private var model: StatisticsModel
    @State private var refreshID = 0
    @State private var selectedTab: StatisticsTab = .overview
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(service: StatisticsService) {
        _model = StateObject(wrappedValue: StatisticsModel(service: service))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Spacing.lg) {
                // 顶部双段切换条：对齐原型 .seg 外观，切换仅改变本地展示视角，不重新请求接口。
                SpeakerSegmentedControl(
                    options: StatisticsTab.allCases,
                    selection: $selectedTab,
                    title: \.title,
                    identifierPrefix: "statistics.tab",
                    accessibilityLabelText: "切换统计视角"
                )

                if model.isLoading {
                    HStack(spacing: Tokens.Spacing.sm) {
                        ProgressView()
                        Text("正在读取学习统计…")
                            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                            .foregroundStyle(Tokens.Colors.textTertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .speakerCard()
                    .accessibilityIdentifier("statistics.loading")
                }

                if let message = model.errorMessage {
                    errorNotice(message)
                }

                if let snapshot = model.snapshot {
                    switch selectedTab {
                    case .overview:
                        overviewTabContent(snapshot.overview)
                    case .forecast:
                        forecastTabContent(snapshot.forecast)
                    }
                }
            }
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.vertical, Tokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle("学习统计")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("刷新") { refreshID += 1 }
                    .disabled(model.isLoading)
                    .accessibilityLabel("刷新学习统计")
            }
        }
        // 重试按钮改变任务标识，由 SwiftUI 管理取消，避免离页后仍有按钮创建的游离任务。
        .task(id: refreshID) { await model.refresh() }
        .refreshable { await model.refresh() }
    }

    // MARK: - 学习概览视角

    @ViewBuilder
    private func overviewTabContent(_ overview: StatisticsOverview) -> some View {
        overviewSummaryCard(overview)
        ratingsTableSection(overview.flashcardRatings)
    }

    /// 概览顶部汇总 KPI 卡片：服务端日期/时区 + 连续学习胶囊 + 四项核心大数字指标 + 口径说明。
    private func overviewSummaryCard(_ overview: StatisticsOverview) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            // 顶行：普通字号左右排布，辅助大字号下自动折行防止时区文字和胶囊互相裁切。
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: Tokens.Spacing.xs) {
                    serverDate(overview.localDate, timezone: overview.timezone)
                    Spacer(minLength: Tokens.Spacing.xs)
                    SpeakerStreakPill(text: "连续 \(overview.streakDays) 天")
                }
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    serverDate(overview.localDate, timezone: overview.timezone)
                    SpeakerStreakPill(text: "连续 \(overview.streakDays) 天")
                }
            }

            // 2×2 核心大数字网格：辅助大字号下自动降级为单列，保证所有数字与单位完整可读。
            let columns = dynamicTypeSize.isAccessibilitySize
                ? [GridItem(.flexible(), alignment: .leading)]
                : [
                    GridItem(.flexible(), spacing: Tokens.Spacing.md, alignment: .topLeading),
                    GridItem(.flexible(), spacing: Tokens.Spacing.md, alignment: .topLeading)
                ]

            LazyVGrid(columns: columns, alignment: .leading, spacing: Tokens.Spacing.md) {
                kpiTile(
                    label: "今日新词",
                    value: "\(overview.newWordsUsed) / \(overview.dailyNewLimit)",
                    unit: "词"
                )
                kpiTile(
                    label: "待复习（当前到期）",
                    value: "\(overview.dueWords)",
                    unit: "词"
                )
                kpiTile(
                    label: "累计已学",
                    value: "\(overview.learnedWords)",
                    unit: "词"
                )
                spellingKPITile(overview.spelling)
            }

            Rectangle()
                .fill(Tokens.Colors.border)
                .frame(height: 1)

            VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                note("连续学习以有效学习事件计数，打开页面不算完成；今天尚未学习时可从昨天延续。")
                note("拼写首次正确率累计统计各轮首次独立答案，后续纠错不增加分母，也不覆盖原成绩。")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
        .accessibilityIdentifier("statistics.overview")
    }

    /// 拼写首次正确率大数字块：保留 statistics.spelling.accuracy 标识，无作答时展示“暂无数据”。
    private func spellingKPITile(_ spelling: StatisticsSpelling) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            Text(spelling.accuracyText)
                .designFont(Tokens.Typography.titleSize, relativeTo: .title2, weight: .bold)
                .foregroundStyle(Tokens.Colors.textPrimary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("statistics.spelling.accuracy")
            Text("拼写首次正确率")
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(Tokens.Colors.textTertiary)
            Text("\(spelling.correct) 次正确 / \(spelling.total) 次首次作答")
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 卡外分区标题 + 表格式“闪卡自评明细”卡片。
    /// 四个评级保持固定顺序且全部使用中性主文字色，严禁用红绿色暗示对错。
    private func ratingsTableSection(_ ratings: StatisticsFlashcardRatings) -> some View {
        let rows: [(name: String, count: Int)] = [
            ("Again", ratings.again),
            ("Hard", ratings.hard),
            ("Good", ratings.good),
            ("Easy", ratings.easy)
        ]

        return VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            SpeakerSectionHeader(title: "闪卡自评明细")

            VStack(spacing: 0) {
                tableHeader(left: "评级", right: "累计次数")

                ForEach(Array(rows.enumerated()), id: \.element.name) { index, row in
                    tableRow(
                        left: row.name,
                        right: "\(row.count) 次",
                        isHighlighted: false,
                        isLast: index == rows.count - 1
                    )
                }
            }
            .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
            .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.card))
            .accessibilityIdentifier("statistics.ratings")

            note("累计正式闪卡评级是自评次数，不等同于客观正确率。")
                .padding(.horizontal, Tokens.Spacing.xxs)
                .padding(.top, Tokens.Spacing.xxs)
        }
    }

    // MARK: - 复习预报视角

    @ViewBuilder
    private func forecastTabContent(_ forecast: StatisticsForecast) -> some View {
        forecastSummaryCard(forecast)
        forecastTableSection(forecast)
    }

    /// 复习预报顶部汇总 KPI 卡片：独立显示预报自己的服务端日期与时区，积压单独计数不并入每日预报。
    private func forecastSummaryCard(_ forecast: StatisticsForecast) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            // 两个请求可能跨越午夜，因此预报必须展示自己的 localDate 和 timezone，不能借用概览日期。
            serverDate(forecast.localDate, timezone: forecast.timezone)

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Tokens.Spacing.xl) {
                    kpiTile(label: "今日零点前积压", value: "\(forecast.overdueWords)", unit: "词")
                    kpiTile(label: "预报天数", value: "\(forecast.rows.count)", unit: "天")
                }
                VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                    kpiTile(label: "今日零点前积压", value: "\(forecast.overdueWords)", unit: "词")
                    kpiTile(label: "预报天数", value: "\(forecast.rows.count)", unit: "天")
                }
            }

            Rectangle()
                .fill(Tokens.Colors.border)
                .frame(height: 1)

            note("仅包含当前已存在、未暂停且未标记掌握的已学卡片，不含未来新词或失败重学。积压单独计数，不并入每日预报。")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
        .accessibilityIdentifier("statistics.forecast")
    }

    /// 卡外分区标题 + “到期分布（含今天）”表格式明细卡片（空数组时展示原型居中空态）。
    private func forecastTableSection(_ forecast: StatisticsForecast) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            SpeakerSectionHeader(title: "到期分布（含今天）")

            if forecast.rows.isEmpty {
                // 空数组与七个零值不同；没有日期时不擅自按设备时区补出七天。
                SpeakerEmptyCard(
                    symbol: "calendar",
                    title: "暂无复习预报",
                    message: "暂无复习预报数据",
                    messageIdentifier: "statistics.forecast.empty"
                )
            } else {
                // 用原生表格式文字列表展示离散分布：保留服务端原始顺序与全零日期，VoiceOver 可逐行读取。
                VStack(spacing: 0) {
                    tableHeader(left: "日期", right: "到期词数")

                    ForEach(Array(forecast.rows.enumerated()), id: \.element.id) { index, row in
                        tableRow(
                            left: row.dateText,
                            right: "\(row.dueWords) 词",
                            isHighlighted: row.isToday,
                            isLast: index == forecast.rows.count - 1
                        )
                        .accessibilityIdentifier("statistics.forecast.\(row.id)")
                    }
                }
                .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
                .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.card))
            }

            note("今日预报包含今天已到期和稍后到期的卡片，不等同于概览中的当前待复习词数。")
                .padding(.horizontal, Tokens.Spacing.xxs)
                .padding(.top, Tokens.Spacing.xxs)
        }
    }

    // MARK: - 通用展示组件

    /// 单个大数字 KPI 块：等宽数字加粗 + 单位跟随 + 清晰次级标签。
    private func kpiTile(label: String, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xxs) {
                Text(value)
                    .designFont(Tokens.Typography.titleSize, relativeTo: .title2, weight: .bold)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                Text(unit)
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .medium)
                    .foregroundStyle(Tokens.Colors.textTertiary)
            }
            Text(label)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label)，\(value) \(unit)")
    }

    /// 表格表头行：左列左对齐、右列右对齐、次级文字色与 1pt 底线。
    private func tableHeader(left: String, right: String) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.sm) {
                Text(left)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(right)
                    .multilineTextAlignment(.trailing)
            }
            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .semibold)
            .foregroundStyle(Tokens.Colors.textTertiary)
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.vertical, Tokens.Spacing.sm)

            Rectangle()
                .fill(Tokens.Colors.border)
                .frame(height: 1)
        }
    }

    /// 表格数据行：普通字号左右分布，大字号自动退化为上下排列；今天行使用 Speaker 浅蓝底纹突出。
    private func tableRow(left: String, right: String, isHighlighted: Bool, isLast: Bool) -> some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.sm) {
                    Text(left)
                        .fontWeight(isHighlighted ? .semibold : .regular)
                        .foregroundStyle(isHighlighted ? Tokens.Colors.primary : Tokens.Colors.textPrimary)
                        .fixedSize()
                    Spacer(minLength: Tokens.Spacing.sm)
                    Text(right)
                        .fontWeight(.semibold)
                        .foregroundStyle(isHighlighted ? Tokens.Colors.primary : Tokens.Colors.textPrimary)
                        .fixedSize()
                }
                VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                    Text(left)
                        .fontWeight(isHighlighted ? .semibold : .regular)
                        .foregroundStyle(isHighlighted ? Tokens.Colors.primary : Tokens.Colors.textPrimary)
                    Text(right)
                        .fontWeight(.semibold)
                        .foregroundStyle(isHighlighted ? Tokens.Colors.primary : Tokens.Colors.textPrimary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .monospacedDigit()
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.vertical, Tokens.Spacing.sm)
            .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            .background(isHighlighted ? Tokens.Colors.surfaceBlue : Color.clear)

            if !isLast {
                Rectangle()
                    .fill(Tokens.Colors.border)
                    .frame(height: 1)
                    .padding(.horizontal, Tokens.Spacing.md)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(left)，\(right)")
    }

    private func serverDate(_ date: String, timezone: String) -> some View {
        note("截至 \(date) · 学习时区 \(timezone)")
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
            .foregroundStyle(Tokens.Colors.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func errorNotice(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            Label {
                Text(message)
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Tokens.Colors.error)
            }
            .accessibilityIdentifier("statistics.error")

            Button("重试加载") { refreshID += 1 }
                .buttonStyle(.appSecondary)
                .disabled(model.isLoading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
    }
}
