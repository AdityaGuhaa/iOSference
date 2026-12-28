import CryptoKit
import Foundation
import Observation

/// A file to download, pinned to an exact version by its checksum.
struct ModelFile: Identifiable, Hashable, Sendable {
    let id: String
    let source: URL
    let fileName: String
    let bytes: Int64
    let sha256: String
    /// The size once installed, if the file is converted to a smaller format after the download.
    var shrunkBytes: Int64?

    var file: URL { .documentsDirectory.appending(path: fileName) }
    var size: String { bytes.formatted(.byteCount(style: .file)) }
}

struct ModelInfo: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let size: String
    let summary: String
    let weights: ModelFile
    /// Lets the model see pictures. Optional, because it takes extra space.
    let vision: ModelFile

    private static let hub = "https://huggingface.co"

    static let all = [
        ModelInfo(id: "qwen3.5-0.8b", name: "Qwen3.5", size: "0.8B",
                  summary: "Fastest. Good for quick questions and rewriting.",
                  weights: ModelFile(id: "qwen3.5-0.8b",
                                     source: URL(string: "\(hub)/unsloth/Qwen3.5-0.8B-GGUF/resolve/6ab461498e2023f6e3c1baea90a8f0fe38ab64d0/Qwen3.5-0.8B-Q4_K_M.gguf")!,
                                     fileName: "Qwen3.5-0.8B-Q4_K_M.gguf", bytes: 532_517_120,
                                     sha256: "bd258782e35f7f458f8aced1adc053e6e92e89bc735ba3be89d38a06121dc517"),
                  vision: ModelFile(id: "qwen3.5-0.8b-vision",
                                    source: URL(string: "\(hub)/ggml-org/Qwen3.5-0.8B-GGUF/resolve/1c0b5292de5ccd62235595d1557c0d70d46c3d9d/mmproj-Qwen3.5-0.8B-Q8_0.gguf")!,
                                    fileName: "Qwen3.5-0.8B-vision-Q8_0.gguf", bytes: 115_923_616,
                                    sha256: "6c956be1be0cedf25f0c0452c0ec3d084608a5207ffca064f28ced88ace4d84d")),
        ModelInfo(id: "qwen3.5-2b", name: "Qwen3.5", size: "2B",
                  summary: "Smarter. Better answers, but slower to reply.",
                  weights: ModelFile(id: "qwen3.5-2b",
                                     source: URL(string: "\(hub)/unsloth/Qwen3.5-2B-GGUF/resolve/f6d5376be1edb4d416d56da11e5397a961aca8ae/Qwen3.5-2B-Q4_K_M.gguf")!,
                                     fileName: "Qwen3.5-2B-Q4_K_M.gguf", bytes: 1_280_835_840,
                                     sha256: "aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223"),
                  vision: ModelFile(id: "qwen3.5-2b-vision",
                                    source: URL(string: "\(hub)/unsloth/Qwen3.5-2B-GGUF/resolve/f6d5376be1edb4d416d56da11e5397a961aca8ae/mmproj-F16.gguf")!,
                                    fileName: "Qwen3.5-2B-vision-Q8_0.gguf", bytes: 668_227_264,
                                    sha256: "7035e9cb8d7c6a9681d07eef9a364783e86ea4cd73faab2eabb4f43a101830c7",
                                    shrunkBytes: 361_525_088)),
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
    @ObservationIgnored private var catalog: [String: ModelFile] = [:]
    @ObservationIgnored private var backgroundDone: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var backgroundFinished = false
    @ObservationIgnored private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        config.sessionSendsLaunchEvents = true
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    override init() {
        super.init()
        ModelInfo.all.flatMap { [$0.weights, $0.vision] }.forEach(register)
        Task {
            // Pick up downloads that were running when the app last closed.
            for case let task as URLSessionDownloadTask in await session.allTasks where task.state == .running {
                guard let id = task.taskDescription, state(id) == .missing else { continue }
                tasks[id] = task
                states[id] = .downloading(0)
            }
        }
    }

    func register(_ model: ModelFile) {
        catalog[model.id] = model
        let size = (try? FileManager.default.attributesOfItem(atPath: model.file.path)[.size] as? Int64) ?? 0
        if size == model.shrunkBytes ?? model.bytes {
            states[model.id] = .ready
        } else if FileManager.default.fileExists(atPath: Self.incoming(model.id).path) {
            check(model)
        } else {
            states[model.id] = .missing
        }
    }

    func state(_ id: String) -> State { states[id] ?? .missing }

    func download(_ model: ModelFile) {
        let free = (try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? .max
        guard free > model.bytes + (model.shrunkBytes ?? 0) + 300_000_000 else {
            states[model.id] = .failed("Not enough free space. You need about \(model.size).")
            return
        }
        let task = resumeData.removeValue(forKey: model.id).map { session.downloadTask(withResumeData: $0) }
            ?? session.downloadTask(with: model.source)
        task.taskDescription = model.id
        tasks[model.id] = task
        states[model.id] = .downloading(0)
        task.resume()
    }

    func cancel(_ model: ModelFile) {
        tasks.removeValue(forKey: model.id)?.cancel()
        states[model.id] = .missing
    }

    func remove(_ model: ModelFile) {
        try? FileManager.default.removeItem(at: model.file)
        states[model.id] = .missing
    }

    func finishBackgroundEvents() async {
        _ = session
        if !backgroundFinished { await withCheckedContinuation { backgroundDone = $0 } }
        backgroundFinished = false
    }

    private func check(_ model: ModelFile) {
        states[model.id] = .checking
        let incoming = Self.incoming(model.id)
        Task {
            let checked = await Task.detached { () -> URL? in
                guard Self.sha256(of: incoming) == model.sha256 else { return nil }
                guard model.shrunkBytes != nil else { return incoming }
                let small = incoming.appendingPathExtension("small")
                defer { try? FileManager.default.removeItem(at: incoming) }
                if engine_shrink_vision(incoming.path, small.path) { return small }
                try? FileManager.default.removeItem(at: small)
                return nil
            }.value
            try? FileManager.default.removeItem(at: model.file)
            if let checked, (try? FileManager.default.moveItem(at: checked, to: model.file)) != nil {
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
