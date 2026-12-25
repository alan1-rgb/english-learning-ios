import SwiftUI

/// 两张卡片的进度都用同一条轨道。服务端的原始计数仍显示在文字中，只有绘制宽度会被限制。
struct HomeTrack: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let fraction: Double
    let title: String
    // 允许调用方按背景明暗传入不同底轨色（例如 Hero 蓝面卡需要更醒目的浅色轨道），其余卡片沿用默认淡蓝轨。
    var trackColor: Color = Tokens.Colors.primary.opacity(0.14)

    var body: some View {
        GeometryReader { bounds in
            Capsule().fill(trackColor)
                .overlay(alignment: .leading) {
                    Capsule().fill(palette.primaryFill.color)
                        .frame(width: bounds.size.width * CGFloat(min(1, max(0, fraction))))
                }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
    }
}

struct TodayStudyCard: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let queue: StudyQueue
    let due: String
    let start: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme
    private var large: Bool { typeSize >= .xxLarge }

    /// 叠加在蓝面卡片上的底轨颜色：浅色模式用半透明白保持轻盈，深色模式用低透明度白确保在深蓝底上清晰可辨。
    private var heroTrackColor: Color {
        colorScheme == .dark ? palette.onPrimary.color.opacity(0.22) : palette.background.color.opacity(0.72)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("今日学习").designFont(17, relativeTo: .headline, weight: .bold)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: large ? 12 : 23) {
                metric("已学新词", value: String(queue.newWordsUsed), unit: " / \(queue.dailyNewLimit)")
                metric("待复习", value: due, unit: " 词")
            }
            // 适度收紧指标区上下内边距（由 13pt 调为 8pt），保持视觉呼吸的同时为下方「我的课程」腾出首屏空间。
            .padding(.vertical, 8)
            // 额度为零时没有可用的新词进度。不要把分母替换为一个虚构的显示额度。
            GeometryReader { bounds in
                HomeTrack(fraction: queue.dailyNewLimit > 0 ? Double(queue.newWordsUsed) / Double(queue.dailyNewLimit) : 0,
                          title: "新词进度", trackColor: heroTrackColor)
                    .frame(width: bounds.size.width * 0.46)
            }
            // 进度条与主按钮之间收紧至 12pt，整体卡片更紧凑而不显得松散。
            .frame(height: 6).padding(.bottom, 12)
            Button(action: start) {
                HStack(spacing: 8) {
                    Text("开始今日学习").designFont(16, relativeTo: .body, weight: .semibold)
                    Image(systemName: "arrow.right").font(.system(size: 18)).accessibilityHidden(true)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(palette.primaryFill.color, in: RoundedRectangle(cornerRadius: 15))
                .foregroundStyle(palette.onPrimary.color)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("home.startStudy")
        }
        // 上下内边距微调为 14pt / 13pt，累计节省 5pt 高度且保持卡片四周留白均衡。
        .padding(.horizontal, 17).padding(.top, 14).padding(.bottom, 13)
        .background {
            // 插画只占右上方，左侧渐隐，并在整张背景上叠加底部向 surfaceBlue 过渡的遮罩（对应原型 .hero:after），
            // 避免插画底边直接贴到主按钮上方产生硬切，同时关闭点击响应防止抢走按钮触摸事件。
            ZStack {
                GeometryReader { bounds in
                    HomeScene()
                        .mask(LinearGradient(colors: [.clear, .white, .white, .white, .white], startPoint: .leading, endPoint: .trailing))
                        .frame(width: bounds.size.width * (large ? 0.53 : 0.64), height: bounds.size.height * 0.85)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: colorScheme == .dark ? 0.55 : 0.66),
                        .init(color: palette.surfaceBlue.color, location: colorScheme == .dark ? 0.86 : 0.87)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .allowsHitTesting(false)
        }
        .background(palette.surfaceBlue.color)
        .clipShape(RoundedRectangle(cornerRadius: 23))
        // 搜索框到今日学习卡的间距由 14pt 收紧至 8pt，避免首屏上半部留白过松。
        .padding(.top, 8)
    }

    private func metric(_ label: String, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).designFont(13, relativeTo: .footnote)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                // 大数字略收紧字距（-1.4pt）使视觉更紧凑；单位降低不透明度至 87%，突出核心数字。
                Text(value).designFont(large ? 25 : 30, relativeTo: .title, weight: .bold)
                    .tracking(-1.4)
                    .monospacedDigit()
                Text(unit).designFont(14, relativeTo: .subheadline)
                    .opacity(0.87)
            }
            .lineLimit(1).minimumScaleFactor(0.65)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 课次和进度读取失败时仍能从本机快照进入正文。右侧播放图形只是提示，整张卡只有一个操作。
struct ResumeLessonCard: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let title: String
    let courseTitle: String?
    let number: Int?
    let percent: Int?
    let scene: Int
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: open) {
            HStack(spacing: 13) {
                // 封面高度由 75pt 调整为 64pt、外层内边距由 12pt 调整为 10pt，
                // 保持整张继续学习卡高度精简（共省 15pt），让下方「我的课程」首条在首屏完整露出。
                HomeScene(type: scene).frame(width: typeSize >= .xxLarge ? 58 : 77, height: 64)
                    .background(palette.surfaceBlue.color)
                    .clipShape(RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 2) {
                    if let courseTitle {
                        Text(courseTitle + (number.map { " · 第 \($0) 课" } ?? ""))
                            .designFont(13, relativeTo: .footnote)
                            .foregroundStyle(LearningPalette.secondaryText)
                    }
                    Text(title).designFont(typeSize >= .xxLarge ? 15 : 17, relativeTo: .headline, weight: .bold)
                        .multilineTextAlignment(.leading)
                    if let percent {
                        HStack(spacing: 10) {
                            HomeTrack(fraction: Double(percent) / 100, title: "阅读进度")
                            Text("\(percent)%").designFont(13, relativeTo: .footnote)
                                .foregroundStyle(LearningPalette.secondaryText)
                                .fixedSize()
                        }.padding(.top, 5)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "play.fill").font(.system(size: 18))
                    .foregroundStyle(palette.accentText.color).frame(width: 40, height: 40)
                    .background(palette.surfaceBlue.color, in: Circle()).accessibilityHidden(true)
            }
            .padding(10).background(palette.card.color, in: RoundedRectangle(cornerRadius: 19))
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("home.continueLesson")
    }
}
