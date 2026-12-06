import SwiftUI

/// 设置通过首页进入，和其他已登录页面共享根节点注入的会话对象。
@MainActor
struct SettingsView: View {
    @EnvironmentObject private var session: AuthSession

    var body: some View {
        List {
            Section {
                Text("更多设置即将推出。")
                    .foregroundStyle(Tokens.Colors.textSecondary)
            }
            Section {
                Button(role: .destructive) {
                    // 此任务不依赖页面的 .task 生命周期；登出移除视图时仍能完成本地清理。
                    Task { await session.logout() }
                } label: {
                    HStack(spacing: Tokens.Spacing.sm) {
                        if session.isSigningOut { ProgressView() }
                        Text(session.isSigningOut ? "正在退出…" : "退出登录")
                    }
                }
                .disabled(session.isSigningOut)
                .accessibilityIdentifier("settings.logout")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Tokens.Colors.background)
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SettingsView_Previews: PreviewProvider {
    @MainActor static var previews: some View {
        // 预览使用内存存储，不触碰开发者设备中的 Keychain，也不会自动请求接口。
        let store = InMemoryTokenStore()
        let session = AuthSession(tokenStore: store, service: AuthService(client: APIClient(tokenStore: store)))
        NavigationStack {
            SettingsView().environmentObject(session)
        }
    }
}
