import SwiftUI

@MainActor
struct ChatHistoryView: View {
    @StateObject private var model: ChatHistoryModel
    @Environment(\.scenePhase) private var scenePhase
    private let service: ChatService

    init(conversationId: String, service: ChatService) {
        self.service = service
        _model = StateObject(wrappedValue: ChatHistoryModel(conversationId: conversationId, service: service))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                    if let conversation = model.conversation {
                        scenarioHeader(conversation)
                        if conversation.turns.isEmpty {
                            Text("对话已创建，暂无历史消息。")
                                .foregroundStyle(Tokens.Colors.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, Tokens.Spacing.xl)
                        }
                        ForEach(conversation.turns) { turn in
                            ChatTurnView(turn: turn, model: model, service: service)
                                .id(turn.id)
                        }
                    }
                    if let message = model.errorMessage {
                        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                            Text(message)
                            Button("重试加载历史") { Task { await model.load() } }
                                .disabled(model.isLoading)
                        }
                        .padding(Tokens.Spacing.md)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
                    } else if model.conversation == nil || model.isLoading {
                        ProgressView("正在读取对话历史…")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, Tokens.Spacing.xl)
                    }
                }
                .padding(Tokens.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .refreshable { await model.load() }
            // 初次打开定位到最近一轮；没有给服务器的数组重新排序或截成 contextRounds 条。
            .onChange(of: model.conversation?.turns.last?.id) { id in
                if let id = id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle(model.conversation?.title ?? "对话历史")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Text("当前仅支持查看历史消息。")
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(Tokens.Colors.textSecondary)
                .padding(Tokens.Spacing.sm)
                .frame(maxWidth: .infinity)
                .background(Tokens.Colors.background)
        }
        .onAppear { Task { await model.load() } }
        .onDisappear { model.stopAudio() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { model.stopAudio() }
        }
    }

    private func scenarioHeader(_ conversation: ChatConversationDetail) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text(conversation.scenario)
            Text("目标：\(conversation.goal)")
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
        }
        .foregroundStyle(Tokens.Colors.textSecondary)
        .padding(Tokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
    }
}

@MainActor
private struct ChatTurnView: View {
    let turn: ChatTurn
    @ObservedObject var model: ChatHistoryModel
    let service: ChatService
    // 每轮首次呈现都折叠。这里只展示已保存的文字，不附带发送、再生成或动态纠错操作。
    @State private var showsSuggestions = false

    var body: some View {
        VStack(spacing: Tokens.Spacing.sm) {
            ChatUserBubble(message: turn.userMessage, model: model, service: service)
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    Text("AI").fontWeight(.semibold)
                        .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                        .foregroundStyle(Tokens.Colors.textSecondary)
                    Text(turn.assistantText).textSelection(.enabled)
                    if !turn.suggestions.isEmpty {
                        DisclosureGroup(isExpanded: $showsSuggestions) {
                            ChatSuggestionContent(suggestions: turn.suggestions)
                                .padding(.top, Tokens.Spacing.xs)
                        } label: {
                            Text("AI 建议")
                                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .semibold)
                        }
                        .accessibilityIdentifier("chat.suggestions.\(turn.id)")
                    }
                    // DTO 只有轮次创建时间，没有独立回复时间；两侧使用同一个原始时间，不虚构完成时间。
                    ChatBubbleTimestamp(value: turn.createdAt)
                }
                .padding(Tokens.Spacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.bubble))
                Spacer(minLength: Tokens.Spacing.xxl)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("AI 消息")
        }
    }
}

/// 这个视图只接收用户展示模型，结构上不可能把 pronunciationFeedback 放进用户气泡。
@MainActor
private struct ChatUserBubble: View {
    let message: ChatUserMessage
    @ObservedObject var model: ChatHistoryModel
    let service: ChatService

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Spacer(minLength: Tokens.Spacing.xxl)
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                ForEach(message.images) { image in
                    ChatHistoryImageView(image: image, service: service)
                }
                if let audioId = message.audioId {
                    ChatHistoryAudioButton(audioId: audioId, model: model)
                }
                if !message.text.isEmpty {
                    Text(message.text).textSelection(.enabled)
                }
                ChatBubbleTimestamp(value: message.createdAt)
            }
            .padding(Tokens.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Tokens.Colors.primary.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.bubble))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("用户消息")
    }
}

/// 时间属于气泡内部的次要内容；不再单独占据两条消息之间的时间分隔行。
private struct ChatBubbleTimestamp: View {
    let value: String

    var body: some View {
        Text(ChatTimestamp.text(value))
            .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
            .foregroundStyle(Tokens.Colors.textTertiary)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct ChatSuggestionContent: View {
    let suggestions: ChatSuggestions

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            if let language = suggestions.language {
                Text("语言建议").fontWeight(.semibold)
                Text(language)
            }
            if let pronunciation = suggestions.pronunciation {
                Text("发音建议").fontWeight(.semibold)
                Text(pronunciation)
            }
            if !suggestions.issues.isEmpty {
                Text("逐词建议").fontWeight(.semibold)
                // 相同单词可以有多条问题，用数组位置标识静态条目，不能把单词当作唯一 ID。
                ForEach(Array(suggestions.issues.enumerated()), id: \.offset) { item in
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                        Text(item.element.word).fontWeight(.semibold)
                        Text(item.element.issue)
                    }
                }
            }
        }
        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
        .foregroundStyle(Tokens.Colors.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}
