import Darwin
import Foundation

/// 单份崩溃日志文件的元数据摘要，供设置页列表展示与排序使用。
struct CrashLogReport: Identifiable, Equatable {
    /// 以文件名作为唯一标识（同一目录下文件名天然唯一）。
    let id: String
    /// 日志文件名，例如 `crash-20261221-174950.log`。
    let fileName: String
    /// 本机磁盘上的完整文件路径。
    let url: URL
    /// 日志写入时间（优先读取文件修改时间，缺失时退回当前时间）。
    let createdAt: Date
    /// 文件大小（字节数）。
    let byteSize: Int
}

// MARK: - 供 POSIX 信号处理器只读使用的预分配静态缓冲区
// 重要说明（给初学者）：
// 当 App 发生 SIGABRT/SIGSEGV 等致命信号时，进程已经处于异常状态，
// 信号回调函数里绝对不能分配内存（malloc）、不能创建 Swift/ObjC 对象、也不能加锁，
// 否则可能再次崩溃或死锁。因此我们在 App 启动时提前把路径、设备头和面包屑写入固定 C 缓冲区，
// 崩溃瞬间只调用 POSIX 规定的 async-signal-safe 系统调用（creat/write/backtrace/fsync/close）。

private let crashSignalPathCapacity = 1024
private let crashHeaderCapacity = 512
private let crashBreadcrumbCapacity = 2048
private let crashMaxBacktraceFrames = 128

/// 预先准备好的信号日志落盘路径（以 `\0` 结尾的 C 字符串）。
private let gCrashSignalPathBuffer = UnsafeMutablePointer<CChar>.allocate(capacity: crashSignalPathCapacity)
private var gCrashSignalPathReady = false

/// 预先序列化好的设备/版本头信息（不含任何敏感信息）。
private let gCrashHeaderBuffer = UnsafeMutablePointer<CChar>.allocate(capacity: crashHeaderCapacity)
private var gCrashHeaderLength = 0

/// 双缓冲面包屑区：普通线程总是写入“非活跃槽”后再切换槽位索引，
/// 信号回调只读当前“活跃槽”，从而完全避免在信号回调里加锁。
private let gCrashBreadcrumbSlot0 = UnsafeMutablePointer<CChar>.allocate(capacity: crashBreadcrumbCapacity)
private let gCrashBreadcrumbSlot1 = UnsafeMutablePointer<CChar>.allocate(capacity: crashBreadcrumbCapacity)
private var gCrashBreadcrumbLength0 = 0
private var gCrashBreadcrumbLength1 = 0
private var gCrashBreadcrumbActiveSlot: Int32 = 0

/// 预先分配给 `backtrace` 使用的栈帧指针数组，确保信号处理回调内全程零堆内存分配。
private let gCrashBacktraceFrames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: crashMaxBacktraceFrames)

/// 记录之前已安装的 ObjC 未捕获异常处理器，写完本机日志后再透传给它。
private var gPreviousUncaughtExceptionHandler: (@convention(c) (NSException) -> Void)?

/// 供 `NSSetUncaughtExceptionHandler` 使用的当前活跃存储实例指针（安装后指向 `CrashLogStore.shared`）。
private var gInstalledCrashStore: CrashLogStore?

/// 监听的致命 POSIX 信号清单。
private let gMonitoredCrashSignals: [Int32] = [
    SIGABRT,
    SIGSEGV,
    SIGBUS,
    SIGILL,
    SIGTRAP,
    SIGFPE
]

/// 将编译期常量字符串直接写入文件描述符（不分配堆内存，属于 async-signal-safe 操作）。
private func writeStaticString(_ fd: Int32, _ text: StaticString) {
    _ = Darwin.write(fd, text.utf8Start, text.utf8CodeUnitCount)
}

