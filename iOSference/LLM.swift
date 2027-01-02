import Foundation

/// Runs the C engine on its own serial queue so the interface never blocks.
final class LLM: @unchecked Sendable {
    enum Failure: LocalizedError {
        case load, tooLong, generation, noVision

        var errorDescription: String? {
            switch self {
            case .load: "The model could not be opened. Your iPhone may be low on memory."
            case .tooLong: "That message is too long for the model. Try a shorter one."
            case .generation: "The model couldn't reply. Try sending that again."
            case .noVision: "This model needs its image support download before it can see pictures."
            }
        }
    }

    struct Turn: Sendable {
        let message: String
        var images: [String] = []
        /// Remembered when older messages have to be dropped.
        var isImportant = false
        var reply = ""
    }

    /// The conversation limit, in tokens.
    static let context: Int32 = 8192
    // The A12 has two fast cores. Measured on an iPhone XS, more threads do not help.
    private static let threads: Int32 = 2
    /// True on the A14 and newer. Older phones use the CPU.
    static let usesGPU: Bool = {
        #if DEBUG
        if ProcessInfo.processInfo.environment["CHECK_CPU"] != nil { return false }
        #endif
        return engine_gpu_available()
    }()

    private let handle: OpaquePointer
    private let queue: DispatchQueue

    private init(handle: OpaquePointer, queue: DispatchQueue) {
        self.handle = handle
        self.queue = queue
    }

    deinit {
        let handle = handle
        queue.async { engine_free(handle) }
    }

    /// Gets the one-off setup out of the way while the opening screen is showing.
    static func prepare() { DispatchQueue.global(qos: .userInitiated).async { engine_prepare() } }

    static func load(path: String) async throws -> LLM {
        let queue = DispatchQueue(label: "llm", qos: .userInitiated)
        return try await withCheckedThrowingContinuation { done in
            queue.async {
                if let handle = engine_load(path, context, threads, usesGPU) {
                    done.resume(returning: LLM(handle: handle, queue: queue))
                } else {
                    done.resume(throwing: Failure.load)
                }
            }
        }
    }

    private func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in queue.async { done.resume(returning: work()) } }
    }

    enum Event: Sendable { case text(String), done(engine_stats) }

    private final class Sink {
        let stream: AsyncThrowingStream<Event, Error>.Continuation
        init(_ stream: AsyncThrowingStream<Event, Error>.Continuation) { self.stream = stream }
    }

    /// Streams the reply. Ends with `.done`, also when the reply is stopped.
    func send(_ turn: Turn, maxTokens: Int32 = 1024) -> AsyncThrowingStream<Event, Error> {
        engine_clear_cancel(handle)
        return AsyncThrowingStream { stream in
            queue.async { [self] in
                let sink = Sink(stream)
                var stats = engine_stats()
                let result = withExtendedLifetime(sink) {
                    Self.withMessages([turn]) { message in
                        engine_chat(handle, message, maxTokens, { text, data in
                            guard let text, let data else { return }
                            Unmanaged<Sink>.fromOpaque(data).takeUnretainedValue().stream.yield(.text(String(cString: text)))
                        }, Unmanaged.passUnretained(sink).toOpaque(), &stats)
                    }
                }
                #if DEBUG
                print("CHECK read \(stats.prompt_tokens) tokens in \(Int(stats.prompt_ms)) ms, wrote \(stats.gen_tokens) in \(Int(stats.gen_ms)) ms, result \(result.rawValue)")
                #endif
                switch result {
                case ENGINE_OK, ENGINE_CANCELLED:
                    stream.yield(.done(stats))
                    stream.finish()
                case ENGINE_TOO_LONG: stream.finish(throwing: Failure.tooLong)
                case ENGINE_NO_VISION: stream.finish(throwing: Failure.noVision)
                default: stream.finish(throwing: Failure.generation)
                }
            }
        }
    }

    /// Makes the given turns the current conversation, from saved memory if there is any.
    func restore(_ turns: [Turn], savedAt file: URL) async {
        await run { [self] in
            let replies = turns.map { strdup($0.reply) }
            defer { replies.forEach { free($0) } }
            Self.withMessages(turns) { messages in
                _ = engine_restore(handle, messages, replies.map { UnsafePointer($0) }, Int32(turns.count),
                                   FileManager.default.fileExists(atPath: file.path) ? file.path : nil)
            }
        }
    }

    /// Passes turns to C. The pointers are only valid inside `body`.
    private static func withMessages<T>(_ turns: [Turn], _ body: (UnsafePointer<engine_message>?) -> T) -> T {
        var strings: [UnsafeMutablePointer<CChar>?] = [], lists: [UnsafeMutablePointer<UnsafePointer<CChar>?>] = []
        defer { strings.forEach { free($0) }; lists.forEach { $0.deallocate() } }
        let messages = turns.map { turn in
            let list = UnsafeMutablePointer<UnsafePointer<CChar>?>.allocate(capacity: max(1, turn.images.count))
            lists.append(list)
            for (i, path) in turn.images.enumerated() {
                strings.append(strdup(path))
                list[i] = UnsafePointer(strings.last!)
            }
            strings.append(strdup(turn.message))
            return engine_message(text: UnsafePointer(strings.last!), images: UnsafePointer(list), n_images: Int32(turn.images.count), keep: turn.isImportant)
        }
        return messages.withUnsafeBufferPointer { body($0.baseAddress) }
    }

    /// The file that lets the model see pictures, if it is on the phone.
    func setVision(_ file: URL?) async { await run { [self] in engine_set_vision(handle, file?.path) } }

    /// The longest start of a text that fits in a number of tokens.
    func fit(_ text: String, tokens: Int) async -> String {
        await run { [self] in String(decoding: text.utf8.prefix(Int(engine_fit(handle, text, Int32(tokens)))), as: UTF8.self) }
    }

    /// How much of the current message has been read, from 0 to 1.
    var progress: Double { Double(engine_progress(handle)) }

    func save(to file: URL) async -> Bool { await run { [self] in engine_save(handle, file.path) } }

    /// Reads restored turns, or trims a nearly full conversation, before the next message needs it.
    func warm() async {
        engine_clear_cancel(handle)
        await run { [self] in _ = engine_warm(handle) }
    }

    func stop() { engine_cancel(handle) }

    /// iOS does not allow GPU work in the background. Returns when the GPU is idle; a reply waits for `resume`.
    static func pause() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["CHECK_NO_PAUSE"] != nil { return }
        #endif
        engine_pause()
    }
    static func resume() { engine_resume() }
}
