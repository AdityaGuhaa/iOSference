import Foundation
import Observation
import UIKit

struct Message: Identifiable {
    enum Role { case user, assistant }
    let id = UUID()
    let role: Role
    var text: String
    var speed: String?
}

@MainActor
@Observable
final class ChatModel {
    enum Phase: Equatable { case loading, noModel, ready, replying, failed(String) }

    private(set) var phase = Phase.loading
    private(set) var messages: [Message] = []
    private(set) var modelName = ""
    var errorText: String?

    @ObservationIgnored private var llm: LLM?

    // The A12 has two fast cores. The four efficiency cores would slow them down.
    private static let threads: Int32 = 2
    private static let context: Int32 = 4096

    func loadModel() async {
        guard llm == nil else { return }
        phase = .loading
        let folder = URL.documentsDirectory
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        guard let file = files.filter({ $0.pathExtension.lowercased() == "gguf" })
            .min(by: { $0.lastPathComponent < $1.lastPathComponent }) else {
            phase = .noModel
            return
        }
        do {
            llm = try await LLM.load(path: file.path, context: Self.context, threads: Self.threads)
            modelName = file.deletingPathExtension().lastPathComponent
            phase = .ready
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func importModel(from source: URL) async {
        phase = .loading
        let copied = await Task.detached { () -> Bool in
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            let target = URL.documentsDirectory.appending(path: source.lastPathComponent)
            return (try? FileManager.default.copyItem(at: source, to: target)) != nil
        }.value
        if copied {
            await loadModel()
        } else {
            phase = .failed("The model could not be copied. Check that the phone has enough free space.")
        }
    }

    func send(_ text: String) async {
        guard phase == .ready, let llm else { return }
        phase = .replying
        UIApplication.shared.isIdleTimerDisabled = true
        messages.append(Message(role: .user, text: text))
        messages.append(Message(role: .assistant, text: ""))
        let index = messages.count - 1
        do {
            let stats = try await llm.send(text) { piece in
                Task { @MainActor in
                    if index < self.messages.count { self.messages[index].text += piece }
                }
            }
            if stats.gen_ms > 0, stats.gen_tokens > 0 {
                let rate = Double(stats.gen_tokens) * 1000 / stats.gen_ms
                messages[index].speed = "\(rate.formatted(.number.precision(.fractionLength(1)))) tokens/s"
            }
        } catch {
            if messages[index].text.isEmpty { messages.removeSubrange((index - 1)...) }
            errorText = error.localizedDescription
        }
        UIApplication.shared.isIdleTimerDisabled = false
        phase = .ready
    }

    func stop() { llm?.stop() }

    func newChat() {
        guard phase == .ready else { return }
        llm?.reset()
        messages = []
    }

    /// Launched with `--bench` from the Mac. Prints speeds to the console, then quits.
    func runBenchmark() async {
        guard let llm else { print("BENCH no model: \(phase)"); exit(1) }
        let prompt = String(repeating: "The quick brown fox jumps over the lazy dog near the river bank. ", count: 12)
            + "Write a short story about this fox."
        for threads: Int32 in [2, 3, 4, 6] {
            llm.reset()
            llm.setThreads(threads)
            guard let s = try? await llm.send(prompt, maxTokens: 48, onText: { _ in }) else { print("BENCH failed"); exit(1) }
            print(String(format: "BENCH threads=%d prompt=%d tok %.1f tok/s reply=%d tok %.1f tok/s thermal=%d", threads,
                         s.prompt_tokens, Double(s.prompt_tokens) * 1000 / s.prompt_ms,
                         s.gen_tokens, Double(s.gen_tokens) * 1000 / s.gen_ms,
                         ProcessInfo.processInfo.thermalState.rawValue))
            fflush(stdout)
        }
        exit(0)
    }
}
