import PhotosUI
import SwiftUI

struct ChatView: View {
    @Environment(AppModel.self) private var app
    let chat: Chat
    @State private var draft = ""
    @State private var attachments: [DraftAttachment] = []
    @State private var preparing = 0
    @State private var picker: Picker?
    @State private var photos: [PhotosPickerItem] = []
    @FocusState private var typing: Bool

    private enum Picker: Identifiable { case photos, camera, files, vision; var id: Self { self } }
    private static let maxAttachments = 3

    private var canSend: Bool { preparing == 0 && !(text.isEmpty && attachments.isEmpty) }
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
            .photosPicker(isPresented: showing(.photos), selection: $photos, maxSelectionCount: Self.maxAttachments - attachments.count, matching: .images)
            .onChange(of: photos) { _, items in
                photos = []
                for item in items {
                    add { try DraftAttachment.image(try await item.loadTransferable(type: Data.self) ?? Data(), name: "Photo") }
                }
            }
            .fileImporter(isPresented: showing(.files), allowedContentTypes: DocumentText.types, allowsMultipleSelection: true) { result in
                for url in ((try? result.get()) ?? []).prefix(Self.maxAttachments - attachments.count) { add { try DraftAttachment.file(url) } }
            }
            .fullScreenCover(isPresented: showing(.camera)) {
                CameraView { data in add { try DraftAttachment.image(data, name: "Photo") } }.ignoresSafeArea()
            }
            .sheet(isPresented: showing(.vision)) { VisionSheet() }
            #if DEBUG
            .onAppear {
                attachments = DeviceCheck.drafts
                if DeviceCheck.offersVision { picker = .vision }
            }
            #endif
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
                        MessageRow(chat: chat, message: message, isLast: message.id == chat.messages.last?.id, isReplying: isReplying)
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
        HStack(alignment: .bottom, spacing: 8) {
            attachButton
            VStack(alignment: .leading, spacing: 0) {
                if !attachments.isEmpty || preparing > 0 { drafts }
                HStack(alignment: .bottom, spacing: 6) {
                    TextField("Message", text: $draft, axis: .vertical)
                        .lineLimit(1...6)
                        .focused($typing)
                        .padding(.leading, 18)
                        .padding(.vertical, 12)
                    sendButton
                }
            }
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 24, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color(.separator).opacity(0.5), lineWidth: 0.5) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
        .animation(.smooth(duration: 0.25), value: attachments.count + preparing)
    }

    private var attachButton: some View {
        Menu {
            Button("Files", systemImage: "folder") { picker = .files }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("Camera", systemImage: "camera") { picker = app.canSeeImages ? .camera : .vision }
            }
            Button("Photos", systemImage: "photo.on.rectangle") { picker = app.canSeeImages ? .photos : .vision }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 46, height: 46)
                .background(Color(.secondarySystemBackground), in: .circle)
        }
        .accessibilityLabel("Add a photo or document")
        .disabled(attachments.count + preparing >= Self.maxAttachments)
    }

    private var sendButton: some View {
        Button(isReplying ? "Stop" : "Send", systemImage: isReplying ? "stop.fill" : "arrow.up") {
            isReplying ? app.stop() : send()
        }
        .labelStyle(.iconOnly)
        .font(.system(size: isReplying ? 14 : 17, weight: .bold))
        .contentTransition(.symbolEffect(.replace))
        .foregroundStyle(Color(.systemBackground))
        .frame(width: 34, height: 34)
        .background(.primary, in: .circle)
        .opacity(isReplying || canSend ? 1 : 0.25)
        .disabled(!isReplying && (!canSend || app.replying != nil))
        .padding(6)
    }

    private var drafts: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(attachments) { item in
                    Group {
                        switch item.content {
                        case .image(let jpeg): AttachmentImage(source: .data(jpeg)).frame(width: 64, height: 64).clipShape(.rect(cornerRadius: 14, style: .continuous))
                        case .document: DocumentChip(name: item.name, note: nil, isRemovable: true)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        Button("Remove", systemImage: "xmark.circle.fill") { attachments.removeAll { $0.id == item.id } }
                            .labelStyle(.iconOnly)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Color(.systemBackground), .primary)
                            .padding(4)
                            .contentShape(.rect)
                    }
                }
                if preparing > 0 { ProgressView().frame(width: 64, height: 64) }
            }
            .padding([.top, .horizontal], 10)
        }
    }

    private func showing(_ which: Picker) -> Binding<Bool> {
        Binding(get: { picker == which }, set: { if !$0, picker == which { picker = nil } })
    }

    /// Prepares an attachment away from the main thread, because scans and large files take a while.
    private func add(_ make: @escaping @Sendable () async throws -> DraftAttachment) {
        preparing += 1
        Task {
            do { attachments.append(try await Task.detached(operation: make).value) } catch { app.errorText = error.localizedDescription }
            preparing -= 1
        }
    }

    private func send() {
        let sent = attachments
        let hasDocument = sent.contains { if case .document = $0.content { true } else { false } }
        let message = !text.isEmpty ? text : hasDocument ? "Summarise this document." : "Describe this picture."
        draft = ""
        attachments = []
        Task {
            if await !app.send(message, with: sent, in: chat) {
                if draft.isEmpty { draft = message }
                if attachments.isEmpty { attachments = sent }
            }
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
    @Environment(AppModel.self) private var app
    let chat: Chat
    let message: Message
    let isLast: Bool
    let isReplying: Bool

    var body: some View {
        Group {
            if message.role == .user {
                VStack(alignment: .trailing, spacing: 8) {
                    ForEach(message.attachments ?? []) { item in
                        if item.kind == .image {
                            AttachmentImage(source: .file(app.chats.imageFile(item, in: chat)))
                                .frame(width: 200, height: 200)
                                .clipShape(.rect(cornerRadius: 20, style: .continuous))
                        } else {
                            DocumentChip(name: item.name, note: item.portion.map { "Only the first \(max(1, Int($0 * 100)))% fits" })
                        }
                    }
                    Text(message.text)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .foregroundStyle(Color(.systemBackground))
                        .background(.primary, in: .rect(cornerRadius: 20, style: .continuous))
                        .contentShape(.contextMenuPreview, .rect(cornerRadius: 20, style: .continuous))
                        .contextMenu { copy }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 56)
            } else if message.text.isEmpty {
                WaitingView(hasImage: hasImage).frame(maxWidth: .infinity, alignment: .leading)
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

    /// Whether the message being answered came with a picture.
    private var hasImage: Bool { chat.messages.dropLast().last?.attachments?.contains { $0.kind == .image } == true }

    private var copy: some View {
        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
    }
}

/// Shown until the first word arrives. Pictures, documents and long chats take a while to read.
private struct WaitingView: View {
    @Environment(AppModel.self) private var app
    let hasImage: Bool
    @State private var status: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "ellipsis")
                .font(.title2.weight(.bold))
                .symbolEffect(.variableColor.iterative)
            if let status { Text(status).font(.subheadline).monospacedDigit().contentTransition(.numericText()).transition(.opacity) }
        }
        .foregroundStyle(.secondary)
        .frame(height: 24)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status ?? "Thinking")
        .task {
            try? await Task.sleep(for: .seconds(1.5))
            while !Task.isCancelled {
                let progress = app.readingProgress
                withAnimation { status = hasImage ? "Looking…" : progress < 1 ? "Reading… \(Int(progress * 100))%" : "Thinking…" }
                try? await Task.sleep(for: .seconds(0.5))
            }
        }
    }
}
