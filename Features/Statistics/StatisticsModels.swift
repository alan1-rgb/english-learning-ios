import Foundation

/// localDate 是服务端按学习时区计算的日历日期，不是一个 UTC 时间点。
/// 保留字符串可以直接展示，避免 DateFormatter 按设备时区把日期移到前一天或后一天。
struct StatisticsOverview: Decodable, Equatable {
    let localDate: String
    let timezone: String
    let newWordsUsed: Int
    let dailyNewLimit: Int
    let learnedWords: Int
    let dueWords: Int
    let streakDays: Int
    let flashcardRatings: StatisticsFlashcardRatings
    let spelling: StatisticsSpelling
}

/// 服务端的 JSON 键首字母大写；显式映射到 Swift 的小写属性，不能把评分理解为考试成绩。
struct StatisticsFlashcardRatings: Decodable, Equatable {
    let again: Int
    let hard: Int
    let good: Int
    let easy: Int

    private enum CodingKeys: String, CodingKey {
        case again = "Again"
        case hard = "Hard"
        case good = "Good"
        case easy = "Easy"
    }
}

struct StatisticsSpelling: Decodable, Equatable {
    let total: Int
    let correct: Int
    // 没有首次作答时为 null；Optional 同时支持省略该字段，不能用 0% 代替无数据。
    let accuracy: Double?

    var accuracyText: String {
        guard let accuracy else { return "暂无数据" }
        // 与 Web 一样，把服务端比例乘 100 并保留一位小数，不另用 correct/total 重算。
        // 固定数字格式只影响百分号与小数点，不参与日期或时区换算。
        return String(format: "%.1f%%", locale: Locale(identifier: "en_US_POSIX"), accuracy * 100)
    }
}

struct StatisticsForecast: Decodable, Equatable {
    let localDate: String
    let timezone: String
    let overdueWords: Int
    let days: [StatisticsForecastDay]

    /// 列表是预报的直接可读表示：保留服务端顺序和零值，不补日期、不合并积压、不筛掉今天。
    /// 今天的判断只比较这份预报自己的 localDate，不借用设备日历或概览的另一份响应。
    var rows: [StatisticsForecastRow] {
        days.map { day in
            StatisticsForecastRow(localDate: day.localDate, dueWords: day.dueWords,
                                  isToday: day.localDate == localDate)
        }
    }
}

struct StatisticsForecastDay: Decodable, Equatable {
    let localDate: String
    let dueWords: Int
}

/// 把展示映射从 SwiftUI 中分离，测试可以通过 mock 网络验证真正交给列表的数据。
struct StatisticsForecastRow: Identifiable, Equatable {
    let localDate: String
    let dueWords: Int
    let isToday: Bool

    var id: String { localDate }
    var dateText: String { isToday ? "\(localDate)（今天）" : localDate }
}

/// 两份只读响应组成一个展示快照，防止一次刷新中途只替换概览或预报。
struct StatisticsSnapshot: Equatable {
    let overview: StatisticsOverview
    let forecast: StatisticsForecast
}
