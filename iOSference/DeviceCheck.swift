#if DEBUG
import SwiftUI

/// Debug builds only. Launched from the Mac with `--check`, it drives the real app on the
/// phone, using a separate chat folder, and saves pictures of each screen to tmp/check.
@MainActor
enum DeviceCheck {
    private static let folder = URL.temporaryDirectory.appending(path: "check")

    static func runIfRequested(_ app: AppModel) async {
        if CommandLine.arguments.contains("--speed") { await speed(app) }
        guard CommandLine.arguments.contains("--check") else { return }
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = folder.appending(path: "chats")
        app.chats.use(folder: store)

        // Everything is shown in the style the phone is not using, then the last screens in its own.
        let other: UIUserInterfaceStyle = UITraitCollection.current.userInterfaceStyle == .dark ? .light : .dark
        style(other)
        await pause(1.6); shot("1-opening")
        await pause(2.4); shot("2-models")
        app.models.show(.downloading(0.42), for: "qwen3.5-2b")
        await pause(0.5); shot("3-downloading")
        app.models.show(.missing, for: "qwen3.5-2b")

        await app.open(ModelInfo.all[0])
        check(app.stage == .chats, "model opens")
        await pause(1); shot("4-no-chats")
        app.startChat()
        await pause(1.2); shot("5-new-chat")

        let first = app.chats.chats[0]
        async let answered = app.send("The locker code is 7342. Give me three short tips for remembering it, as a numbered list.", in: first)
        await pause(3); shot("6-replying")
        check(await answered, "replies")
        await pause(0.8); shot("7-replied")
        print("CHECK speed \(first.messages.last?.tokensPerSecond ?? 0)")

        app.startChat()
        await pause(1)
        let second = app.chats.chats[0]
        check(await app.send("Write one sentence about the sea.", in: second), "second chat replies")
        async let stopped = app.send("Write a long story about a lighthouse.", in: second)
        await pause(2); app.stop()
        check(await stopped && second.messages.count == 4, "stop keeps the partial reply")

        app.path = [first.id]
        let start = Date()
        check(await app.send("What is the locker code? Reply with the number only.", in: first), "old chat continues")
        check(first.messages.last?.text.contains("7342") == true, "old chat is remembered: \(first.messages.last?.text ?? "")")
        print("CHECK reopened and answered in \(Date.now.timeIntervalSince(start)) s, context \(first.contextUsed)")

        for (days, question, reply) in [(1, "Plan a weekend in Goa", "Start with a slow morning at Palolem beach, then head to the spice farms."),
                                        (4, "Rewrite my leave email", "Hi team, I'll be away on Friday and back on Monday."),
                                        (20, "What is a black hole?", "A region where gravity is so strong that light can't escape.")] {
            let chat = app.chats.newChat()
            chat.messages = [Message(role: .user, text: question), Message(role: .assistant, text: reply)]
            chat.updated = Calendar.current.date(byAdding: .day, value: -days, to: .now)!
            try? app.chats.save(chat)
        }
        app.path = []
        await pause(1.2); shot("8-chats")
        style(.unspecified)
        await pause(0.8); shot("9-chats-own-style")
        app.path = [first.id]
        await pause(1.2); shot("10-chat-own-style")
        app.stage = .models
        await pause(1.2); shot("11-models-own-style")

        let before = app.chats.history.count
        app.chats.use(folder: store)
        check(app.chats.history.count == before && before == 5, "chats are still there after reloading")
        for chat in app.chats.history { app.delete(chat) }
        app.chats.use(folder: store)
        check(app.chats.history.isEmpty, "deleted chats stay deleted")
        await checkDownload(app)
        print("CHECK done"); fflush(stdout)
        exit(0)
    }

    /// Memory and speed for each model on the phone, or only the one named in CHECK_MODEL.
    private static func speed(_ app: AppModel) async {
        app.chats.use(folder: folder.appending(path: "chats"))
        let only = ProcessInfo.processInfo.environment["CHECK_MODEL"]
        for model in ModelInfo.all where app.models.state(model.id) == .ready && (only == nil || only == model.id) {
            var start = Date()
            await app.open(model)
            check(app.active == model, "\(model.size) opens in \(Date.now.timeIntervalSince(start)) s, \(memory())")
            app.startChat()
            let chat = app.chats.chats[0]
            for question in ["Explain in two sentences why the sky is blue.",
                             String(repeating: "The river bends past the old mill where the miller counts sacks of grain. ", count: 30) + "Summarise that in one sentence."] {
                start = Date()
                let ok = await app.send(question, in: chat)
                check(ok, "\(model.size) replies in \(Date.now.timeIntervalSince(start)) s at \(chat.messages.last?.tokensPerSecond ?? 0) tokens/s, context \(chat.contextUsed), \(memory()), heat \(ProcessInfo.processInfo.thermalState.rawValue): \(chat.messages.last?.text.prefix(160) ?? "")")
            }
            app.delete(chat)
        }
        print("CHECK done"); fflush(stdout)
        exit(0)
    }

    static func memory() -> String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return "using \(info.phys_footprint >> 20) MB, \(os_proc_available_memory() >> 20) MB left"
    }

    /// Downloads a 2 KB file through the same path as a model, once correctly and once with a wrong checksum.
    private static func checkDownload(_ app: AppModel) async {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["CHECK_URL"].flatMap(URL.init(string:)), let sha = env["CHECK_SHA"], let bytes = env["CHECK_BYTES"].flatMap(Int64.init) else { return }
        for (id, hash, name) in [("check-good", sha, "good"), ("check-bad", String(repeating: "0", count: 64), "damaged")] {
            let model = ModelInfo(id: id, name: "", size: "", summary: "", source: url, fileName: "\(id).tmp", bytes: bytes, sha256: hash)
            app.models.register(model)
            app.models.download(model)
            for _ in 0..<60 {
                await pause(0.25)
                switch app.models.state(id) { case .downloading, .checking: continue; default: break }
                break
            }
            let state = app.models.state(id)
            if name == "good" { check(state == .ready, "download is accepted: \(state)") }
            else { check(state == .failed("The download was damaged. Please try again."), "wrong file is refused: \(state)") }
            app.models.remove(model)
        }
    }

    private static func check(_ ok: Bool, _ what: String) { print("\(ok ? "PASS" : "FAIL")  \(what)"); fflush(stdout) }
    private static func pause(_ seconds: Double) async {
        UIApplication.shared.isIdleTimerDisabled = true // the phone must not lock during the check
        try? await Task.sleep(for: .seconds(seconds))
    }
    private static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    }
    private static func style(_ style: UIUserInterfaceStyle) { window?.overrideUserInterfaceStyle = style }

    private static func shot(_ name: String) {
        guard let window else { print("FAIL  no window for \(name)"); return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.5
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        try? image.pngData()?.write(to: folder.appending(path: "\(name).png"))
    }
}
#endif