/// 将信号编号映射为静态可读名称，避免在信号处理期做字符串格式化。
private func signalNameLiteral(_ sig: Int32) -> StaticString {
    switch sig {
    case SIGABRT: return "SIGABRT"
    case SIGSEGV: return "SIGSEGV"
    case SIGBUS: return "SIGBUS"
    case SIGILL: return "SIGILL"
    case SIGTRAP: return "SIGTRAP"
    case SIGFPE: return "SIGFPE"
    default: return "UNKNOWN_SIGNAL"
    }
}

/// POSIX 致命信号回调（纯 C 兼容函数，不能捕获任何 Swift 外部变量）：
/// 1. 使用预分配路径创建日志文件；
/// 2. 写出信号名、预备设备头、脱敏路由面包屑以及原生符号堆栈；
/// 3. 刷盘并关闭文件后，恢复默认信号处理并重新触发信号，让系统正常终止并同时保留系统 `.ips` 报告。
private let crashSignalHandler: @convention(c) (Int32) -> Void = { sig in
    if gCrashSignalPathReady {
        // 使用 POSIX async-signal-safe 的 creat（等价于 O_WRONLY | O_CREAT | O_TRUNC，权限 0644）。
        let fd = Darwin.creat(gCrashSignalPathBuffer, 0o644)
        if fd >= 0 {
            writeStaticString(fd, "=== English Learning Crash Report (Signal) ===\n")
            writeStaticString(fd, "Signal: ")
            writeStaticString(fd, signalNameLiteral(sig))
            writeStaticString(fd, "\n")

            if gCrashHeaderLength > 0 {
                _ = Darwin.write(fd, gCrashHeaderBuffer, gCrashHeaderLength)
            }

            writeStaticString(fd, "\n--- Route Breadcrumbs (Sanitized) ---\n")
            let slot = gCrashBreadcrumbActiveSlot
            let breadcrumbPtr = slot == 0 ? gCrashBreadcrumbSlot0 : gCrashBreadcrumbSlot1
            let breadcrumbLen = slot == 0 ? gCrashBreadcrumbLength0 : gCrashBreadcrumbLength1
            if breadcrumbLen > 0 {
                _ = Darwin.write(fd, breadcrumbPtr, breadcrumbLen)
            } else {
                writeStaticString(fd, "(none)\n")
            }

            writeStaticString(fd, "\n--- Native Backtrace ---\n")
            // 直接使用启动时预分配的指针数组采集最多 128 层调用帧，全程零堆内存分配（async-signal-safe）。
            let frameCount = backtrace(gCrashBacktraceFrames, Int32(crashMaxBacktraceFrames))
            if frameCount > 0 {
                backtrace_symbols_fd(gCrashBacktraceFrames, frameCount, fd)
            }

            _ = Darwin.fsync(fd)
            _ = Darwin.close(fd)
        }
    }

    // 恢复默认处理器并重新 raise，确保系统照常生成原生 .ips 崩溃报告且不陷入信号死循环。
    Darwin.signal(sig, SIG_DFL)
    _ = Darwin.raise(sig)
}

/// Objective-C 未捕获异常回调：先落盘结构化诊断日志，再透传给先前存在的异常处理器。
private let crashUncaughtExceptionHandler: @convention(c) (NSException) -> Void = { exception in
    gInstalledCrashStore?.handleUncaughtException(exception)
    gPreviousUncaughtExceptionHandler?(exception)
}

/// 轻量级本机崩溃日志存储（零第三方依赖）：
/// - 负责监听 ObjC 未捕获异常与 POSIX 致命信号并写入 `Application Support/CrashLogs/`；
/// - 维护固定容量（20 条）的脱敏路由面包屑环形缓冲区，严禁记录任何凭据或正文；
/// - 自动保留最近 `maxReports`（默认 10）份日志，支持合并导出与一键清空。
final class CrashLogStore: @unchecked Sendable {
    /// 应用全局共享实例，默认落在 `Application Support/CrashLogs/` 目录。
    static let shared = CrashLogStore(directory: CrashLogStore.defaultDirectoryURL())

