import Foundation
import XCTest
@testable import EnglishLearning

final class ChatRecordingFileTests: XCTestCase {
    func testProcessDirectoryCleansOnlyOldOwnedDirectories() throws {
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let root = sandbox.appendingPathComponent("ChatRecordings")
        let previous = try ChatRecordingFile.prepareDirectory(root: root, processID: UUID())
        let abandoned = previous.appendingPathComponent("abandoned.m4a")
        try Data([1, 2, 3]).write(to: abandoned)
        // 同级课文录音、未知目录及普通文件不属于聊天的清理范围。
        let lesson = sandbox.appendingPathComponent("LessonRecordings")
        let unknown = root.appendingPathComponent("unknown")
        try FileManager.default.createDirectory(at: lesson, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: unknown, withIntermediateDirectories: true)
        let lessonFile = lesson.appendingPathComponent("keep.m4a")
        let unknownFile = unknown.appendingPathComponent("keep.m4a")
        let regularFile = root.appendingPathComponent(UUID().uuidString)
        for url in [lessonFile, unknownFile, regularFile] { try Data([4]).write(to: url) }
        let processID = UUID()
        let current = try ChatRecordingFile.prepareDirectory(root: root, processID: processID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: previous.path))
        for url in [lessonFile, unknownFile, regularFile] { XCTAssertTrue(FileManager.default.fileExists(atPath: url.path)) }
        let active = current.appendingPathComponent("active.m4a")
        try Data([5]).write(to: active)
        XCTAssertEqual(try ChatRecordingFile.prepareDirectory(root: root, processID: processID), current)
        XCTAssertTrue(FileManager.default.fileExists(atPath: active.path), "同一进程重入不能删除仍可重试的录音")
        XCTAssertEqual(try current.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    func testLastOwnerReleaseDeletesOnlyItsFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let owned = directory.appendingPathComponent("owned.m4a")
        let other = directory.appendingPathComponent("other.m4a")
        try Data([1]).write(to: owned)
        try Data([2]).write(to: other)
        var first: ChatRecordingFile? = ChatRecordingFile(url: owned, durationMs: 1_500)
        var second = first
        first = nil
        XCTAssertTrue(FileManager.default.fileExists(atPath: owned.path))
        XCTAssertEqual(second?.durationMs, 1_500)
        second = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: owned.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }
}
