import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    @Bindable var chat: ChatModel
    @State private var draft = ""
    @State private var importing = false
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("iOSference")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    Button("New chat", systemImage: "square.and.pencil", action: chat.newChat)
                        .disabled(chat.phase != .ready || chat.messages.isEmpty)
                }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "gguf") ?? .data, .data]) { result in
            if case .success(let url) = result { Task { await chat.importModel(from: url) } }
        }
        .alert("Couldn't reply", isPresented: Binding(get: { chat.errorText != nil }, set: { if !$0 { chat.errorText = nil } })) {
            Button("OK") {}
        } message: {
            Text(chat.errorText ?? "")
        }
    }

    @ViewBuilder private var content: some View {
        switch chat.phase {
        case .loading:
            ProgressView("Loading model…")
        case .noModel:
            ContentUnavailableView {
                Label("No model yet", systemImage: "shippingbox")
            } description: {
                Text("Choose a .gguf file, or copy one into this app from Finder on your Mac.")
            } actions: {
                Button("Choose file") { importing = true }.buttonStyle(.borderedProminent)
                Button("Check again") { Task { await chat.loadModel() } }
            }
        case .failed(let reason):
            ContentUnavailableView {
                Label("Couldn't load the model", systemImage: "exclamationmark.triangle")
            } description: {
                Text(reason)
            } actions: {
                Button("Try again") { Task { await chat.loadModel() } }.buttonStyle(.borderedProminent)
            }
        case .ready, .replying:
            conversation.safeAreaInset(edge: .bottom) { composer }
        }
    }

    private var conversation: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                ForEach(chat.messages) { MessageRow(message: $0) }
            }
            .padding()
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if chat.messages.isEmpty {
                ContentUnavailableView("Ask anything", systemImage: "bubble.left.and.text.bubble.right",
                                       description: Text("\(chat.modelName) runs on this phone, with no internet needed."))
            }
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Message", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .focused($typing)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 20))
            if chat.phase == .replying {
                Button("Stop", systemImage: "stop.circle.fill", action: chat.stop)
                    .labelStyle(.iconOnly).font(.system(size: 34))
            } else {
                Button("Send", systemImage: "arrow.up.circle.fill", action: send)
                    .labelStyle(.iconOnly).font(.system(size: 34))
                    .disabled(trimmed.isEmpty)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send() {
        let text = trimmed
        draft = ""
        Task { await chat.send(text) }
    }
}

private struct MessageRow: View {
    let message: Message

    var body: some View {
        if message.role == .user {
            Text(message.text)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .foregroundStyle(.white)
                .background(Color.accentColor, in: .rect(cornerRadius: 18))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 48)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                if message.text.isEmpty && message.speed == nil {
                    ProgressView()
                } else {
                    Text(formatted).textSelection(.enabled)
                }
                if let speed = message.speed {
                    Text(speed).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var formatted: AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: message.text, options: options)) ?? AttributedString(message.text)
    }
}
