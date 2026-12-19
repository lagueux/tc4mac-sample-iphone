import Foundation
@testable import IPhoneKit
import TCPluginSDK
import Testing

/// The plugin's `PluginServer` over real pipes, as tc4mac drives it.
@Suite("Plugin over the wire")
struct PluginServerWireTests {
    /// One host side of the pipes: sends requests, reads framed responses.
    final class Host: @unchecked Sendable {
        let toPlugin = Pipe()
        let fromPlugin = Pipe()

        func send(id: Int, method: String, _ payload: some Encodable) throws {
            let request = PluginWire.Request(id: id, method: method, payload: try PluginWire.encode(payload))
            toPlugin.fileHandleForWriting.write(PluginWire.frame(try PluginWire.encode(request)))
        }

        func next() throws -> PluginWire.Response {
            let reader = fromPlugin.fileHandleForReading
            let length = try PluginWire.frameLength(reader.readData(ofLength: 4))
            return try PluginWire.decode(PluginWire.Response.self, from: reader.readData(ofLength: length))
        }

        /// The next response that answers `id` and is final.
        func final(_ id: Int) throws -> PluginWire.Response {
            while true {
                let response = try next()
                if response.id == id, response.isFinal { return response }
            }
        }
    }

    @Test("the handshake is unchanged: same id and name, no write capability")
    func handshakeAndList() async throws {
        let host = Host()
        let server = IPhonePlugin.server(source: FakeSource())
        let running = Task {
            await server.run(
                input: host.toPlugin.fileHandleForReading,
                output: host.fromPlugin.fileHandleForWriting)
        }
        try host.send(id: 1, method: PluginWire.Method.hello, PluginWire.HostHello(hostVersion: "1.0"))
        let hello = try PluginWire.decode(PluginWire.Hello.self, from: try #require(try host.final(1).payload))
        #expect(hello.id == "com.tc4mac.sample.iphone")
        #expect(hello.displayName == "iPhone")
        #expect(hello.fileSystemCapabilities == 0)

        try host.send(id: 2, method: PluginWire.Method.list, PluginPayload.Path(path: "/"))
        var names: [String] = []
        while true {
            let response = try host.next()
            #expect(response.error == nil)
            names += try PluginWire.decode(PluginPayload.Entries.self, from: try #require(response.payload))
                .entries.map(\.name)
            if response.isFinal { break }
        }
        #expect(names == ["iPhone"])

        try host.toPlugin.fileHandleForWriting.close()
        await running.value
    }

    @Test("a long open sends keep-alive frames, and the host's cancel stops it")
    func keepAliveAndCancel() async throws {
        let host = Host()
        let source = FakeSource(slowSteps: 500)
        let server = IPhonePlugin.server(source: source, progressInterval: .milliseconds(10))
        let running = Task {
            await server.run(
                input: host.toPlugin.fileHandleForReading,
                output: host.fromPlugin.fileHandleForWriting)
        }
        let granted = PluginWire.HostServices([.singleReplyKeepAlive, .requestCancellation])
        try host.send(id: 1, method: PluginWire.Method.hello,
                      PluginWire.HostHello(hostVersion: "1.0", services: granted.rawValue))
        _ = try host.final(1)

        try host.send(id: 2, method: PluginWire.Method.openRead,
                      PluginPayload.OpenRead(path: "/iPhone/big.mov", offset: 0))
        let keepAlive = try host.next()
        #expect(keepAlive.id == 2)
        #expect(!keepAlive.isFinal)
        let progress = try PluginWire.decode(
            PluginPayload.Progress.self, from: try #require(keepAlive.payload))
        #expect(progress.source == "/iPhone/big.mov")

        try host.send(id: 3, method: PluginWire.Method.cancel, PluginPayload.Cancel(id: 2))
        let answer = try host.final(2)
        #expect(answer.error?.kind == .cancelled)
        #expect(source.wasCancelled)

        try host.toPlugin.fileHandleForWriting.close()
        await running.value
    }
}
