import SwiftUI

/// 复用 Study 的 NavigationStack，不新增 Tab。页面独立持有统计状态，返回时保留原学习卡片。
@MainActor
struct StatisticsView: View {
    @StateObject private var model: StatisticsModel
    @State private var refreshID = 0

    init(service: StatisticsService) {
        _model = StateObject(wrappedValue: StatisticsModel(service: service))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Spacing.lg) {
                if model.isLoading {
                    AppStateView.loading(
                        message: "正在读取学习统计…",
                        compact: model.snapshot != nil
                    )
                    .accessibilityIdentifier("statistics.loading")
                }
                if let message = model.errorMessage { errorNotice(message) }
                if let snapshot = model.snapshot {
                    overviewSection(snapshot.overview)
                    ratingsSection(snapshot.overview.flashcardRatings)
                    spellingSection(snapshot.overview.spelling)
                    forecastSection(snapshot.forecast)
                }
            }
            .padding(Tokens.Spacing.lg)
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

    private func overviewSection(_ overview: StatisticsOverview) -> some View {
        section("学习概览") {
            serverDate(overview.localDate, timezone: overview.timezone)
            valueRow("今日新词", "\(overview.newWordsUsed) / \(overview.dailyNewLimit) 词")
            valueRow("累计已学", "\(overview.learnedWords) 词")
            valueRow("待复习（当前到期）", "\(overview.dueWords) 词")
            valueRow("连续学习", "\(overview.streakDays) 天")
            note("连续学习以有效学习事件计数，打开页面不算完成；今天尚未学习时可从昨天延续。")
        }
        .accessibilityIdentifier("statistics.overview")
    }

    private func ratingsSection(_ ratings: StatisticsFlashcardRatings) -> some View {
        section("闪卡自评次数") {
            note("累计正式闪卡评级是自评次数，不等同于客观正确率。")
            // 四个评级固定顺序、直接标注名称，不用红绿颜色暗示“错误”或“正确”。
            valueRow("Again", "\(ratings.again) 次")
            valueRow("Hard", "\(ratings.hard) 次")
            valueRow("Good", "\(ratings.good) 次")
            valueRow("Easy", "\(ratings.easy) 次")
        }
        .accessibilityIdentifier("statistics.ratings")
    }

    private func spellingSection(_ spelling: StatisticsSpelling) -> some View {
        section("拼写首次正确率") {
            Text(spelling.accuracyText)
                .designFont(Tokens.Typography.titleSize, relativeTo: .title, weight: .semibold)
                .monospacedDigit()
                .accessibilityIdentifier("statistics.spelling.accuracy")
            Text("\(spelling.correct) 次正确 / \(spelling.total) 次首次作答")
                .monospacedDigit()
            note("累计统计各轮首次独立答案，后续纠错不增加分母，也不覆盖原成绩。")
        }
    }

    private func forecastSection(_ forecast: StatisticsForecast) -> some View {
        section("复习预报") {
            // 两个请求可能跨越午夜，因此预报也显示自己的日期和时区，不能沿用概览的日期。
            serverDate(forecast.localDate, timezone: forecast.timezone)
            valueRow("今日零点前积压", "\(forecast.overdueWords) 词")
            note("仅包含当前已存在、未暂停且未标记掌握的已学卡片，不含未来新词或失败重学。积压单独计数，不并入每日预报。")
            Text("到期分布（含今天）").fontWeight(.semibold)
            if forecast.rows.isEmpty {
                // 空数组与七个零值不同；没有日期时不擅自按设备时区补出七天。
                Text("暂无复习预报数据")
                    .accessibilityIdentifier("statistics.forecast.empty")
            } else {
                // 用原生文字列表展示离散分布：日期和确切词数始终可读，不依赖图表库或颜色。
                // 与 Web 表格口径一致，全零日期也保留，VoiceOver 可逐行读取。
                ForEach(forecast.rows) { row in
                    valueRow(row.dateText, "\(row.dueWords) 词")
                        .accessibilityIdentifier("statistics.forecast.\(row.id)")
                }
            }
            note("今日预报包含今天已到期和稍后到期的卡片，不等同于概览中的当前待复习词数。")
        }
        .accessibilityIdentifier("statistics.forecast")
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

    /// 普通字号横向排列；当大字体或窄屏放不下时自动改为上下排列，不截断日期或计数。
    private func valueRow(_ label: String, _ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.sm) {
                Text(label).fixedSize()
                Spacer(minLength: Tokens.Spacing.sm)
                Text(value).fontWeight(.semibold).fixedSize()
            }
            VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                Text(label)
                Text(value).fontWeight(.semibold)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label)，\(value)")
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            Text(title)
                .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // 统计块沿用原有 16pt 留白，改由共用卡片容器集中管理外观。
        .speakerCard()
    }

    private func errorNotice(_ message: String) -> some View {
        AppStateView.error(
            symbol: "exclamationmark.triangle",
            title: "学习统计加载失败",
            message: message,
            actionTitle: "重试加载",
            isRetrying: model.isLoading,
            compact: model.snapshot != nil
        ) {
            refreshID += 1
        }
        .accessibilityIdentifier("statistics.error")
    }
}