    /// 日志存放目录。
    let directoryURL: URL
    /// 最大保留份数（超出后按时间淘汰最旧文件）。
    let maxReports: Int
    /// 面包屑环形缓冲最大条数。
    let maxBreadcrumbs: Int

    /// 保护内存态面包屑、安装状态与轮转写入的互斥锁（仅在普通线程路径使用，信号回调绝不触碰此锁）。
    private let lock = NSLock()
    /// 最近 `maxBreadcrumbs` 条脱敏路由事件。
    private var breadcrumbs: [String] = []
    /// 防止重复安装系统崩溃监听。
    private var isInstalled = false
    /// 记录最近一次导出的临时合并文件，方便 `clearAll()` 一并清理。
    private var lastExportURL: URL?

    /// 敏感词黑名单（小写比对）：任何命中这些关键词的片段都不会原样进入面包屑。
    private static let sensitiveKeywords = [
        "bearer",
        "token",
        "password",
        "passwd",
        "authorization",
        "cookie",
        "secret",
        "apikey",
        "api_key",
        "session"
    ]

    /// 构造日志存储实例；单元测试可传入临时目录，与真实 App 存储完全隔离。
    init(directory: URL, maxReports: Int = 10, maxBreadcrumbs: Int = 20) {
        self.directoryURL = directory
        self.maxReports = max(1, maxReports)
        self.maxBreadcrumbs = max(1, maxBreadcrumbs)
    }

