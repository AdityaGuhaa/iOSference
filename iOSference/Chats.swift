import Foundation
import Observation

struct Message: Identifiable, Codable {
    enum Role: String, Codable { case user, assistant }
    var id = UUID()
    let role: Role
    var text: String
    var tokensPerSecond: Double?
}

@Observable
final class Chat: Identifiable {
    let id: UUID
    var updated: Date
    var messages: [Message]
    var contextUsed: Int

    init(id: UUID = UUID(), updated: Date = .now, messages: [Message] = [], contextUsed: Int = 0) {
        self.id = id
        self.updated = updated
        self.messages = messages
        self.contextUsed = contextUsed
    }

    var title: String {
        guard let first = messages.first?.text else { return "New Chat" }
        return String(first.split(whereSeparator: \.isNewline).first ?? "New Chat")
    }

    var preview: String {
        (messages.last?.text ?? "").replacing(/[*#`]+/, with: "").replacing(/\s+/, with: " ")
    }

    var turns: [LLM.Turn] {
        stride(from: 0, to: messages.count - 1, by: 2).map { .init(message: messages[$0].text, reply: messages[$0 + 1].text) }
    }
}

/// Keeps every chat in its own file on this iPhone. Chats are encrypted while the phone is
/// locked and are left out of iCloud and computer backups.
@MainActor
@Observable
final class ChatStore {
    private struct Saved: Codable { let id: UUID, updated: Date, messages: [Message], contextUsed: Int }

    private(set) var chats: [Chat] = []
    @ObservationIgnored private var folder: URL

    init(folder: URL = .applicationSupportDirectory.appending(path: "Chats")) {
        self.folder = folder
        load()
    }

    func use(folder: URL) {
        self.folder = folder
        load()
    }

    private func load() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        folder.excludeFromBackup()
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        chats = files.filter { $0.pathExtension == "json" }.compactMap { file in
            guard let data = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Saved.self, from: data) else { return nil }
            return Chat(id: s.id, updated: s.updated, messages: s.messages, contextUsed: s.contextUsed)
        }
        .sorted { $0.updated > $1.updated }
    }

    /// Chats with something in them, newest first.
    var history: [Chat] { chats.filter { !$0.messages.isEmpty }.sorted { $0.updated > $1.updated } }

    func chat(_ id: UUID) -> Chat? { chats.first { $0.id == id } }

    func newChat() -> Chat {
        chats.removeAll { $0.messages.isEmpty }
        let chat = Chat()
        chats.insert(chat, at: 0)
        return chat
    }

    func save(_ chat: Chat) throws {
        let saved = Saved(id: chat.id, updated: chat.updated, messages: chat.messages, contextUsed: chat.contextUsed)
        try JSONEncoder().encode(saved).write(to: file(chat.id), options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    func delete(_ chat: Chat) {
        try? FileManager.default.removeItem(at: file(chat.id))
        chats.removeAll { $0.id == chat.id }
    }

    private func file(_ id: UUID) -> URL { folder.appending(path: "\(id.uuidString).json") }
}

extension URL {
    func excludeFromBackup() {
        var url = self, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
