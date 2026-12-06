import ImageIO
import UIKit
import XCTest
@testable import EnglishLearning

/// 用系统画布生成图片，不依赖外部照片、相册权限或真实相机，CI 可在 Simulator 独立运行。
@MainActor
final class ChatImagePayloadTests: XCTestCase {
    func testCameraImageBecomesBoundedJPEGWithNormalizedOrientation() throws {
        let source = makeImage(size: CGSize(width: 3_000, height: 600))
        let original = try XCTUnwrap(source.cgImage)
        let rotated = UIImage(cgImage: original, scale: 1, orientation: .right)
        let payload = try ChatImagePayload.make(image: rotated)
        let decoded = try XCTUnwrap(UIImage(data: payload.data))
        XCTAssertEqual(decoded.imageOrientation, .up, "绘制到新画布后不再依赖 EXIF 方向")
        XCTAssertLessThanOrEqual(max(decoded.size.width, decoded.size.height), 2_048)
        XCTAssertGreaterThan(payload.data.count, 0)
        XCTAssertLessThanOrEqual(payload.data.count, ChatImageMultipart.maximumBytes)
        XCTAssertEqual(Array(payload.data.prefix(2)), [0xff, 0xd8], "必须输出 JPEG 而不是只改 MIME")
    }

    func testSmallImageIsNotUpscaledAndTransparentSourceBecomesOpaque() throws {
        let source = makeImage(size: CGSize(width: 120, height: 80), opaque: false)
        let payload = try ChatImagePayload.make(image: source)
        let decoded = try XCTUnwrap(UIImage(data: payload.data))
        XCTAssertEqual(decoded.size, CGSize(width: 120, height: 80))
        let cgImage = try XCTUnwrap(decoded.cgImage)
        XCTAssertTrue([CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(cgImage.alphaInfo))
    }

    func testPhotoFileDownsamplesAndDoesNotModifyOriginal() throws {
        let source = makeImage(size: CGSize(width: 600, height: 3_000))
        let bytes = try XCTUnwrap(source.pngData())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let payload = try ChatImagePayload.make(fileURL: url)
        let decoded = try XCTUnwrap(UIImage(data: payload.data))
        XCTAssertLessThanOrEqual(max(decoded.size.width, decoded.size.height), 2_048)
        XCTAssertGreaterThan(decoded.size.height, decoded.size.width)
        XCTAssertEqual(try Data(contentsOf: url), bytes, "导入只读取系统交付的文件，不能覆盖它")
    }

    func testInvalidImageAndInvalidFileAreRejected() throws {
        XCTAssertThrowsError(try ChatImagePayload.make(image: UIImage()))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try ChatImagePayload.make(fileURL: url))
        try Data("not an image".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try ChatImagePayload.make(fileURL: url))
    }

    private func makeImage(size: CGSize, opaque: Bool = true) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = opaque
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(origin: .zero, size: CGSize(width: size.width / 2, height: size.height)))
        }
    }
}
