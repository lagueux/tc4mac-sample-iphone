import Foundation
@testable import IPhoneKit
import TCPluginSDK
import Testing

@Suite("iPhone file system")
struct IPhoneFileSystemTests {
    static let photo = DeviceItem(
        name: "IMG_0001.HEIC", isFolder: false, size: 5, created: Date(timeIntervalSince1970: 0))
    static let source = FakeSource(
        folders: [
            "iPhone/": [DeviceItem(name: "DCIM", isFolder: true)],
            "iPhone/DCIM": [photo]
        ],
        files: ["iPhone/DCIM/IMG_0001.HEIC": Data("hello".utf8)])

    private func listed(_ fs: IPhoneFileSystem, _ path: String) async throws -> [PluginPayload.Entry] {
        var all: [PluginPayload.Entry] = []
        for try await batch in fs.list(path) { all += batch }
        return all
    }

    @Test("it stays read-only: no capability is declared")
    func readOnly() {
        #expect(IPhoneFileSystem(source: Self.source).capabilities == [])
        #expect(IPhoneFileSystem(source: Self.source).capabilities.rawValue == 0)
    }

    @Test("the root lists the connected devices")
    func root() async throws {
        let entries = try await listed(IPhoneFileSystem(source: Self.source), "/")
        #expect(entries == [PluginPayload.Entry(name: "iPhone", isDirectory: true)])
    }

    @Test("no device connected reads as advice, not a blank panel")
    func noDevice() async {
        let fs = IPhoneFileSystem(source: FakeSource(names: []))
        await #expect(throws: IPhoneFileSystem.noDevice) { try await listed(fs, "/") }
    }

    @Test("a device folder lists its items")
    func folder() async throws {
        let entries = try await listed(IPhoneFileSystem(source: Self.source), "/iPhone/DCIM")
        #expect(entries == [PluginPayload.Entry(
            name: "IMG_0001.HEIC", isDirectory: false, size: 5,
            modified: Date(timeIntervalSince1970: 0))])
    }

    @Test("a path climbing out of the device is refused")
    func traversal() async {
        let fs = IPhoneFileSystem(source: Self.source)
        await #expect(throws: PluginError.notFound("/iPhone/../x")) {
            try await listed(fs, "/iPhone/../x")
        }
        await #expect(throws: PluginError.notFound("/iPhone/../x")) {
            _ = try await fs.stat("/iPhone/../x")
        }
        await #expect(throws: PluginError.notFound("/iPhone/../x")) {
            _ = try await fs.openRead("/iPhone/../x", offset: 0)
        }
    }

    @Test("stat answers folders directly and files from their parent")
    func stat() async throws {
        let fs = IPhoneFileSystem(source: Self.source)
        #expect(try await fs.stat("/").isDirectory)
        #expect(try await fs.stat("/iPhone") == PluginPayload.Entry(name: "iPhone", isDirectory: true))
        #expect(try await fs.stat("/iPhone/DCIM/IMG_0001.HEIC").size == 5)
        await #expect(throws: PluginError.notFound("/iPhone/DCIM/nope")) {
            _ = try await fs.stat("/iPhone/DCIM/nope")
        }
    }

    @Test("transport errors reach the panel as their readable text")
    func readableErrors() async {
        let fs = IPhoneFileSystem(source: FakeSource(failure: TransportFailure()))
        await #expect(throws: PluginError.failed("The cable came loose.")) {
            try await listed(fs, "/iPhone/DCIM")
        }
        await #expect(throws: PluginError.failed("The cable came loose.")) {
            _ = try await fs.stat("/iPhone/DCIM/x")
        }
        #expect(IPhoneFileSystem.wire(CancellationError()) is CancellationError)
    }

    @Test("a read serves the downloaded bytes from an offset, and close deletes them")
    func read() async throws {
        let fs = IPhoneFileSystem(source: Self.source)
        let whole = try await fs.openRead("/iPhone/DCIM/IMG_0001.HEIC", offset: 0)
        #expect(try await drain(whole) == Data("hello".utf8))
        await whole.close()

        let tail = try await fs.openRead("/iPhone/DCIM/IMG_0001.HEIC", offset: 3)
        #expect(try await drain(tail) == Data("lo".utf8))
        await tail.close()
    }

    @Test("close removes the temporary download")
    func closeDeletes() async throws {
        let local = FileManager.default.temporaryDirectory
            .appendingPathComponent("afc-test-\(UUID().uuidString)")
        try Data("x".utf8).write(to: local)
        let stream = try LocalFileReadStream(url: local, offset: 0)
        await stream.close()
        #expect(!FileManager.default.fileExists(atPath: local.path))
    }

    @Test("a missing file or a bare device cannot be opened")
    func openMissing() async {
        let fs = IPhoneFileSystem(source: Self.source)
        await #expect(throws: PluginError.notFound("/iPhone")) {
            _ = try await fs.openRead("/iPhone", offset: 0)
        }
        await #expect(throws: PluginError.notFound("DCIM/nope")) {
            _ = try await fs.openRead("/iPhone/DCIM/nope", offset: 0)
        }
    }
}

