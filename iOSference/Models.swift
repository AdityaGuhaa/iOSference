import CryptoKit
import Foundation
import Observation

struct ModelInfo: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let size: String
    let summary: String
    let source: URL
    let fileName: String
    let bytes: Int64
    let sha256: String

    var file: URL { .documentsDirectory.appending(path: fileName) }
    var downloadSize: String { bytes.formatted(.byteCount(style: .file)) }

    static let all = [
        ModelInfo(id: "qwen3.5-0.8b", name: "Qwen3.5", size: "0.8B",
                  summary: "Fastest. Good for quick questions and rewriting.",
                  source: URL(string: "https://huggingface.co/unsloth/Qwen3.5-0.8B-GGUF/resolve/6ab461498e2023f6e3c1baea90a8f0fe38ab64d0/Qwen3.5-0.8B-Q4_K_M.gguf")!,
                  fileName: "Qwen3.5-0.8B-Q4_K_M.gguf", bytes: 532_517_120,
                  sha256: "bd258782e35f7f458f8aced1adc053e6e92e89bc735ba3be89d38a06121dc517"),
        ModelInfo(id: "qwen3.5-2b", name: "Qwen3.5", size: "2B",
                  summary: "Smarter. Better answers, but slower to reply.",
                  source: URL(string: "https://huggingface.co/unsloth/Qwen3.5-2B-GGUF/resolve/f6d5376be1edb4d416d56da11e5397a961aca8ae/Qwen3.5-2B-Q4_K_M.gguf")!,
                  fileName: "Qwen3.5-2B-Q4_K_M.gguf", bytes: 1_280_835_840,
                  sha256: "aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223"),
    ]
}

/// Knows which models are on the phone and downloads the others. Downloads carry on in the
/// background and are checked against the published checksum before they are used.
@MainActor
@Observable
final class ModelStore: NSObject {
    enum State: Equatable { case missing, downloading(Double), checking, ready, failed(String) }

    nonisolated static let sessionID = "app.iosference.models"

    private(set) var states: [String: State] = [:]
    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var resumeData: [String: Data] = [:]
    @ObservationIgnored private var catalog: [String: ModelInfo] = [:]
    @ObservationIgnored private var backgroundDone: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var backgroundFinished = false
    @ObservationIgnored private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        config.sessionSendsLaunchEvents = true
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    override init() {
        super.init()
        ModelInfo.all.forEach(register)
        Task {
            // Pick up downloads that were running when the app last closed.
            for case let task as URLSessionDownloadTask in await session.allTasks where task.state == .running {
                guard let id = task.taskDescription, state(id) == .missing else { continue }
                tasks[id] = task
                states[id] = .downloading(0)
            }
        }
    }

    func register(_ model: ModelInfo) {
        catalog[model.id] = model
        let size = (try? FileManager.default.attributesOfItem(atPath: model.file.path)[.size] as? Int64) ?? 0
        if size == model.bytes {
            states[model.id] = .ready
        } else if FileManager.default.fileExists(atPath: Self.incoming(model.id).path) {
            check(model)
        } else {
            states[model.id] = .missing
        }
    }

    func state(_ id: String) -> State { states[id] ?? .missing }

    func download(_ model: ModelInfo) {
        let free = (try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? .max
        guard free > model.bytes + 300_000_000 else {
            states[model.id] = .failed("Not enough free space. You need about \(model.downloadSize).")
            return
        }
        let task = resumeData.removeValue(forKey: model.id).map { session.downloadTask(withResumeData: $0) }
            ?? session.downloadTask(with: model.source)
        task.taskDescription = model.id
        tasks[model.id] = task
        states[model.id] = .downloading(0)
        task.resume()
    }

    func cancel(_ model: ModelInfo) {
        tasks.removeValue(forKey: model.id)?.cancel()
        states[model.id] = .missing
    }

    func remove(_ model: ModelInfo) {
        try? FileManager.default.removeItem(at: model.file)
        states[model.id] = .missing
    }

    func finishBackgroundEvents() async {
        _ = session
        if !backgroundFinished { await withCheckedContinuation { backgroundDone = $0 } }
        backgroundFinished = false
    }

    private func check(_ model: ModelInfo) {
        states[model.id] = .checking
        let incoming = Self.incoming(model.id)
        Task {
            let valid = await Task.detached { Self.sha256(of: incoming) == model.sha256 }.value
            try? FileManager.default.removeItem(at: model.file)
            if valid, (try? FileManager.default.moveItem(at: incoming, to: model.file)) != nil {
                model.file.excludeFromBackup()
                states[model.id] = .ready
            } else {
                try? FileManager.default.removeItem(at: incoming)
                states[model.id] = .failed("The download was damaged. Please try again.")
            }
        }
    }

    nonisolated private static func incoming(_ id: String) -> URL {
        .applicationSupportDirectory.appending(path: "\(id).incoming")
    }

    nonisolated private static func sha256(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        var hash = SHA256()
        while let more = try? autoreleasepool(invoking: { () -> Bool in
            guard let data = try handle.read(upToCount: 4 << 20), !data.isEmpty else { return false }
            hash.update(data: data)
            return true
        }), more {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    #if DEBUG
    func show(_ state: State, for id: String) { states[id] = state }
    #endif
}

extension ModelStore: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                                totalBytesWritten written: Int64, totalBytesExpectedToWrite _: Int64) {
        guard let id = downloadTask.taskDescription else { return }
        Task { @MainActor in
            guard tasks[id]?.taskIdentifier == downloadTask.taskIdentifier, let total = catalog[id]?.bytes else { return }
            states[id] = .downloading(min(1, Double(written) / Double(total)))
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo file: URL) {
        guard let id = downloadTask.taskDescription, (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0 < 300 else { return }
        // The file is deleted when this method returns, so it has to be moved right away.
        let target = Self.incoming(id)
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: target)
        try? FileManager.default.moveItem(at: file, to: target)
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = task.taskDescription else { return }
        let resume = (error as? URLError)?.downloadTaskResumeData
        Task { @MainActor in
            guard tasks[id]?.taskIdentifier == task.taskIdentifier, let model = catalog[id] else { return }
            tasks[id] = nil
            if error == nil, FileManager.default.fileExists(atPath: Self.incoming(id).path) {
                check(model)
            } else {
                resumeData[id] = resume
                states[id] = .failed("The download stopped. Check your connection and try again.")
            }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            backgroundFinished = true
            backgroundDone?.resume()
            backgroundDone = nil
        }
    }
}
