import XCTest
@testable import EnglishLearning

final class TTSSentenceSplitterTests: XCTestCase {
    // 期望值逐条移植自已授权的 Web 测试，不从当前实现自动计算。
    // 这样整段输入和分块输入即使同时出现同一个错误，也不能互相“证明正确”。
    private let examples: [(name: String, text: String, expected: [String])] = [
        ("中文强边界不需要空格", "第一句。第二句！第三句？第四句；最后半句", ["第一句。", "第二句！", "第三句？", "第四句；", "最后半句"]),
        ("逗号顿号冒号不切", "苹果、梨，说明：很好。Next", ["苹果、梨，说明：很好。", "Next"]),
        ("英文点叹问号后空格和大写", "Hello. Next! Why? Done.", ["Hello.", "Next!", "Why?", "Done."]),
        ("换行制表符也是空白", "Hello.\n\tNext?\r\nYes!", ["Hello.", "Next?", "Yes!"]),
        ("英文后小写不切", "Hello. next! really? yes.", ["Hello. next! really? yes."]),
        ("英文后数字或中文宁可不切", "Step. 2! 中文? 继续。", ["Step. 2! 中文? 继续。"]),
        ("没有空白不切英文标点", "Hello.World!Next?End", ["Hello.World!Next?End"]),
        ("小数不切", "It costs 3.5 dollars. Next.", ["It costs 3.5 dollars.", "Next."]),
        ("网址和邮件不切", "Visit https://example.com/a.b?q=3.5 or a.b@example.org. Next.", ["Visit https://example.com/a.b?q=3.5 or a.b@example.org.", "Next."]),
        ("单字母姓名不切", "J. K. Rowling writes. Next.", ["J. K. Rowling writes.", "Next."]),
        ("国家缩写不切", "U.S.A. Today is sunny. Next.", ["U.S.A. Today is sunny.", "Next."]),
        ("称谓缩写不切", "Mr. Smith met Mrs. Green and Dr. Brown on St. James St. Today.", ["Mr. Smith met Mrs. Green and Dr. Brown on St. James St. Today."]),
        ("常见英文缩写不切", "A vs. B, e.g. Apples, i.e. Fruit, etc. More.", ["A vs. B, e.g. Apples, i.e. Fruit, etc. More."]),
        ("缩写忽略大小写", "DR. Smith met Prof. Green and MS. Brown. Next.", ["DR. Smith met Prof. Green and MS. Brown.", "Next."]),
        ("上午下午缩写不切", "At 9 a.m. Today and 2 p.m. Tomorrow.", ["At 9 a.m. Today and 2 p.m. Tomorrow."]),
        ("英文省略号不切", "Wait... Next thought. End.", ["Wait... Next thought.", "End."]),
        ("两个点也保守处理", "Wait.. Next thought.", ["Wait.. Next thought."]),
        ("中文省略号不切", "等等……继续… Next。结束", ["等等……继续… Next。", "结束"]),
        ("省略号与问叹号相连不误切", "Wait...?! Next thought.", ["Wait...?! Next thought."]),
        ("中文强边界优先", "等待……。下一句。", ["等待……。", "下一句。"]),
        ("英文连续标点整体输出", "Really?! Yes!! What?? Fine.", ["Really?!", "Yes!!", "What??", "Fine."]),
        ("中文连续标点整体输出", "真的？！当然！！继续；；结束。", ["真的？！", "当然！！", "继续；；", "结束。"]),
        ("空白隔开的标点不单独输出", "真的。 ！ 下一句。 Hello! ? Next.", ["真的。 ！", "下一句。", "Hello! ?", "Next."]),
        ("中文闭引号跟随前句", "他说：“你好。”她问：「真的？！」我答：『是。』结束", ["他说：“你好。”", "她问：「真的？！」", "我答：『是。』", "结束"]),
        ("闭括号跟随句末", "（你好。）下一句。 [Hello!] Next.", ["（你好。）", "下一句。", "[Hello!]", "Next."]),
        ("英文闭引号跟随前句", "He said \"Hello.\" Next.", ["He said \"Hello.\"", "Next."]),
        ("英文句末后空格和开引号", "Done. \"lowercase starts here.\" Next.", ["Done.", "\"lowercase starts here.\"", "Next."]),
        ("不同开引号允许下一句小写", "Done! ‘yes.’ Next? “okay.” End.", ["Done!", "‘yes.’", "Next?", "“okay.”", "End."]),
        ("无空格的英文闭引号不擅自分句", "He said “Hello.”Next.", ["He said “Hello.”Next."]),
        ("中英文混排", "先找 Dr. Smith。He says hi. Next! 最后半句", ["先找 Dr. Smith。", "He says hi.", "Next! 最后半句"]),
        ("每句 trim 并保留句内空白", "  你好。 \nHello  world.\tNext.  ", ["你好。", "Hello  world.", "Next."]),
        ("未完成正文也能冲刷", "  一段未完成正文  ", ["一段未完成正文"]),
        ("只有空白", " \n\t ", []),
        ("空字符串", "", []),
        ("纯标点不能成为单独句子", "？！ ... ” ", []),
        ("开头孤立标点留给正文", "？！ Hello. Next.", ["？！ Hello.", "Next."]),
        ("表情仍属于正文", "😀。结束", ["😀。", "结束"])
    ]

