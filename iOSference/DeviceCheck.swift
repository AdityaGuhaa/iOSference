#if DEBUG
import SwiftUI

/// Debug builds only. Launched from the Mac with `--check`, it drives the real app on the
/// phone, using a separate chat folder, and saves pictures of each screen to tmp/check.
/// Needs SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG. CHECK_CPU keeps the model off the GPU.
@MainActor
enum DeviceCheck {
    private static let folder = URL.temporaryDirectory.appending(path: "check")

    /// What the next chat that opens shows in its composer.
    static var drafts: [DraftAttachment] = []
    static var offersVision = false

    static func runIfRequested(_ app: AppModel) async {
        if CommandLine.arguments.contains("--speed") { await speed(app) }
        if CommandLine.arguments.contains("--leave") { await leave(app) }
        if CommandLine.arguments.contains("--attachments") { await attachments(app) }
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
        for model in ModelInfo.all where app.models.state(model.weights.id) == .ready && (only == nil || only == model.id) {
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

    /// Writes a long reply while the Mac opens another app on the phone and then comes back.
    /// CHECK_NO_PAUSE shows what iOS does to the GPU work otherwise.
    private static func leave(_ app: AppModel) async {
        app.chats.use(folder: folder.appending(path: "chats"))
        await app.open(ModelInfo.all[0])
        app.startChat()
        let chat = app.chats.chats[0]
        let watch = Task {
            while !Task.isCancelled {
                print("CHECK \(Date.now.formatted(date: .omitted, time: .standard)) \(UIApplication.shared.applicationState == .background ? "away" : "open"), \(chat.messages.last?.text.count ?? 0) characters"); fflush(stdout)
                await pause(1)
            }
        }
        let ok = await app.send("Write a long story about a lighthouse keeper, in at least ten paragraphs.", in: chat)
        watch.cancel()
        check(ok && app.errorText == nil, "finishes the reply: \(chat.messages.last?.text.count ?? 0) characters at \(chat.messages.last?.tokensPerSecond ?? 0) tokens/s, error \(app.errorText ?? "none")")
        app.errorText = nil
        let again = await app.send("What is the capital of France? One word.", in: chat)
        check(again && chat.messages.last?.text.contains("Paris") == true, "replies afterwards: \(chat.messages.last?.text.prefix(80) ?? ""), error \(app.errorText ?? "none")")
        for chat in app.chats.history { app.delete(chat) }
        print("CHECK done"); fflush(stdout)
        exit(0)
    }

    /// Sends the files in tmp/input through the same steps as the + button, with the model in CHECK_MODEL.
    private static func attachments(_ app: AppModel) async {
        let input = URL.temporaryDirectory.appending(path: "input")
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        app.chats.use(folder: folder.appending(path: "chats"))
        let only = ProcessInfo.processInfo.environment["CHECK_MODEL"]
        let model = ModelInfo.all.first { $0.id == only } ?? ModelInfo.all[0]
        await app.open(model)
        check(app.canSeeImages, "\(model.size) has image support")

        func ask(_ file: String, _ question: String, expect: String, then follow: (String, String)? = nil, shot name: String? = nil) async {
            do {
                var start = Date()
                let url = input.appending(path: file)
                let draft = try await Task.detached { try DraftAttachment.file(url) }.value
                let prepared = Date.now.timeIntervalSince(start)
                app.startChat()
                await pause(0.6)
                let chat = app.chats.chats[0]
                start = Date()
                async let sent = app.send(question, with: [draft], in: chat)
                await pause(3)
                if let name { shot("\(name)-reading") }
                let ok = await sent
                await pause(0.6)
                if let name { shot(name) }
                let reply = chat.messages.last?.text ?? ""
                check(ok && reply.localizedCaseInsensitiveContains(expect), "\(file): prepared in \(String(format: "%.1f", prepared)) s, answered in \(String(format: "%.1f", Date.now.timeIntervalSince(start))) s, portion \(chat.messages.first?.attachments?.first?.portion ?? 1), context \(chat.contextUsed), \(memory()): \(reply.prefix(150))")
                if let follow {
                    let other = app.chats.newChat() // makes the first chat reload from its saved memory
                    app.path = [other.id]
                    await pause(1)
                    app.path = [chat.id]
                    await pause(0.5)
                    start = Date()
                    let again = await app.send(follow.0, in: chat)
                    check(again && chat.messages.last?.text.localizedCaseInsensitiveContains(follow.1) == true, "reopened and asked again in \(String(format: "%.1f", Date.now.timeIntervalSince(start))) s: \(chat.messages.last?.text.prefix(120) ?? "")")
                }
            } catch { check(false, "\(file): \(error.localizedDescription)") }
        }
        // A test copy from before the smaller format was used.
        try? FileManager.default.removeItem(at: .documentsDirectory.appending(path: "Qwen3.5-2B-vision-F16.gguf"))
        if only == ModelInfo.all[0].id {
            drafts = ["tiger.jpg", "text.pdf"].compactMap { try? DraftAttachment.file(input.appending(path: $0)) }
            app.startChat()
            await pause(1.2); shot("18-composer")
            drafts = []
            app.models.show(.missing, for: model.vision.id)
            offersVision = true
            app.startChat()
            await pause(1.5); shot("19-vision")
            app.models.show(.downloading(0.42), for: model.vision.id)
            await pause(0.6); shot("19-vision-downloading")
            offersVision = false
            app.models.register(model.vision)
            app.path = []
            await pause(1)
            for (file, low, high) in [("huge.txt", 0.09, 0.11), ("book.pdf", 0.1, 0.6)] {
                let start = Date()
                let draft = try? await Task.detached { try DraftAttachment.file(input.appending(path: file)) }.value
                guard case .document(let text, let portion)? = draft?.content else { check(false, "\(file) opens"); continue }
                check(portion > low && portion < high, "\(file): \(text.count) characters are \(Int(portion * 100))% of it, prepared in \(String(format: "%.1f", Date.now.timeIntervalSince(start))) s, \(memory())")
            }
        }
        await ask("tiger.jpg", "What shape is this, and what word is written?", expect: "tiger", then: ("What colour is the shape?", "red"), shot: "20-picture")
        await ask("text.pdf", "Who is the invoice from? Reply with the name only.", expect: "Bluebird", shot: "21-document")
        if only == ModelInfo.all[0].id {
            await ask("scan.pdf", "Who is the invoice from? Reply with the name only.", expect: "Bluebird")
            await ask("word.docx", "Who is the invoice from? Reply with the name only.", expect: "Bluebird")
            await ask("long.txt", "What is the secret word at the start of the document? Reply with the word only.", expect: "Marigold", shot: "22-long")
            for (file, error) in [("locked.pdf", DraftAttachment.Failure.locked), ("junk.bin", .unsupported), ("fake.docx", .unreadable), ("empty.txt", .empty)] {
                do { _ = try DraftAttachment.file(input.appending(path: file)); check(false, "\(file) is refused") }
                catch let e { check(e.localizedDescription == error.localizedDescription, "\(file) is refused: \(e.localizedDescription)") }
            }
        }
        let wide = input.appending(path: "vision-f16.gguf")
        if FileManager.default.fileExists(atPath: wide.path) {
            let small = input.appending(path: "vision-q8.gguf"), start = Date()
            let done = await Task.detached { engine_shrink_vision(wide.path, small.path) }.value
            let same = FileManager.default.contentsEqual(atPath: small.path, andPath: model.vision.file.path)
            check(done && same, "converts the vision file on the phone in \(String(format: "%.1f", Date.now.timeIntervalSince(start))) s, same result as on the Mac, \(memory())")
            try? FileManager.default.removeItem(at: wide)
            try? FileManager.default.removeItem(at: small)
        }
        let left = folder.appending(path: "chats")
        for chat in app.chats.history { app.delete(chat) }
        check((try? FileManager.default.contentsOfDirectory(atPath: left.path))?.isEmpty == true, "deleting chats removes their pictures")
        if CommandLine.arguments.contains("--clean") { try? FileManager.default.removeItem(at: input) }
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
            let model = ModelFile(id: id, source: url, fileName: "\(id).tmp", bytes: bytes, sha256: hash)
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
