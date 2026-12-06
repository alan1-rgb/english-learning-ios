import SwiftUI

/// 根页面统一负责会话路由；登录成功、登出和接口 401 都通过同一个 AuthSession 驱动。
@MainActor
struct AuthRootView: View {
    @ObservedObject var session: AuthSession
    var notificationCenter: NotificationCenter = .default

    var body: some View {
        Group {
            switch session.phase {
            case .restoring:
                ProgressView("正在恢复登录…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .signedOut:
                LoginView(session: session)
            case .signedIn:
                RootTabView()
                    .environmentObject(session)
            case .storageFailure:
                VStack(spacing: Tokens.Spacing.lg) {
                    Text(session.errorMessage ?? "安全存储暂不可用。")
                        .multilineTextAlignment(.center)
                    Button("清除登录信息并重试") {
                        Task { await session.retryStorageCleanup() }
                    }
                    .disabled(session.isSigningOut)
                }
                .padding(Tokens.Spacing.xl)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Tokens.Colors.background)
        .task { await session.restore() }
        // 网络回调可能在后台线程发出；接收后交给 MainActor 的会话对象更新 UI。
        .onReceive(notificationCenter.publisher(for: .apiUnauthorized)) { notification in
            guard let request = notification.object as? UnauthorizedRequest else { return }
            Task { await session.handleUnauthorized(request) }
        }
    }
}
