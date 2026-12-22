import SwiftUI

/// @main 指定 App 的唯一入口；WindowGroup 负责创建系统窗口并显示根页面。
@main
@MainActor
struct EnglishLearningApp: App {
    @StateObject private var session: AuthSession
    /// 全局观察本机深色模式偏好：未手动切换时为 nil（跟随系统），切换后立刻驱动整个窗口的明暗外观。
    @ObservedObject private var displayPreferences: AppDisplayPreferences
    // 服务是轻量值类型；底层仍复用同一个 URLSession 和 KeychainTokenStore。
    private let studyService: StudyService
    #if DEBUG
    /// 仅当启动参数显式包含 `--debug-seed` 时才创建并强持有隔离运行时；普通启动与 Release 为零残留。
    private let debugSeed: DebugSeedRuntime?
    #endif

    init() {
        #if DEBUG
        if let launch = DebugSeedLaunch.current {
            let runtime = DebugSeedRuntime(launch: launch)
            self.debugSeed = runtime
            _displayPreferences = ObservedObject(wrappedValue: runtime.displayPreferences)
            self.studyService = runtime.studyService
            _session = StateObject(wrappedValue: runtime.authSession)
            return
        }
        self.debugSeed = nil
        #endif
        // 生产及普通调试启动时挂载轻量崩溃日志存储与前台主线程挂死看门狗（测试宿主与 --debug-seed 模式会自动跳过）。
        CrashLogStore.shared.install()
        MainThreadWatchdog.shared.start()
        // 生产环境只创建一份 Keychain 存储，登录写入和后续 Bearer 读取使用同一个实例。
        _displayPreferences = ObservedObject(wrappedValue: .shared)
        let tokenStore = KeychainTokenStore()
        let client = APIClient(tokenStore: tokenStore)
        studyService = StudyService(client: client)
        _session = StateObject(wrappedValue: AuthSession(tokenStore: tokenStore, service: AuthService(client: client)))
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            AuthRootView(
                session: session,
                studyService: studyService,
                displayPreferences: displayPreferences,
                debugSeed: debugSeed
            )
            // 统一使用 Speaker 颜色和 English Tree 进度/加载形态，覆盖登录及各业务页面。
            // 按钮内若使用主色背景，可在局部显式选择 onPrimary，避免加载圈与底色重合。
            .tint(Tokens.Colors.primary)
            .progressViewStyle(AppProgressViewStyle())
            // 在应用窗口根节点挂载本机深色模式偏好，使导航栏、弹层与全部子页面同步响应。
            .preferredColorScheme(displayPreferences.preferredColorScheme)
            #else
            AuthRootView(session: session, studyService: studyService, displayPreferences: displayPreferences)
                // 统一使用 Speaker 颜色和 English Tree 进度/加载形态，覆盖登录及各业务页面。
                // 按钮内若使用主色背景，可在局部显式选择 onPrimary，避免加载圈与底色重合。
                .tint(Tokens.Colors.primary)
                .progressViewStyle(AppProgressViewStyle())
                // 在应用窗口根节点挂载本机深色模式偏好，使导航栏、弹层与全部子页面同步响应。
                .preferredColorScheme(displayPreferences.preferredColorScheme)
            #endif
        }
    }
}
