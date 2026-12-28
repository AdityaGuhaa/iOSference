import SwiftUI

struct ChatListView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        NavigationStack(path: $app.path) {
            list
                .navigationTitle("Chats")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { modelButton }
                }
                .safeAreaInset(edge: .bottom) { newChatButton }
                .navigationDestination(for: UUID.self) { id in
                    if let chat = app.chats.chat(id) { ChatView(chat: chat).id(id) }
                }
        }
    }

    @ViewBuilder private var list: some View {
        let history = app.chats.history
        if history.isEmpty {
            ContentUnavailableView("No Chats Yet", systemImage: "bubble.left.and.bubble.right",
                                   description: Text("Your chats are kept here, on this iPhone only."))
        } else {
            List {
                ForEach(Self.sections(history), id: \.name) { section in
                    Section(section.name) {
                        ForEach(section.chats) { chat in
                            NavigationLink(value: chat.id) { ChatRow(chat: chat) }
                                .swipeActions {
                                    Button("Delete", systemImage: "trash", role: .destructive) {
                                        withAnimation { app.delete(chat) }
                                    }
                                }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    private var modelButton: some View {
        Button { app.stage = .models } label: {
            HStack(spacing: 4) {
                Text("\(app.active?.name ?? "") \(app.active?.size ?? "")").font(.subheadline.weight(.medium))
                Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(.tertiarySystemFill), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Change model")
    }

    private var newChatButton: some View {
        Button { app.startChat() } label: { Label("New Chat", systemImage: "square.and.pencil") }
            .buttonStyle(.wide)
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)
            .background {
                LinearGradient(colors: [Color(.systemGroupedBackground).opacity(0), Color(.systemGroupedBackground)],
                               startPoint: .top, endPoint: .init(x: 0.5, y: 0.4))
                    .opacity(app.chats.history.isEmpty ? 0 : 1)
                    .ignoresSafeArea()
            }
    }

    private static func sections(_ chats: [Chat]) -> [(name: String, chats: [Chat])] {
        let calendar = Calendar.current
        let weekAgo = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: .now)) ?? .distantPast
        let names = ["Today", "Yesterday", "Previous 7 Days", "Earlier"]
        let groups = Dictionary(grouping: chats) { chat in
            calendar.isDateInToday(chat.updated) ? 0 : calendar.isDateInYesterday(chat.updated) ? 1 : chat.updated >= weekAgo ? 2 : 3
        }
        return names.indices.compactMap { i in groups[i].map { (names[i], $0) } }
    }
}

private struct ChatRow: View {
    let chat: Chat

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(chat.title).font(.headline).lineLimit(1)
                Spacer()
                Text(chat.updated, format: Calendar.current.isDateInToday(chat.updated) ? .dateTime.hour().minute() : .dateTime.day().month())
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Text(chat.preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(.vertical, 4)
    }
}