@Suite("Long downloads: keep-alive and cancel")
struct LongDownloadTests {
    static let interval = Duration.milliseconds(10)

    @Test("a long download reports its progress when keep-alive is granted")
    func keepAlive() async throws {
        let reporter = RecordingReporter()
        let fs = IPhoneFileSystem(source: FakeSource(slowSteps: 10), progressInterval: Self.interval)
        try await fs.connect(services: PluginHostServices(
            granted: [.singleReplyKeepAlive, .requestCancellation], progress: reporter))
        let stream = try await fs.openRead("/iPhone/big.mov", offset: 0)
        #expect(try await drain(stream).count == 10)
        await stream.close()
        let reports = reporter.received
        #expect(!reports.isEmpty)
        #expect(reports.allSatisfy { $0.source == "/iPhone/big.mov" })
        #expect(reports.compactMap(\.bytesTransferred) == reports.compactMap(\.bytesTransferred).sorted())
    }

    @Test("without keep-alive granted nothing is reported, and the read still completes")
    func noKeepAlive() async throws {
        let reporter = RecordingReporter()
        let fs = IPhoneFileSystem(source: FakeSource(slowSteps: 5), progressInterval: Self.interval)
        try await fs.connect(services: PluginHostServices(granted: [], progress: reporter))
        let stream = try await fs.openRead("/iPhone/big.mov", offset: 0)
        #expect(try await drain(stream).count == 5)
        await stream.close()
        #expect(reporter.received.isEmpty)
    }

    @Test("a report answered false stops the download with cancelled")
    func cancelledThroughProgress() async throws {
        let source = FakeSource(slowSteps: 500)
        let fs = IPhoneFileSystem(source: source, progressInterval: Self.interval)
        try await fs.connect(services: PluginHostServices(
            granted: [.singleReplyKeepAlive], progress: RecordingReporter(answer: false)))
        await #expect(throws: PluginError.cancelled) {
            _ = try await fs.openRead("/iPhone/big.mov", offset: 0)
        }
        #expect(source.wasCancelled)
    }

    @Test("the host's cancel stops the download")
    func cancelledByHost() async throws {
        let source = FakeSource(slowSteps: 500)
        let fs = IPhoneFileSystem(source: source, progressInterval: Self.interval)
        try await fs.connect(services: PluginHostServices(granted: [.requestCancellation]))
        let open = Task { try await fs.openRead("/iPhone/big.mov", offset: 0) }
        try await Task.sleep(for: .milliseconds(50))
        open.cancel()
        await #expect(throws: CancellationError.self) { _ = try await open.value }
        #expect(source.wasCancelled)
    }
}
