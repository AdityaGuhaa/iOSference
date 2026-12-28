import Foundation

/// Runs the C engine on its own serial queue so the interface never blocks.
final class LLM: @unchecked Sendable {
    enum Failure: LocalizedError {
        case load, tooLong, generation

        var errorDescription: String? {
            switch self {
            case .load: "The model could not be opened. Your iPhone may be low on memory."
            case .tooLong: "That message is too long for the model. Try a shorter one."
            case .generation: "The model couldn't reply. Try sending that again."
            }
        }
    }

    struct Turn: Sendable { let message: String, reply: String }

    /// The conversation limit, in tokens.
    static let context: Int32 = 8192
    // The A12 has two fast cores. Measured on an iPhone XS, more threads do not help.
    private static let threads: Int32 = 2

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

    static func load(path: String) async throws -> LLM {
        let queue = DispatchQueue(label: "llm", qos: .userInitiated)
        return try await withCheckedThrowingContinuation { done in
            queue.async {
                if let handle = engine_load(path, context, threads) {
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
    func send(_ message: String, maxTokens: Int32 = 1024) -> AsyncThrowingStream<Event, Error> {
        engine_clear_cancel(handle)
        return AsyncThrowingStream { stream in
            queue.async { [self] in
                let sink = Sink(stream)
                var stats = engine_stats()
                let result = withExtendedLifetime(sink) {
                    engine_chat(handle, message, maxTokens, { text, data in
                        guard let text, let data else { return }
                        Unmanaged<Sink>.fromOpaque(data).takeUnretainedValue().stream.yield(.text(String(cString: text)))
                    }, Unmanaged.passUnretained(sink).toOpaque(), &stats)
                }
                switch result {
                case ENGINE_OK, ENGINE_CANCELLED:
                    stream.yield(.done(stats))
                    stream.finish()
                case ENGINE_TOO_LONG: stream.finish(throwing: Failure.tooLong)
                default: stream.finish(throwing: Failure.generation)
                }
            }
        }
    }

    /// Makes the given turns the current conversation, from saved memory if there is any.
    func restore(_ turns: [Turn], savedAt file: URL) async {
        await run { [self] in
            let messages = turns.map { strdup($0.message) }, replies = turns.map { strdup($0.reply) }
            defer { (messages + replies).forEach { free($0) } }
            _ = engine_restore(handle, messages.map { UnsafePointer($0) }, replies.map { UnsafePointer($0) }, Int32(turns.count),
                               FileManager.default.fileExists(atPath: file.path) ? file.path : nil)
        }
    }

    func save(to file: URL) async -> Bool { await run { [self] in engine_save(handle, file.path) } }

    /// Reads restored turns, or trims a nearly full conversation, before the next message needs it.
    func warm() async {
        engine_clear_cancel(handle)
        await run { [self] in _ = engine_warm(handle) }
    }

    func stop() { engine_cancel(handle) }
}