    func testAllWebExamplesWithFinalInput() {
        for example in examples {
            var splitter = TTSSentenceSplitter()
            XCTAssertEqual(splitter.push(example.text, final: true), example.expected, example.name)
        }
    }

    func testEverySplitPositionAndScalarByScalarInput() {
        for example in examples {
            let scalars = Array(example.text.unicodeScalars)
            for split in 0...scalars.count {
                var splitter = TTSSentenceSplitter()
                let first = String(String.UnicodeScalarView(scalars[..<split]))
                let second = String(String.UnicodeScalarView(scalars[split...]))
                let result = splitter.push(first) + splitter.push(second, final: true)
                XCTAssertEqual(result, example.expected, "\(example.name)，scalar 分块位置 \(split)")
            }
            // Swift String 不能携带孤立 UTF-16 代理项，所以这里穷举所有合法 scalar 边界。
            // 表情的半个代理对属于上游字节解码器的责任，不能用有损 String 解码伪造测试。
            var splitter = TTSSentenceSplitter()
            var result: [String] = []
            for scalar in scalars { result += splitter.push(String(scalar)) }
            result += splitter.push("", final: true)
            XCTAssertEqual(result, example.expected, "\(example.name)，逐 scalar 输入")
        }
    }

    func testFirstGroupThresholdAndFinalRemainder() {
        XCTAssertEqual(TTSSentenceSplitter.firstGroupSize([]), 0)
        XCTAssertEqual(TTSSentenceSplitter.firstGroupSize([], final: true), 0)
        XCTAssertEqual(TTSSentenceSplitter.firstGroupSize(["Of course!"]), 0)
        XCTAssertEqual(TTSSentenceSplitter.firstGroupSize(["Of course!"], final: true), 1)
        XCTAssertEqual(TTSSentenceSplitter.firstGroupSize(["最后半句"], final: true), 1)
        XCTAssertEqual(TTSSentenceSplitter.firstGroupSize(["短句。", "另一句。", "第三句。"]), 2)
        XCTAssertEqual(TTSSentenceSplitter.firstGroupSize([String(repeating: "长", count: 38) + "。"]), 0)
        XCTAssertEqual(TTSSentenceSplitter.firstGroupSize([String(repeating: "长", count: 39) + "。", "下一句。"]), 1)
        XCTAssertEqual(TTSSentenceSplitter.firstGroupSize([String(repeating: "长", count: 80) + "。"]), 1)
        XCTAssertEqual(TTSSentenceSplitter.firstGroupSize([String(repeating: "😀", count: 20) + "。"]), 0)
    }

