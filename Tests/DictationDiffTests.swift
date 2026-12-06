import Foundation
import XCTest
@testable import EnglishLearning

final class DictationDiffTests: XCTestCase {
    func testEveryServerDiffTypeKeepsOrderAndProducesAccessibleText() throws {
        let data = Data("""
            [{"type":"MATCH","expected":"hello","actual":"hello"},
             {"type":"REPLACE","expected":"world","actual":"word"},
             {"type":"MISSING","expected":"again","actual":""},
             {"type":"EXTRA","expected":"","actual":"today"}]
            """.utf8)
        let differences = try JSONDecoder().decode([DictationDiff].self, from: data)
        XCTAssertEqual(differences.map(\.type), ["MATCH", "REPLACE", "MISSING", "EXTRA"])
        // 与 SwiftUI 实际使用的 presentation 比较，既检查词语方向，也检查无颜色仍可理解的标签。
        XCTAssertEqual(differences.map(\.presentation), [
            DictationDiffPresentation(label: "一致", text: "hello", isMatch: true),
            DictationDiffPresentation(label: "替换", text: "word → world", isMatch: false),
            DictationDiffPresentation(label: "漏词", text: "应为 again", isMatch: false),
            DictationDiffPresentation(label: "多词", text: "多写了 today", isMatch: false)
        ])
    }

    func testDiffProjectionDoesNotRetokenizeReorderOrLocallyReclassify() throws {
        let data = Data("""
            [{"type":"REPLACE","expected":"same","actual":"same"},
             {"type":"MATCH","expected":"normalized","actual":"SERVER text!"},
             {"type":"FUTURE_TYPE","expected":"你好","actual":"hello"}]
            """.utf8)
        let differences = try JSONDecoder().decode([DictationDiff].self, from: data)
        XCTAssertEqual(differences[0].presentation.label, "替换", "即使文字相等，也不得推翻服务端类型")
        XCTAssertEqual(differences[1].presentation.text, "SERVER text!")
        XCTAssertTrue(differences[1].presentation.isMatch)
        XCTAssertEqual(differences[2].presentation.label, "差异（FUTURE_TYPE）")
        XCTAssertEqual(differences[2].presentation.text, "作答：hello；原文：你好")
    }

    func testEmptyDiffAndUnparseableTimestampRemainDisplayable() throws {
        let data = Data("""
            {"id":"1","contentVersion":1,"sentenceIndex":0,"answer":"hello","expectedText":"Hello!",
             "correct":true,"firstAttempt":false,"diff":[],"createdAt":"server-time-format"}
            """.utf8)
        let result = try JSONDecoder().decode(DictationAttempt.self, from: data)
        XCTAssertTrue(result.diff.isEmpty)
        XCTAssertTrue(result.correct)
        XCTAssertFalse(result.firstAttempt)
        XCTAssertEqual(result.createdAtText, "server-time-format", "无法解析的时间应保留原值，不能伪造当前时间")
    }
}
