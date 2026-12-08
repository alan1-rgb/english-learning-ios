import Foundation

/// 左滑浏览下一词，右滑浏览上一词；这两个动作都不代表任何记忆评分。
enum StudySwipeDirection: Equatable {
    case previous, next
}

/// 手势规则与 SwiftUI 分离，XCTest 可以直接检查临界距离、方向和队列边界。
/// 16 点起拖、横向优势 1.25 倍、卡宽的 22%（至少 44 点）是本次交互适配值，
/// 不来自 Figma。只看手指实际位移，不用预测终点，避免短促轻扫意外切词。
struct StudyCardGesture: Equatable {
    static let minimumDistance: Double = 16
    private(set) var isHorizontal: Bool?
    private(set) var startedEnabled: Bool?
    private(set) var offset: Double = 0

    mutating func update(x: Double, y: Double, canGoPrevious: Bool, canGoNext: Bool,
                         canNavigate: Bool = true) {
        // 第一次达到起拖距离时锁定方向与操作资格。加载中也要记录这次触摸，
        // 否则加载结束后，原本的竖向滚动可能被重新识别成横滑；被锁住的触摸须松手重试。
        if isHorizontal == nil {
            guard max(abs(x), abs(y)) >= Self.minimumDistance else { return }
            isHorizontal = Self.isHorizontalMovement(x: x, y: y)
            startedEnabled = canNavigate
        }
        guard isHorizontal == true, startedEnabled == true, canNavigate else {
            offset = 0
            return
        }
        let allowed = x > 0 ? canGoPrevious : canGoNext
        // 队列边界仍给少量跟手反馈，但松手必定回弹，不越界也不循环跳回开头。
        offset = allowed ? x : x * 0.2
    }

    func destination(x: Double, y: Double, width: Double,
                     canGoPrevious: Bool, canGoNext: Bool) -> StudySwipeDirection? {
        guard isHorizontal == true, startedEnabled == true, width > 0,
              Self.isHorizontalMovement(x: x, y: y),
              abs(x) >= max(44, width * 0.22) else { return nil }
        if x < 0, canGoNext { return .next }
        if x > 0, canGoPrevious { return .previous }
        return nil
    }

    private static func isHorizontalMovement(x: Double, y: Double) -> Bool {
        abs(x) > abs(y) * 1.25
    }
}
