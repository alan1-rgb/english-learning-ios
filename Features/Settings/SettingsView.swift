import SwiftUI

/// 设置通过首页进入，和其他已登录页面共享根节点注入的会话对象。
@MainActor
struct SettingsView: View {
    @EnvironmentObject private var session: AuthSession

    var body: some View {
        List {
            // 子视图直接观察偏好对象，开关改变时不依赖 AuthSession 再发布一次状态。
            ReadingPreferenceControls(preferences: session.readingPreferences)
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

/// 开关只影响下一轮朗读；当前正在播放的队列保留开始时的选择。
@MainActor
private struct ReadingPreferenceControls: View {
    @ObservedObject var preferences: TTSReadingPreferences

    var body: some View {
        Section {
            Toggle("朗读前瞻一组", isOn: $preferences.lookAhead)
                .accessibilityIdentifier("settings.ttsLookAhead")
            // 词典与这里共享账号偏好，不另建一个仅在当前查词页生效的口音开关。
            Picker("单词发音", selection: $preferences.pronunciationAccent) {
                ForEach(DictionaryAccent.allCases) { accent in
                    Text(accent.title).tag(accent)
                }
            }
            .accessibilityIdentifier("settings.pronunciationAccent")
        } header: {
            Text("朗读")
        } footer: {
            // 课文一组一句，聊天通常一组两句；用“组”解释同一个开关，避免让聊天用户误以为逐句请求。
            Text("开启后，第一组会等下一组开始准备再播放；正文结束时直接放行。课文逐句朗读，聊天回复按两句分组。设置保存在此设备，按登录账号分别记忆。")
        }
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
