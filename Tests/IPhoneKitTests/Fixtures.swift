import Foundation
@testable import IPhoneKit
import Synchronization
import TCPluginSDK

/// A device source without hardware. `slowSteps` makes a download write one
/// byte per pause, the shape of a long cable transfer, and records whether
/// it was cancelled.
final class FakeSource: DeviceSource, @unchecked Sendable {
    let names: [String]
    let folders: [String: [DeviceItem]]
    let files: [String: Data]
    let slowSteps: Int
    let failure: (any Error)?
    private let state = Mutex((downloads: 0, cancelled: false))

    init(
        names: [String] = ["iPhone"],
        folders: [String: [DeviceItem]] = [:],
        files: [String: Data] = [:],
        slowSteps: Int = 0,
        failure: (any Error)? = nil
    ) {
        self.names = names
        self.folders = folders
        self.files = files
        self.slowSteps = slowSteps
        self.failure = failure
    }

    var downloads: Int { state.withLock { $0.downloads } }
    var wasCancelled: Bool { state.withLock { $0.cancelled } }

    func devices() async -> [String] { names }

    func items(onDevice device: String, at path: String) async throws -> [DeviceItem] {
        if let failure { throw failure }
        guard let items = folders["\(device)/\(path)"] else { throw PluginError.notFound(path) }
        return items
    }

    func data(onDevice device: String, at path: String) async throws -> Data {
        if let failure { throw failure }
        guard let data = files["\(device)/\(path)"] else { throw PluginError.notFound(path) }
        return data
    }

    func download(onDevice device: String, at path: String, to local: URL) async throws {
        state.withLock { $0.downloads += 1 }
        guard slowSteps > 0 else {
            try await data(onDevice: device, at: path).write(to: local)
            return
        }
        FileManager.default.createFile(atPath: local.path, contents: nil)
        let handle = try FileHandle(forWritingTo: local)
        defer { try? handle.close() }
        do {
            for _ in 0..<slowSteps {
                try await Task.sleep(for: .milliseconds(20))
                try handle.write(contentsOf: Data([0x2A]))
            }
        } catch is CancellationError {
            state.withLock { $0.cancelled = true }
            throw CancellationError()
        }
    }
}

/// Collects progress reports and answers each with `answer` — false is the
/// user cancelling.
final class RecordingReporter: PluginProgressReporting, @unchecked Sendable {
    let answer: Bool
    private let reports = Mutex<[PluginProgress]>([])

    init(answer: Bool = true) {
        self.answer = answer
    }

    var received: [PluginProgress] { reports.withLock { $0 } }

    func report(_ progress: PluginProgress) async -> Bool {
        reports.withLock { $0.append(progress) }
        return answer
    }
}

struct TransportFailure: Error, LocalizedError {
    var errorDescription: String? { "The cable came loose." }
}

/// Reads every byte left in a stream.
func drain(_ stream: any PluginReadStream, chunk: Int = 4) async throws -> Data {
    var bytes = Data()
    while true {
        let next = try await stream.read(upTo: chunk)
        if next.isEmpty { return bytes }
        bytes.append(next)
    }
}