    /// 默认存储目录：`Application Support/CrashLogs/`；若系统目录不可用则退回临时目录。
    static func defaultDirectoryURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("CrashLogs", isDirectory: true)
    }

    /// 在 App 启动时安装全局崩溃捕获（仅安装一次）。
    /// 在 `#if DEBUG` 下若检测到正在运行 XCTest 或 `--debug-seed` 截图模式，会自动跳过全局接管，
    /// 防止干扰测试运行器或 CI 截图流程。
    func install() {
        #if DEBUG
        if Self.shouldSkipGlobalInstallInDebug() {
            return
        }
        #endif

        lock.lock()
        guard !isInstalled else {
            lock.unlock()
            return
        }
        isInstalled = true
        lock.unlock()

        ensureDirectoryExists()
        pruneOverflowReports()
        prepareSignalBuffers()

        // 1. 安装 Objective-C 未捕获异常处理器，并保留原有处理器供透传。
        gInstalledCrashStore = self
        gPreviousUncaughtExceptionHandler = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler(crashUncaughtExceptionHandler)

        // 2. 安装 POSIX 致命信号处理器（SA_NODEFER 允许恢复默认后再次 raise 同信号）。
        var action = sigaction()
        action.__sigaction_u.__sa_handler = crashSignalHandler
        sigemptyset(&action.sa_mask)
        action.sa_flags = SA_NODEFER
        for sig in gMonitoredCrashSignals {
            sigaction(sig, &action, nil)
        }
    }

    /// 记录一条脱敏路由面包屑（例如 `tab:home`、`push:speaking`、`reset:home`）。
    /// 方法会先做严格脱敏与长度截断，再写入环形缓冲区，并同步更新供信号处理器只读的无锁双缓冲。
    func recordBreadcrumb(_ rawEvent: String, date: Date = Date()) {
        let sanitized = Self.sanitizeBreadcrumb(rawEvent)
        guard !sanitized.isEmpty else { return }

        let line = "[\(Self.utcTimeString(date))] \(sanitized)"

        lock.lock()
        breadcrumbs.append(line)
        if breadcrumbs.count > maxBreadcrumbs {
            breadcrumbs.removeFirst(breadcrumbs.count - maxBreadcrumbs)
        }
        let snapshot = breadcrumbs.joined(separator: "\n") + "\n"
        // 若当前实例已安装为全局存储，同步刷新信号回调专用的无锁双缓冲槽。
        if isInstalled {
            Self.updateSignalBreadcrumbBuffer(snapshot)
        }
        lock.unlock()
    }

    /// 读取当前内存中的脱敏路由面包屑副本（主要供报告拼接与单元测试校验）。
    func currentBreadcrumbs() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return breadcrumbs
    }

    /// 写入一份文本崩溃报告到磁盘，并自动执行数量轮转（保留最新 `maxReports` 份）。
    @discardableResult
    func writeReport(title: String, body: String, date: Date = Date()) -> URL? {
        ensureDirectoryExists()
        let fileURL = makeUniqueReportURL(for: date)
        let content = buildReportContent(title: title, body: body, date: date)

        do {
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
            // 写入文件修改时间，保证同秒写入或单测指定时间时排序结果完全确定。
            try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: fileURL.path)
            pruneOverflowReports()
            return fileURL
        } catch {
            return nil
        }
    }

    /// 列出本机保存的全部崩溃日志，按时间倒序（最新在前），时间相同时按文件名倒序。
    func listReports() -> [CrashLogReport] {
        let fileManager = FileManager.default
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let reports: [CrashLogReport] = urls.compactMap { url in
            guard url.pathExtension.lowercased() == "log" else { return nil }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let createdAt = values?.contentModificationDate ?? Date.distantPast
            let byteSize = values?.fileSize ?? 0
            return CrashLogReport(
                id: url.lastPathComponent,
                fileName: url.lastPathComponent,
                url: url,
                createdAt: createdAt,
                byteSize: byteSize
            )
        }

        return reports.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt > rhs.createdAt
            }
            return lhs.fileName > rhs.fileName
        }
    }

    /// 将当前所有本机崩溃日志合并写入临时 `.txt` 文件并返回其 URL，供 iOS 系统 `ShareLink` 导出。
    /// 若当前没有日志，返回 `nil`。
    func combinedExportURL() -> URL? {
        let reports = listReports()
        guard !reports.isEmpty else { return nil }

        var sections: [String] = []
        sections.append(
            """
            === English Learning Crash Log Export ===
            ExportedAtUTC: \(Self.utcISOString(Date()))
            \(Self.deviceAndAppHeader())ReportCount: \(reports.count)
            """
        )

        for (index, report) in reports.enumerated() {
            let text = (try? String(contentsOf: report.url, encoding: .utf8)) ?? "(无法读取文件内容)"
            sections.append(
                """
                ----------------------------------------
                [\(index + 1)/\(reports.count)] \(report.fileName)
                ----------------------------------------
                \(text)
                """
            )
        }

        let combined = sections.joined(separator: "\n\n") + "\n"
        // 按存储目录的唯一标识分目录存放导出文件，避免并发测试之间互相覆盖同一个临时文件。
        let exportFileName = "english-learning-crash-logs.txt"
        let exportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CrashLogExport-\(directoryURL.lastPathComponent)", isDirectory: true)
        try? FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
        let exportURL = exportDir.appendingPathComponent(exportFileName)

        do {
            try combined.write(to: exportURL, atomically: true, encoding: .utf8)
            lock.lock()
            lastExportURL = exportURL
            lock.unlock()
            return exportURL
        } catch {
            return nil
        }
    }

    /// 清空本机保存的全部崩溃日志及最近生成的临时导出文件。
    func clearAll() {
        let fileManager = FileManager.default
        for report in listReports() {
            try? fileManager.removeItem(at: report.url)
        }
        lock.lock()
        let exportURL = lastExportURL
        lastExportURL = nil
        lock.unlock()
        if let exportURL {
            try? fileManager.removeItem(at: exportURL)
        }
    }

    /// 供未捕获 ObjC 异常回调调用：将异常名称、原因与完整符号栈落盘。
    fileprivate func handleUncaughtException(_ exception: NSException) {
        let reason = exception.reason ?? "(no reason)"
        let stack = exception.callStackSymbols.joined(separator: "\n")
        let body = """
        ExceptionName: \(exception.name.rawValue)
        Reason: \(reason)

        --- Call Stack Symbols ---
        \(stack)
        """
        _ = writeReport(title: "Uncaught Objective-C Exception", body: body, date: Date())
    }

    // MARK: - 内部辅助方法

    /// 对外输入的路由事件做严格净化，确保不会混入换行、过长文本或敏感字段。
    static func sanitizeBreadcrumb(_ rawEvent: String) -> String {
        let singleLine = rawEvent
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !singleLine.isEmpty else { return "" }

        let lowered = singleLine.lowercased()
        // 只要命中敏感词（如 token、password、bearer 等）或包含邮箱特征 `@`，一律脱敏替换。
        if sensitiveKeywords.contains(where: { lowered.contains($0) }) || singleLine.contains("@") {
            return "[redacted]"
        }

        // 限制单条面包屑长度，避免意外拼入长文本正文。
        if singleLine.count > 64 {
            return String(singleLine.prefix(64))
        }
        return singleLine
    }

    /// 拼接报告正文：包含 UTC 时间、App 版本/构建号、iOS 版本、设备型号、脱敏面包屑与具体错误详情。
    private func buildReportContent(title: String, body: String, date: Date) -> String {
        let trail = currentBreadcrumbs()
        let breadcrumbSection = trail.isEmpty ? "(none)" : trail.joined(separator: "\n")
        return """
        === English Learning Crash Report (\(title)) ===
        TimestampUTC: \(Self.utcISOString(date))
        \(Self.deviceAndAppHeader())
        --- Route Breadcrumbs (Sanitized) ---
        \(breadcrumbSection)

        \(body)
        """
    }

    /// 确保日志目录存在。
    private func ensureDirectoryExists() {
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    }

    /// 删除超出 `maxReports` 上限的旧日志文件，只保留最新的若干份。
    private func pruneOverflowReports() {
        let reports = listReports()
        guard reports.count > maxReports else { return }
        let fileManager = FileManager.default
        for stale in reports.dropFirst(maxReports) {
            try? fileManager.removeItem(at: stale.url)
        }
    }

    /// 生成形如 `crash-yyyyMMdd-HHmmss.log` 的唯一文件路径；同一秒内多次写入时追加序号防覆盖。
    private func makeUniqueReportURL(for date: Date) -> URL {
        let stamp = Self.fileTimestampString(date)
        let primary = directoryURL.appendingPathComponent("crash-\(stamp).log")
        if !FileManager.default.fileExists(atPath: primary.path) {
            return primary
        }
        for index in 1...999 {
            let candidate = directoryURL.appendingPathComponent(String(format: "crash-%@-%03d.log", stamp, index))
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return directoryURL.appendingPathComponent("crash-\(stamp)-\(UUID().uuidString.prefix(8)).log")
    }

    /// 在 `install()` 阶段预填信号处理器所需的路径缓冲与设备版本头缓冲。
    private func prepareSignalBuffers() {
        let pathURL = makeUniqueReportURL(for: Date())
        let pathString = pathURL.path
        Self.writeUTF8(pathString, to: gCrashSignalPathBuffer, capacity: crashSignalPathCapacity, nullTerminate: true)
        gCrashSignalPathReady = !pathString.isEmpty

        let header = "LaunchedAtUTC: \(Self.utcISOString(Date()))\n\(Self.deviceAndAppHeader())"
        gCrashHeaderLength = Self.writeUTF8(header, to: gCrashHeaderBuffer, capacity: crashHeaderCapacity, nullTerminate: false)

        lock.lock()
        let snapshot = breadcrumbs.isEmpty ? "" : breadcrumbs.joined(separator: "\n") + "\n"
        Self.updateSignalBreadcrumbBuffer(snapshot)
        lock.unlock()
    }

    /// 写入非活跃的面包屑 C 缓冲区后切换活跃槽位，供信号处理器无锁读取。
    private static func updateSignalBreadcrumbBuffer(_ text: String) {
        let nextSlot: Int32 = gCrashBreadcrumbActiveSlot == 0 ? 1 : 0
        if nextSlot == 0 {
            gCrashBreadcrumbLength0 = writeUTF8(text, to: gCrashBreadcrumbSlot0, capacity: crashBreadcrumbCapacity, nullTerminate: false)
        } else {
            gCrashBreadcrumbLength1 = writeUTF8(text, to: gCrashBreadcrumbSlot1, capacity: crashBreadcrumbCapacity, nullTerminate: false)
        }
        gCrashBreadcrumbActiveSlot = nextSlot
    }

    /// 安全拷贝 UTF-8 字符串到预分配的 C 缓冲区，返回实际写入的字节数（不含结尾 `\0`）。
    @discardableResult
    private static func writeUTF8(
        _ text: String,
        to buffer: UnsafeMutablePointer<CChar>,
        capacity: Int,
        nullTerminate: Bool
    ) -> Int {
        guard capacity > 0 else { return 0 }
        let bytes = Array(text.utf8)
        let maxCopy = nullTerminate ? max(0, capacity - 1) : capacity
        let count = min(bytes.count, maxCopy)
        for index in 0..<count {
            buffer[index] = CChar(bitPattern: bytes[index])
        }
        if nullTerminate {
            buffer[count] = 0
        }
        return count
    }

    /// 读取 App 版本、构建号、iOS 版本与硬件设备标识（全部为线程安全、非 MainActor API）。
    private static func deviceAndAppHeader() -> String {
        let info = Bundle.main.infoDictionary
        let shortVersion = (info?["CFBundleShortVersionString"] as? String) ?? "unknown"
        let buildNumber = (info?["CFBundleVersion"] as? String) ?? "unknown"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let machine = hardwareModelIdentifier()
        return """
        AppVersion: \(shortVersion) (\(buildNumber))
        OSVersion: \(osVersion)
        DeviceModel: \(machine)
        """
    }

    /// 通过 POSIX `uname` 读取设备硬件标识（例如 `iPhone15,2` 或模拟器架构名）。
    private static func hardwareModelIdentifier() -> String {
        var systemInfo = utsname()
        guard uname(&systemInfo) == 0 else { return "unknown" }
        let mirror = Mirror(reflecting: systemInfo.machine)
        let identifier = mirror.children.reduce(into: "") { result, element in
            guard let value = element.value as? Int8, value != 0 else { return }
            result.append(Character(UnicodeScalar(UInt8(value))))
        }
        return identifier.isEmpty ? "unknown" : identifier
    }

    /// 生成 UTC ISO-8601 时间字符串，如 `2026-12-21T17:49:50Z`。
    private static func utcISOString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return formatter.string(from: date)
    }

    /// 生成用于文件名的时间戳 `yyyyMMdd-HHmmss`（UTC）。
    private static func fileTimestampString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    /// 生成用于面包屑条目的精简 UTC 时分秒 `HH:mm:ss`。
    private static func utcTimeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    #if DEBUG
    /// 判断当前是否处于 XCTest 测试宿主或 `--debug-seed` 截图启动模式，避免接管测试运行器信号。
    /// 设为模块内可见，供 `MainThreadWatchdog` 复用完全一致的测试/截图隔离判定。
    static func shouldSkipGlobalInstallInDebug() -> Bool {
        let processInfo = ProcessInfo.processInfo
        if processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return true
        }
        if NSClassFromString("XCTestCase") != nil {
            return true
        }
        if processInfo.arguments.contains("--debug-seed") {
            return true
        }
        return false
    }
    #endif
}
