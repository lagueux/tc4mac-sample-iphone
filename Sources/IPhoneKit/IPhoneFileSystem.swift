import Foundation
import TCPluginSDK

/// The plugin's file system: its namespace is the connected devices. The top
/// level lists devices, one level in lists the folders a device publishes,
/// and below that are its files.
///
/// Read-only on purpose: it adopts no capability protocol, so the SDK
/// declares no write capability and tc4mac disables the commands it would
/// refuse. AFC can write; a later revision may adopt
/// `WritableFileSystemPlugin` and friends.
///
/// `PluginServer` runs requests concurrently, so a slow download never
/// queues the panel's stats behind it.
public struct IPhoneFileSystem: FileSystemPlugin {
    /// How often a running download reports progress. Each report is a
    /// keep-alive frame when the host granted `.singleReplyKeepAlive`, and
    /// the point where a cancelled copy is noticed.
    public static let progressInterval = Duration.seconds(1)

    let source: any DeviceSource
    private let granted = GrantedServices()
    private let interval: Duration

    public init(source: any DeviceSource, progressInterval: Duration = Self.progressInterval) {
        self.source = source
        self.interval = progressInterval
    }

    public func connect(services: PluginHostServices) async throws {
        await granted.set(services)
    }

    /// AFC answers a directory in ~0.2 s, so a listing is ONE batch.
    public func list(_ path: String) -> AsyncThrowingStream<[PluginPayload.Entry], Error> {
        let source = self.source
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    continuation.yield(try await Self.entries(at: path, from: source))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.wire(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func stat(_ path: String) async throws -> PluginPayload.Entry {
        do {
            let (device, inner) = DevicePath.split(path)
            guard let device, !inner.isEmpty else {
                return PluginPayload.Entry(
                    name: (path as NSString).lastPathComponent, isDirectory: true)
            }
            guard DevicePath.isSafe(path) else { throw PluginError.notFound(path) }
            let parent = (inner as NSString).deletingLastPathComponent
            let name = (inner as NSString).lastPathComponent
            let items = try await source.items(onDevice: device, at: parent)
            guard let item = items.first(where: { $0.name == name }) else {
                throw PluginError.notFound(path)
            }
            return Self.entry(item)
        } catch {
            throw Self.wire(error)
        }
    }

    /// The file is downloaded once to a temporary file and served from disk,
    /// so neither this process nor tc4mac ever holds a large video in memory.
    /// The download is the long part: it reports progress while it runs and
    /// stops when the host cancels the request.
    public func openRead(_ path: String, offset: UInt64) async throws -> any PluginReadStream {
        do {
            let (device, inner) = DevicePath.split(path)
            guard let device, !inner.isEmpty, DevicePath.isSafe(path) else {
                throw PluginError.notFound(path)
            }
            let local = FileManager.default.temporaryDirectory
                .appendingPathComponent("afc-\(UUID().uuidString)")
            do {
                try await download(device: device, inner: inner, path: path, to: local)
                return try LocalFileReadStream(url: local, offset: offset)
            } catch {
                try? FileManager.default.removeItem(at: local)
                throw error
            }
        } catch {
            throw Self.wire(error)
        }
    }

    // MARK: - Long work: keep-alive and cancel

    /// Runs the download beside a reporter that sends the bytes written so
    /// far every `interval`. Whichever ends first ends both: the download
    /// finishing, the host's `cancel` (task cancellation, which kills the
    /// transfer tool), or a report answering false.
    private func download(device: String, inner: String, path: String, to local: URL) async throws {
        let services = await granted.current
        let source = self.source
        let interval = self.interval
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await source.download(onDevice: device, at: inner, to: local)
            }
            group.addTask {
                while true {
                    try await Task.sleep(for: interval)
                    let report = PluginProgress(
                        source: path, bytesTransferred: Self.size(of: local))
                    if let progress = services.progress, await progress.report(report) == false {
                        throw PluginError.cancelled
                    }
                    // Without keep-alive no report can answer false, but a
                    // host `cancel` still cancels this task.
                    try Task.checkCancellation()
                }
            }
            // The first child to finish decides; a throw cancels the other.
            try await group.next()
            group.cancelAll()
        }
    }

    private static func size(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?
            .int64Value
    }

    // MARK: - Helpers

    private static func entries(
        at path: String, from source: any DeviceSource
    ) async throws -> [PluginPayload.Entry] {
        guard DevicePath.isSafe(path) else { throw PluginError.notFound(path) }
        let (device, inner) = DevicePath.split(path)
        guard let device else {
            // The root of the plugin's namespace: the devices themselves.
            let found = await source.devices()
            guard !found.isEmpty else { throw noDevice }
            return found.map { PluginPayload.Entry(name: $0, isDirectory: true) }
        }
        return try await source.items(onDevice: device, at: inner).map(entry)
    }

    static let noDevice = PluginError.failed(
        "No iPhone is reachable. Connect it with a cable "
            + "and trust this Mac on the phone, then open this again.")

    private static func entry(_ item: DeviceItem) -> PluginPayload.Entry {
        PluginPayload.Entry(
            name: item.name, isDirectory: item.isFolder, size: item.size, modified: item.created)
    }

    /// The panel footer shows a failure's text verbatim. The SDK would turn
    /// an unknown error into its debug description, so transport errors
    /// become `PluginError.failed` with their readable message here;
    /// cancellation and plugin errors pass through unchanged.
    static func wire(_ error: Error) -> Error {
        if error is PluginError || error is CancellationError { return error }
        return PluginError.failed(error.localizedDescription)
    }
}

/// The services the host granted at handshake, kept for later requests.
private actor GrantedServices {
    private(set) var current = PluginHostServices.none

    func set(_ services: PluginHostServices) {
        current = services
    }
}

/// A downloaded file served a chunk at a time; closing it deletes the file.
/// An actor, so a `close` from the server's cleanup never overlaps a read.
actor LocalFileReadStream: PluginReadStream {
    private let file: FileHandle
    private let url: URL

    init(url: URL, offset: UInt64) throws {
        let file = try FileHandle(forReadingFrom: url)
        if offset > 0 { try file.seek(toOffset: offset) }
        self.file = file
        self.url = url
    }

    func read(upTo maxBytes: Int) throws -> Data {
        try file.read(upToCount: maxBytes) ?? Data()  // empty = end of file
    }

    func close() {
        try? file.close()
        try? FileManager.default.removeItem(at: url)
    }
}

/// The plugin as the host sees it at handshake. `main.swift` runs this, and
/// the tests drive the same server over pipes.
public enum IPhonePlugin {
    public static let id = "com.tc4mac.sample.iphone"
    public static let displayName = "iPhone"

    public static func server(
        source: any DeviceSource = AFCSource(),
        progressInterval: Duration = IPhoneFileSystem.progressInterval
    ) -> PluginServer {
        PluginServer(
            id: id, displayName: displayName,
            fileSystem: IPhoneFileSystem(source: source, progressInterval: progressInterval))
    }
}