    func testThresholdCountsScalarsInsteadOfUTF16OrGraphemes() {
        // 😀 是一个 scalar、两个 UTF-16 单元；e + 组合重音是两个 scalar、一个字形。
        let emoji39 = String(repeating: "😀", count: 38) + "。"
        let emoji40 = String(repeating: "😀", count: 39) + "。"
        let accents39 = String(repeating: "e\u{0301}", count: 19) + "。"
        let accents40 = String(repeating: "e\u{0301}", count: 19) + "x。"
        for text in [emoji39, accents39] {
            XCTAssertEqual(text.unicodeScalars.count, 39)
            XCTAssertEqual(TTSSentenceSplitter.firstGroupSize([text]), 0)
        }
        for text in [emoji40, accents40] {
            XCTAssertEqual(text.unicodeScalars.count, 40)
            XCTAssertEqual(TTSSentenceSplitter.firstGroupSize([text, "下一句。"]), 1)
        }
        // 组合字符可以跨两次 push 到达，输出不能丢失附加的重音符。
        var splitter = TTSSentenceSplitter()
        XCTAssertEqual(splitter.push("Cafe"), [])
        XCTAssertEqual(splitter.push("\u{0301}. Next", final: true), ["Cafe\u{0301}.", "Next"])
    }

    func testLongUnfinishedSentenceWaitsForFinal() {
        var splitter = TTSSentenceSplitter()
        let text = String(repeating: "a", count: 80)
        let complete = splitter.push(text)
        XCTAssertEqual(complete, [])
        XCTAssertEqual(TTSSentenceSplitter.firstGroupSize(complete), 0)
        let remainder = splitter.push("", final: true)
        XCTAssertEqual(remainder, [text])
        XCTAssertEqual(TTSSentenceSplitter.firstGroupSize(remainder, final: true), 1)
    }

    func testAllTrailingMarksWaitForMoreTextOrFinal() {
        for mark in ["。", "！", "？", "；", ".", "!", "?", "?!", "！！", "...", "…"] {
            var splitter = TTSSentenceSplitter()
            XCTAssertEqual(splitter.push("正文\(mark)"), [], mark)
            XCTAssertEqual(splitter.push(""), [], "\(mark) 空增量不确认边界")
            XCTAssertEqual(splitter.push("", final: true), ["正文\(mark)"], mark)
        }
    }

    func testEnglishBoundaryWaitsForUppercaseAcrossChunks() {
        var splitter = TTSSentenceSplitter()
        for chunk in ["Hello.", " ", "\n\t"] { XCTAssertEqual(splitter.push(chunk), []) }
        XCTAssertEqual(splitter.push("N"), ["Hello."])
        for chunk in ["ext.", " lower", "case"] { XCTAssertEqual(splitter.push(chunk), []) }
        XCTAssertEqual(splitter.push("", final: true), ["Next. lowercase"])
    }

    func testChinesePunctuationAndClosingQuotesAcrossChunks() {
        var splitter = TTSSentenceSplitter()
        for chunk in ["他说：“你好。", "！", "”"] { XCTAssertEqual(splitter.push(chunk), []) }
        XCTAssertEqual(splitter.push("下一"), ["他说：“你好。！”"])
        XCTAssertEqual(splitter.push("句；"), [])
        XCTAssertEqual(splitter.push("尾"), ["下一句；"])
        XCTAssertEqual(splitter.push("", final: true), ["尾"])
    }

    func testAbbreviationsAndEllipsesAcrossChunks() {
        var splitter = TTSSentenceSplitter()
        for chunk in ["Dr", ".", " ", "Smith waits.", ".", ".", " ", "N", "ow at 2 p", ".", "m", ".", " ", "T", "oday"] {
            XCTAssertEqual(splitter.push(chunk), [], chunk)
        }
        XCTAssertEqual(splitter.push(". Next"), ["Dr. Smith waits... Now at 2 p.m. Today."])
        XCTAssertEqual(splitter.push("", final: true), ["Next"])
    }

    func testFinalWithTextRepeatedFlushAndIndependentInstances() {
        var first = TTSSentenceSplitter()
        var second = TTSSentenceSplitter()
        XCTAssertEqual(first.push(" 前半"), [])
        XCTAssertEqual(second.push("另一句。"), [])
        XCTAssertEqual(first.push("后半。 残句 ", final: true), ["前半后半。", "残句"])
        XCTAssertEqual(first.push("", final: true), [])
        XCTAssertEqual(second.push("", final: true), ["另一句。"])
        XCTAssertEqual(first.push("新正文", final: true), ["新正文"])
    }
}
