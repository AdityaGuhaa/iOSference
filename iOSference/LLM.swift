import Foundation

/// Runs the C engine on its own serial queue so the interface never blocks.
final class LLM: @unchecked Sendable {
    enum Failure: LocalizedError {
        case load, tooLong, generation

        var errorDescription: String? {
            switch self {
            case .load: "The model file could not be opened. It may be incomplete."
            case .tooLong: "That message is too long for the model's memory. Try a shorter one."
            case .generation: "The model stopped unexpectedly. Try sending that again."
            }
        }
    }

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

    static func load(path: String, context: Int32, threads: Int32) async throws -> LLM {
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

    private final class Sink {
        let onText: (String) -> Void
        init(_ onText: @escaping (String) -> Void) { self.onText = onText }
    }

    /// Returns when the reply ends or is stopped. `onText` is called on the engine's queue.
    func send(_ message: String, maxTokens: Int32 = 1024,
              onText: @escaping @Sendable (String) -> Void) async throws -> engine_stats {
        engine_clear_cancel(handle)
        return try await withCheckedThrowingContinuation { done in
            queue.async { [self] in
                let sink = Sink(onText)
                var stats = engine_stats()
                let result = withExtendedLifetime(sink) {
                    engine_chat(handle, message, maxTokens, { text, data in
                        guard let text, let data else { return }
                        Unmanaged<Sink>.fromOpaque(data).takeUnretainedValue().onText(String(cString: text))
                    }, Unmanaged.passUnretained(sink).toOpaque(), &stats)
                }
                switch result {
                case ENGINE_OK, ENGINE_CANCELLED: done.resume(returning: stats)
                case ENGINE_TOO_LONG: done.resume(throwing: Failure.tooLong)
                default: done.resume(throwing: Failure.generation)
                }
            }
        }
    }

    func stop() { engine_cancel(handle) }

    func reset() { queue.async { [self] in engine_reset(handle) } }

    func setThreads(_ count: Int32) { queue.async { [self] in engine_set_threads(handle, count) } }
}
