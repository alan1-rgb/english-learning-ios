import SwiftUI

/// 根页面统一负责会话路由；登录成功、登出和接口 401 都通过同一个 AuthSession 驱动。
@MainActor
struct AuthRootView: View {
    @ObservedObject var session: AuthSession
    // 与认证共用 App 创建的 APIClient，所有学习请求读取同一份 Keychain 凭据。
    let studyService: StudyService
    /// 默认共享全局显示偏好，支持在单测或预览中注入独立实例。
    @ObservedObject var displayPreferences: AppDisplayPreferences = .shared
    var notificationCenter: NotificationCenter = .default
    #if DEBUG
    /// 仅当启动参数包含 `--debug-seed` 时注入；普通启动与单测默认为 nil，不改变既有逻辑。
    var debugSeed: DebugSeedRuntime? = nil
    #endif

    var body: some View {
        Group {
            switch session.phase {
            case .restoring:
                AppStateView.loading(message: "正在恢复登录…")
                    .padding(Tokens.Spacing.lg)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .signedOut:
                LoginView(session: session)
            case .signedIn:
                // 单独用子视图直接观察 session.readingPreferences，确保设置页切换「大字号」时根容器立即刷新。
                #if DEBUG
                SignedInRootContainer(
                    session: session,
                    studyService: studyService,
                    preferences: session.readingPreferences,
                    debugSeed: debugSeed
                )
                #else
                SignedInRootContainer(
                    session: session,
                    studyService: studyService,
                    preferences: session.readingPreferences
                )
                #endif
            case .storageFailure:
                AppStateView.error(
                    symbol: "lock.trianglebadge.exclamationmark",
                    title: "安全存储暂不可用",
                    message: session.errorMessage ?? "安全存储暂不可用。",
                    actionTitle: "清除登录信息并重试",
                    isRetrying: session.isSigningOut
                ) {
                    Task { await session.retryStorageCleanup() }
                }
                .padding(Tokens.Spacing.lg)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .appPageCanvas()
        .environment(\.appThemeOverride, displayPreferences.themeOverride)
        .preferredColorScheme(displayPreferences.preferredColorScheme)
        .task { await session.restore() }
        // 网络回调可能在后台线程发出；接收后交给 MainActor 的会话对象更新 UI。
        .onReceive(notificationCenter.publisher(for: .apiUnauthorized)) { notification in
            guard let request = notification.object as? UnauthorizedRequest else { return }
            Task { await session.handleUnauthorized(request) }
        }
    }
}

/// 已登录根容器：专门观察账号的 readingPreferences，把「大字号」偏好提升到全 App 根节点统一生效。
/// 因为 AuthSession 不会自动转发子对象 readingPreferences 的变更通知，单独观察可确保开关切换即时生效。
@MainActor
private struct SignedInRootContainer: View {
    @ObservedObject var session: AuthSession
    let studyService: StudyService
    @ObservedObject var preferences: TTSReadingPreferences
    #if DEBUG
    var debugSeed: DebugSeedRuntime? = nil
    #endif

    var body: some View {
        // 将账号历史注入根页面，所有课文入口都使用同一份本机记录。
        #if DEBUG
        Group {
            if let debugSeed {
                DebugRouteHostView(runtime: debugSeed)
            } else {
                RootTabView(
                    service: studyService,
                    history: session.lessonHistory,
                    offlineCache: session.offlineCache,
                    offlineReviewQueue: session.offlineReviewQueue
                )
            }
        }
        // 身份代次变化时强制重建，旧账号的卡片与待确认答案不会显示给新账号。
        .id(session.sessionIdentifier)
        .environmentObject(session)
        // 按原型要求让「大字号」作用于全站视图；通过 LessonReadingTextSize 只抬高下限，不压低系统辅助大字号。
        .modifier(LessonReadingTextSize(largeText: preferences.largeText))
        #else
        RootTabView(
            service: studyService,
            history: session.lessonHistory,
            offlineCache: session.offlineCache,
            offlineReviewQueue: session.offlineReviewQueue
        )
            // 身份代次变化时强制重建，旧账号的卡片与待确认答案不会显示给新账号。
            .id(session.sessionIdentifier)
            .environmentObject(session)
            // 按原型要求让「大字号」作用于全站视图；通过 LessonReadingTextSize 只抬高下限，不压低系统辅助大字号。
            .modifier(LessonReadingTextSize(largeText: preferences.largeText))
        #endif
    }
}
