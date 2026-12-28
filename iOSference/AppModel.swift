import Foundation
import Observation
import UIKit

/// Holds the chosen model and decides which chat it is working on. The engine remembers one
/// chat at a time, so work is queued and switching chats saves one memory and loads another.
@MainActor
@Observable
final class AppModel {
    enum Stage { case splash, models, chats }

    var stage = Stage.splash
    var path: [UUID] = []
    var errorText: String?
    private(set) var active: ModelInfo?
    private(set) var isLoading = false
    /// The chat that is being answered.
    private(set) var replying: UUID?

    let models = ModelStore()
    let chats = ChatStore()

    @ObservationIgnored private var llm: LLM?
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var loaded: UUID? // the chat in the engine's memory
    @ObservationIgnored private var wanted: UUID? // the chat on screen
    @ObservationIgnored private var hasUnsavedMemory = false
    @ObservationIgnored private var stopRequested = false
    @ObservationIgnored private let memoryFolder = URL.cachesDirectory.appending(path: "Memory")

    // MARK: Model

    func open(_ model: ModelInfo) async {
        guard !isLoading else { return }
        if active == model { stage = .chats; return }
        isLoading = true
        defer { isLoading = false }
        interrupt()
        await queue?.value
        await saveMemory()
        loaded = nil
        active = nil
        llm = nil // frees the previous model first, because both would not fit in memory
        do {
            llm = try await LLM.load(path: model.file.path)
            active = model
            UserDefaults.standard.set(model.id, forKey: "model")
            stage = .chats
        } catch {
            errorText = error.localizedDescription
        }
    }

    func remove(_ model: ModelInfo) async {
        if active == model {
            interrupt()
            await queue?.value
            loaded = nil
            active = nil
            llm = nil
        }
        models.remove(model)
    }

    // MARK: Chats

    func startChat() { path = [chats.newChat().id] }

    func delete(_ chat: Chat) {
        if loaded == chat.id || replying == chat.id {
            interrupt()
            loaded = nil
        }
        chats.delete(chat)
        removeMemory(of: chat.id)
    }

    /// Gets the model ready for a chat as soon as it is on screen.
    func prepare(_ chat: Chat) {
        wanted = chat.id
        guard loaded != chat.id, replying != chat.id else { return }
        interrupt()
        enqueue { [self] in
            guard wanted == chat.id else { return }
            await load(chat, turns: chat.turns)
            await llm?.warm()
        }
    }

    /// Returns false if nothing was answered, in which case the message is not kept.
    func send(_ text: String, in chat: Chat) async -> Bool {
        if loaded != chat.id, wanted != chat.id { interrupt() }
        stopRequested = false
        let turns = chat.turns
        chat.messages += [Message(role: .user, text: text), Message(role: .assistant, text: "")]
        chat.updated = .now
        replying = chat.id
        UIApplication.shared.isIdleTimerDisabled = true

        let previous = queue
        let work = Task { () -> Bool in
            await previous?.value
            let answered = await answer(text, in: chat, turns: turns)
            replying = nil
            UIApplication.shared.isIdleTimerDisabled = false
            return answered
        }
        queue = Task {
            if await work.value { await llm?.warm() }
        }
        return await work.value
    }

    func stop() {
        stopRequested = true
        llm?.stop()
    }

    func enteredBackground() {
        let task = UIApplication.shared.beginBackgroundTask()
        if let id = replying, let chat = chats.chat(id) { try? chats.save(chat) }
        Task {
            if replying == nil {
                await queue?.value
                await saveMemory()
            }
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    // MARK: Engine

    private func answer(_ text: String, in chat: Chat, turns: [LLM.Turn]) async -> Bool {
        var failure: String?
        if let llm, !stopRequested {
            if loaded != chat.id { await load(chat, turns: turns) }
            do {
                for try await event in llm.send(text) {
                    switch event {
                    case .text(let piece):
                        chat.messages[chat.messages.count - 1].text += piece
                    case .done(let stats) where stats.gen_tokens > 0:
                        chat.messages[chat.messages.count - 1].tokensPerSecond = Double(stats.gen_tokens) * 1000 / max(stats.gen_ms, 1)
                        chat.contextUsed = Int(stats.context_used)
                    case .done:
                        if !stopRequested { failure = LLM.Failure.generation.localizedDescription }
                    }
                }
            } catch {
                failure = error.localizedDescription
            }
        }
        errorText = failure ?? errorText
        guard chat.messages.last?.text.isEmpty == false else {
            chat.messages.removeLast(2)
            return false
        }
        guard chats.chat(chat.id) != nil else { return true } // deleted while it was being answered
        hasUnsavedMemory = true
        do { try chats.save(chat) } catch { errorText = "This chat couldn't be saved. Your iPhone may be out of space." }
        return true
    }

    private func load(_ chat: Chat, turns: [LLM.Turn]) async {
        guard let llm, let active else { return }
        await saveMemory()
        await llm.restore(turns, savedAt: memoryFile(chat.id, active, turns.count))
        loaded = chat.id
        hasUnsavedMemory = false
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = queue
        queue = Task {
            await previous?.value
            await work()
        }
    }

    private func interrupt() {
        stopRequested = true
        llm?.stop()
    }

    // MARK: Saved memory. A cache that makes old chats open quickly; the messages are enough without it.

    private func saveMemory() async {
        guard hasUnsavedMemory, let llm, let active, let id = loaded, let chat = chats.chat(id) else { return }
        try? FileManager.default.createDirectory(at: memoryFolder, withIntermediateDirectories: true)
        let file = memoryFile(id, active, chat.turns.count)
        removeMemory(of: id)
        guard await llm.save(to: file) else { return }
        hasUnsavedMemory = false
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: file.path)
        for old in memoryFiles().dropFirst(5) { try? FileManager.default.removeItem(at: old) }
    }

    private func memoryFile(_ id: UUID, _ model: ModelInfo, _ turns: Int) -> URL {
        memoryFolder.appending(path: "\(id.uuidString)-\(model.id)-\(turns).state")
    }

    private func memoryFiles() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: memoryFolder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        return files.sorted { date($0) > date($1) }
    }

    private func removeMemory(of id: UUID) {
        for file in memoryFiles() where file.lastPathComponent.hasPrefix(id.uuidString) { try? FileManager.default.removeItem(at: file) }
    }
}
