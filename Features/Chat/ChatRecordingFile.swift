import Foundation

/// 一个对象代表一次录音，并独占这份本地文件；复制回合状态时只复制引用，不复制音频。
/// 上传和转写失败都继续持有它；取消、成功确认或退出本次登录后释放，避免遗留私人录音。
/// 录音存在 Application Support（由 LessonRecorder 创建），不会因临时目录清理而失去重试机会。
final class ChatRecordingFile {
    let url: URL
    let durationMs: Int
    // 上传接口不承诺幂等；回合请求的幂等键由 ChatTurnState 单独持有，不能混用。
    var audioID: String?

    /// 每个进程只准备一次目录；同一进程里多个会话共享目录，不能清掉彼此仍可重试的文件。
    private static let processDirectory: Result<URL, Error> = Result {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
        return try prepareDirectory(root: support.appendingPathComponent("ChatRecordings", isDirectory: true),
                                    processID: UUID())
    }

    static func directory() throws -> URL { try processDirectory.get() }

    /// 聊天没有跨进程草稿索引，因此上次进程目录里的文件已经无人接管。
    /// 只清理 ChatRecordings 下由 UUID 命名的目录，不访问 LessonRecordings 或其他未知文件。
    /// root 和 processID 可注入，让测试在独立临时目录验证重启清理，不触碰真实录音。
    static func prepareDirectory(root: URL, processID: UUID) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let current = root.appendingPathComponent(processID.uuidString, isDirectory: true)
        for child in try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
            let values = try child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if child.lastPathComponent != current.lastPathComponent,
               UUID(uuidString: child.lastPathComponent) != nil,
               values.isDirectory == true, values.isSymbolicLink != true {
                try manager.removeItem(at: child)
            }
        }
        try manager.createDirectory(at: current, withIntermediateDirectories: true)
        var directory = current
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        return directory
    }

    init(url: URL, durationMs: Int) {
        self.url = url
        self.durationMs = durationMs
    }

    deinit {
        // 仅删除这个对象自己接管的文件，绝不扫描目录或删除其他页面的录音。
        try? FileManager.default.removeItem(at: url)
    }
}
