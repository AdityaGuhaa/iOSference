import SwiftUI

struct ChatView: View {
    @Environment(AppModel.self) private var app
    let chat: Chat
    @State private var draft = ""
    @FocusState private var typing: Bool

    private var isReplying: Bool { app.replying == chat.id }
    private var text: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        messages
            .safeAreaInset(edge: .bottom) { composer }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { heading }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New Chat", systemImage: "square.and.pencil") { app.startChat() }
                        .disabled(chat.messages.isEmpty)
                }
            }
            .task { app.prepare(chat) }
            .sensoryFeedback(.impact(weight: .light), trigger: isReplying)
    }

    private var heading: some View {
        VStack(spacing: 1) {
            Text(chat.title).font(.headline).lineLimit(1)
            Text(chat.contextUsed == 0 ? "\(app.active?.name ?? "") \(app.active?.size ?? "")"
                 : "\(chat.contextUsed.formatted()) of \(Int(LLM.context).formatted()) tokens")
                .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
        }
        .frame(maxWidth: 220)
    }

    @ViewBuilder private var messages: some View {
        if chat.messages.isEmpty {
            VStack(spacing: 28) {
                Image(.logo).resizable().scaledToFit().frame(width: 84).accessibilityHidden(true)
                Text("How can I help?").font(.title2.bold())
                VStack(spacing: 10) {
                    ForEach(["Rewrite this to sound friendlier: ", "Explain in simple words: ", "Give me five ideas for "], id: \.self) { start in
                        Button { draft = start; typing = true } label: {
                            Text(start.trimmingCharacters(in: .init(charactersIn: ": ")) + "…")
                                .font(.subheadline)
                                .padding(.horizontal, 16).padding(.vertical, 10)
                                .background(Color(.secondarySystemBackground), in: .capsule)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .onTapGesture { typing = false }
        } else {
            ScrollView {
                LazyVStack(spacing: 20) {
                    ForEach(chat.messages) { message in
                        MessageRow(message: message, isLast: message.id == chat.messages.last?.id, isReplying: isReplying)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
            .startsAtLatestMessage()
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField("Message", text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .focused($typing)
                .padding(.leading, 18)
                .padding(.vertical, 12)
            Button(isReplying ? "Stop" : "Send", systemImage: isReplying ? "stop.fill" : "arrow.up") {
                isReplying ? app.stop() : send()
            }
            .labelStyle(.iconOnly)
            .font(.system(size: isReplying ? 14 : 17, weight: .bold))
            .contentTransition(.symbolEffect(.replace))
            .foregroundStyle(Color(.systemBackground))
            .frame(width: 34, height: 34)
            .background(.primary, in: .circle)
            .opacity(isReplying || !text.isEmpty ? 1 : 0.25)
            .disabled(!isReplying && (text.isEmpty || app.replying != nil))
            .padding(6)
        }
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 24, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color(.separator).opacity(0.5), lineWidth: 0.5) }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
    }

    private func send() {
        let message = text
        draft = ""
        Task {
            if await !app.send(message, in: chat), draft.isEmpty { draft = message }
        }
    }
}

private extension View {
    /// Opens at the newest message and follows a reply as it grows.
    @ViewBuilder func startsAtLatestMessage() -> some View {
        if #available(iOS 18, *) {
            defaultScrollAnchor(.bottom, for: .initialOffset).defaultScrollAnchor(.bottom, for: .sizeChanges)
        } else {
            defaultScrollAnchor(.bottom)
        }
    }
}

private struct MessageRow: View {
    let message: Message
    let isLast: Bool
    let isReplying: Bool

    var body: some View {
        Group {
            if message.role == .user {
                Text(message.text)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .foregroundStyle(Color(.systemBackground))
                    .background(.primary, in: .rect(cornerRadius: 20, style: .continuous))
                    .contentShape(.contextMenuPreview, .rect(cornerRadius: 20, style: .continuous))
                    .contextMenu { copy }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.leading, 56)
            } else if message.text.isEmpty {
                WaitingView().frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    MarkdownText(message.text)
                    if isLast, !isReplying, let speed = message.tokensPerSecond {
                        Text("\(speed.formatted(.number.precision(.fractionLength(1)))) tokens per second")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .contextMenu { copy }
            }
        }
    }

    private var copy: some View {
        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
    }
}

/// Shown until the first word arrives. Long chats have to be read first, so it says so.
private struct WaitingView: View {
    @State private var isSlow = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "ellipsis")
                .font(.title2.weight(.bold))
                .symbolEffect(.variableColor.iterative)
            if isSlow { Text("Reading the conversation…").font(.subheadline).transition(.opacity) }
        }
        .foregroundStyle(.secondary)
        .frame(height: 24)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Thinking")
        .task {
            try? await Task.sleep(for: .seconds(4))
            withAnimation { isSlow = true }
        }
    }
}
