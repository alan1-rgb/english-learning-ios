import SwiftUI

/// 设置通过首页进入；账号快照由页面模型管理，本机偏好继续观察登录会话中的原有对象。
@MainActor
struct SettingsView: View {
    @EnvironmentObject private var session: AuthSession
    @StateObject private var model: SettingsModel
    @State private var isChoosingTimezone = false

    // 首页使用原型标题，其他入口继续沿用原来的“设置”。
    private let title: String
    init(service: SettingsService, title: String = "设置") {
        self.title = title
        _model = StateObject(wrappedValue: SettingsModel(service: service))
    }

    var body: some View {
        List {
            accountSettings
            // 两个分区不共用保存按钮：修改本机偏好立即写入本机存储，不触发账号 PATCH。
            ReadingPreferenceControls(preferences: session.readingPreferences)
            Section {
                // 与课文页共用控件及账号对象，切换后立即持久化，无需保存服务端时区。
                LessonReadingPreferenceControls(preferences: session.readingPreferences)
            } header: {
                Text("阅读偏好（本机）")
            } footer: {
                Text("大字号随系统文字大小缩放。自动下一句从选中句连续播放，关闭后播放一句即停止；修改后需重新开始播放。盲听隐藏课文图文，保留播放操作。偏好按账号保存在此设备。")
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
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .task {
            // 已登录页面每次进入都读取 /me；预览的未登录会话不会访问真实 API。
            guard session.phase == .signedIn else { return }
            await model.refresh()
        }
        .sheet(isPresented: $isChoosingTimezone) {
            // 用独立弹层搜索较长的 IANA 列表，关闭弹层不会触发设置页重新加载并清掉草稿。
            SettingsTimezonePicker(identifiers: model.timezoneChoices, selection: $model.selectedTimezone)
        }
    }

    private var accountSettings: some View {
        Section {
            if let user = model.user {
                accountValue("账号", value: user.username, identifier: "settings.username")
                accountValue("当前有效时区", value: user.timezone, identifier: "settings.timezone")
                accountValue("每日新词上限", value: String(user.dailyNewLimit), identifier: "settings.dailyNewLimit")
                accountValue("设置版本", value: String(user.settingsVersion), identifier: "settings.version")
                if let notice = user.pendingNotice {
                    // pending 信息始终来自同一份服务端快照，设备时钟到点也不会自行隐藏它。
                    Text(notice)
                        .font(.footnote)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("settings.pendingTimezone")
                }
                if model.needsRefresh {
                    Text("上方为上次读取的设置，请刷新确认后再保存。")
                        .font(.footnote)
                        .foregroundStyle(Tokens.Colors.textSecondary)
                }
                Button {
                    isChoosingTimezone = true
                } label: {
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                        Text("选择账号时区")
                        Text(model.selectedTimezone)
                            .foregroundStyle(Tokens.Colors.textSecondary)
                    }
                }
                .disabled(model.isBusy || model.needsRefresh)
                .accessibilityIdentifier("settings.chooseTimezone")
                Button {
                    Task { await model.save() }
                } label: {
                    // 选择当前时区可以撤销尚未生效的变更，用按钮文案提前解释这次操作的含义。
                    Text(model.isSaving ? "正在保存…" : (
                        user.pendingTimezone != nil && model.selectedTimezone == user.timezone
                            ? "取消待生效变更" : "保存时区"
                    ))
                }
                .disabled(!model.canSave || session.isSigningOut)
                .accessibilityIdentifier("settings.saveTimezone")
            }
            if model.isBusy {
                ProgressView(model.isSaving ? "正在保存并核对账号设置…" : "正在读取账号设置…")
            }
            if model.conflictDetected {
                Text("账号设置已被其他设备修改。请核对最新设置，重新选择时区后再保存。")
                    .accessibilityIdentifier("settings.conflict")
            }
            if let message = model.errorMessage {
                Text(message).accessibilityIdentifier("settings.error")
            }
            if let message = model.statusMessage {
                Text(message).accessibilityIdentifier("settings.status")
            }
            Button("刷新账号设置") { Task { await model.refresh() } }
                .disabled(model.isBusy || session.isSigningOut)
                .accessibilityIdentifier("settings.refresh")
        } header: {
            Text("账号设置（服务端）")
        } footer: {
            Text("每日学习日期按当前有效时区计算。时区修改可能延后生效，具体时间以服务端返回为准；时间中的 Z 表示 UTC。每日新词上限由服务端管理。")
        }
    }

    /// 采用上下排列，让长 IANA 名称及大字体不会与标题挤在同一行。
    private func accountValue(_ title: String, value: String, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text(title).foregroundStyle(Tokens.Colors.textSecondary)
            Text(value).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }
}

/// 搜索只影响本地列表；选择后先更新草稿，用户点击设置页的保存按钮才会上传。
private struct SettingsTimezonePicker: View {
    let identifiers: [String]
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var matches: [String] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? identifiers : identifiers.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                if matches.isEmpty { Text("没有匹配的时区，请使用英文城市名搜索。") }
                ForEach(matches, id: \.self) { identifier in
                    Button {
                        selection = identifier
                        dismiss()
                    } label: {
                        HStack {
                            Text(identifier)
                            Spacer()
                            if selection == identifier {
                                Image(systemName: "checkmark").accessibilityHidden(true)
                            }
                        }
                    }
                    .accessibilityValue(selection == identifier ? "已选择" : "")
                }
            }
            .searchable(text: $search, prompt: "搜索时区，例如 Shanghai、Tokyo 或 UTC")
            .navigationTitle("账号时区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

/// 开关只影响下一轮朗读；当前正在播放的队列保留开始时的选择。
@MainActor
private struct ReadingPreferenceControls: View {
    @ObservedObject var preferences: TTSReadingPreferences

    var body: some View {
        Section {
            Toggle("朗读前瞻一组", isOn: $preferences.lookAhead)
                // 只替换开关外观；绑定仍写入原来的账号本机偏好，不触发账号 PATCH。
                .toggleStyle(AppToggleStyle())
                .accessibilityIdentifier("settings.ttsLookAhead")
            // 词典与这里共享账号偏好，不另建一个仅在当前查词页生效的口音开关。
            Picker("单词发音", selection: $preferences.pronunciationAccent) {
                ForEach(DictionaryAccent.allCases) { accent in
                    Text(accent.title).tag(accent)
                }
            }
            .accessibilityIdentifier("settings.pronunciationAccent")
        } header: {
            Text("本机偏好")
        } footer: {
            // 课文一组一句，聊天通常一组两句；用“组”解释同一个开关，避免让聊天用户误以为逐句请求。
            Text("开启前瞻后，第一组会等下一组开始准备再播放；正文结束时直接放行。课文逐句朗读，聊天回复按两句分组。以上偏好仅保存在此设备，按登录账号分别记忆，不会同步到服务端。")
        }
    }
}

struct SettingsView_Previews: PreviewProvider {
    @MainActor static var previews: some View {
        // 预览使用内存存储，不触碰开发者设备中的 Keychain，也不会自动请求接口。
        let store = InMemoryTokenStore()
        let client = APIClient(tokenStore: store)
        let session = AuthSession(tokenStore: store, service: AuthService(client: client))
        NavigationStack {
            SettingsView(service: SettingsService(client: client)).environmentObject(session)
        }
    }
}
