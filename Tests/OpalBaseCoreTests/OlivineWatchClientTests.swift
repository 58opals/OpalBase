#if os(macOS)
import Foundation
import Testing
import OpalBaseCore

@Suite("Olivine watch process adapter")
struct OlivineWatchClientTests {
    private typealias Client = OpalBase.Network.OlivineWatchClient
    private typealias ChainResult = OpalBase.Network.WatchedChainResult

    private let checkpointHash = String(repeating: "a", count: 64)
    private let tipHash = String(repeating: "b", count: 64)
    private let coinbaseID = String(repeating: "c", count: 64)
    private let spentID = String(repeating: "d", count: 64)
    private let tokenID = String(repeating: "e", count: 64)
    private let script = Data([0x76, 0xa9, 0x14] + Array(repeating: 0x11, count: 20) + [0x88, 0xac])
    private let scriptHex = "76a914" + String(repeating: "11", count: 20) + "88ac"
    private let generation = "1234567890abcdef1234567890abcdef"

    enum InvalidReply: Sendable {
        case changedCheckpoint
        case oversizedFrame
    }

    @Test("A malformed framed reply retires the channel", arguments: [InvalidReply.changedCheckpoint, .oversizedFrame])
    func rejectsInvalidReply(_ scenario: InvalidReply) async throws {
        let fixture = try makeFixture(suffix: {
            switch scenario {
            case .changedCheckpoint:
                frame(reply(id: 2, hash: String(repeating: "b", count: 64)))
            case .oversizedFrame:
                prefix(262_145)
            }
        }())
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let initial = try await fixture.client.start()
        #expect(initial.state == .incomplete)
        #expect(initial.checkpoint == .init(height: 100, hash: String(repeating: "a", count: 64)))

        await #expect(throws: Client.Error.invalidResponse) {
            _ = try await fixture.client.snapshot()
        }
        await #expect(throws: Client.Error.unavailable) {
            _ = try await fixture.client.snapshot()
        }
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "exited").path))
    }

    @Test("Cancelling a sent read retires the stalled child")
    func cancellationRetiresChild() async throws {
        let request = #"{"version":1,"id":1,"method":"snapshot"}"#
        let twoFrameBytes = 2 * (4 + request.utf8.count)
        let fixture = try makeFixture(suffix: Data(), consume: twoFrameBytes)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        _ = try await fixture.client.start()
        let read = Task { try await fixture.client.snapshot() }
        defer { read.cancel() }
        let consumed = fixture.root.appending(path: "consumed")
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !FileManager.default.fileExists(atPath: consumed.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(FileManager.default.fileExists(atPath: consumed.path))
        read.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await read.value
        }
        await #expect(throws: Client.Error.unavailable) {
            _ = try await fixture.client.snapshot()
        }
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "exited").path))
    }

    @Test("The same client retires each child before starting another")
    func repeatedShutdownAndRestart() async throws {
        let stopped = reply(id: 2, hash: String(repeating: "a", count: 64), state: "stopped")
        let fixture = try makeFixture(suffix: frame(stopped), exitsAfterShutdown: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let exited = fixture.root.appending(path: "exited")
        for _ in 0..<8 {
            if FileManager.default.fileExists(atPath: exited.path) {
                try FileManager.default.removeItem(at: exited)
            }
            let initial = try await fixture.client.start()
            #expect(initial.state == .incomplete)
            try await fixture.client.shutdown()
            #expect(FileManager.default.fileExists(atPath: exited.path))
        }
    }

    @Test("A stale reply preserves scoped accounting and output flags")
    func mapsCoherentStaleView() async throws {
        let fixture = try makeFixture(suffix: registrationReply() + frame(reply(
            id: 3, hash: checkpointHash, state: "stale", view: viewJSON()
        )) + shutdownReply(id: 4))
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try await register(fixture.client)

        let result = try await fixture.client.snapshot()
        #expect(result.network == .chipnet)
        #expect(result.checkpoint == .init(height: 100, hash: checkpointHash))
        #expect(result.state == .stale(.init(
            fromHeight: 100, tip: .init(height: 104, hash: tipHash), scripts: [script],
            satoshis: 26, immatureSatoshis: 7,
            history: [
                .init(transactionID: coinbaseID, height: 100, receivedSatoshis: 7, spentSatoshis: 0),
                .init(transactionID: spentID, height: 101, receivedSatoshis: 5, spentSatoshis: 0),
                .init(transactionID: tokenID, height: 103, receivedSatoshis: 19, spentSatoshis: 5)
            ],
            utxos: [
                .init(transactionID: coinbaseID, index: 0, satoshis: 7, script: script, height: 100,
                      coinbase: true, tokenBearing: false),
                .init(transactionID: tokenID, index: 2, satoshis: 19, script: script, height: 103,
                      coinbase: false, tokenBearing: true)
            ]
        )))
        try await fixture.client.shutdown()
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "exited").path))
    }

    @Test("Version 2 assembles a complete paged registration and keeps its scope")
    func assemblesPagedRegistration() async throws {
        let transactionIDs = (1...1025).map { String(format: "%064llx", UInt64($0)) }
        let history = transactionIDs.map(historyJSON)
        let outputIndices = Array(0..<4)
        let outputs = outputIndices.map(outputJSON)
        let firstRequest = #"{"version":2,"id":1,"method":"snapshot"}"#
        let registration = #"{"version":2,"id":2,"method":"register","fromHeight":100,"scripts":["\#(scriptHex)"]}"#
        var expectedRequests = [firstRequest, registration]
        var replies = Data()
        let historyAndOutputs = history + outputs
        for offset in stride(from: 0, to: historyAndOutputs.count, by: 128) {
            let id = 2 + UInt32(offset / 128)
            let end = min(offset + 128, historyAndOutputs.count)
            let split = min(end, history.count)
            replies.append(pageReply(
                id: id, offset: offset, historyCount: history.count, utxoCount: outputs.count,
                history: Array(historyAndOutputs[offset..<split]), utxos: Array(historyAndOutputs[split..<end])
            ))
            if offset > 0 {
                expectedRequests.append(
                    #"{"version":2,"id":\#(id),"method":"page","generation":"\#(generation)","offset":\#(offset)}"#
                )
            }
        }
        expectedRequests += [
            #"{"version":2,"id":11,"method":"snapshot"}"#,
            #"{"version":2,"id":12,"method":"shutdown"}"#
        ]
        replies.append(frame(reply(id: 11, hash: checkpointHash, state: "stale", view: viewJSON(), version: .version2)))
        replies.append(shutdownReply(id: 12, version: .version2))
        let requestBytes = expectedRequests.reduce(0) { $0 + 4 + $1.utf8.count }
        let fixture = try makeFixture(
            suffix: replies, expectedStoreMode: .open, version: .version2, capturingRequestBytes: requestBytes
        )
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        #expect(try await fixture.client.start().state == .incomplete)
        let result = try await fixture.client.register(scripts: [script], fromHeight: 100)
        guard case .stale(let view) = result.state else {
            Issue.record("Expected complete stale accounting after paging")
            return
        }
        #expect(result.network == .chipnet)
        #expect(result.checkpoint == .init(height: 100, hash: checkpointHash))
        #expect(view.tip == .init(height: 104, hash: tipHash))
        #expect(view.scripts == [script])
        #expect(view.history.map(\.transactionID) == transactionIDs)
        #expect(view.utxos.map(\.index) == outputIndices.map(UInt32.init))
        #expect(view.utxos.allSatisfy { $0.script == script && $0.satoshis == 1 && $0.tokenBearing })
        #expect(view.satoshis == 4)
        #expect(view.immatureSatoshis == 0)

        let next = try await fixture.client.snapshot()
        guard case .stale(let inline) = next.state else {
            Issue.record("Expected the next inline reply to retain its registered scope")
            return
        }
        #expect(inline.satoshis == 26)
        try await fixture.client.shutdown()
        try assertRequests(expectedRequests, at: fixture.root.appending(path: "spool/requests"))
    }

    enum InvalidPage: Sendable {
        case offset, rowSplit, generation, metadata, capacity, duplicateHistory, volatile
    }

    @Test("Version 2 rejects an incoherent page sequence and retires the child",
          arguments: [InvalidPage.offset, .rowSplit, .generation, .metadata, .capacity, .duplicateHistory, .volatile])
    func rejectsIncoherentPages(_ scenario: InvalidPage) async throws {
        let transactionIDs = (1...129).map { String(format: "%064llx", UInt64($0)) }
        let history = transactionIDs.map(historyJSON)
        let outputs = [outputJSON(0)]
        // A wrong split can still reconstruct the right totals and rows if the boundary is ignored.
        let firstHistoryCount = scenario == .rowSplit ? 127 : 128
        let declaredHistoryCount = scenario == .capacity ? 8192 : history.count
        let replies = registrationReply(version: .version2) + pageReply(
            id: 3, offset: 0, historyCount: declaredHistoryCount, utxoCount: outputs.count,
            history: Array(history.prefix(firstHistoryCount)), utxos: scenario == .rowSplit ? outputs : []
        ) + pageReply(
            id: 4, offset: scenario == .offset ? 129 : 128, historyCount: declaredHistoryCount,
            utxoCount: outputs.count,
            history: scenario == .duplicateHistory ? [history[0]] : Array(history.dropFirst(firstHistoryCount)),
            utxos: scenario == .rowSplit ? [] : outputs,
            generation: scenario == .generation ? String(repeating: "a", count: 32) : nil,
            tip: scenario == .metadata ? String(repeating: "f", count: 64) : nil
        )
        let mode: StoreMode? = scenario == .volatile ? nil : .open
        let fixture = try makeFixture(suffix: replies, expectedStoreMode: mode, version: .version2)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try await register(fixture.client)

        await #expect(throws: Client.Error.invalidResponse) {
            _ = try await fixture.client.snapshot()
        }
        await #expect(throws: Client.Error.unavailable) {
            _ = try await fixture.client.snapshot()
        }
        let witness = fixture.root.appending(path: mode == nil ? "exited" : "spool/exited")
        #expect(FileManager.default.fileExists(atPath: witness.path))
    }

    enum InvalidView: Sendable {
        case differentScope
        case excessDeclaredTotal
        case accountingAttachedToUncertainty
    }

    @Test("An incoherent projection is refused and retires the channel",
          arguments: [InvalidView.differentScope, .excessDeclaredTotal, .accountingAttachedToUncertainty])
    func rejectsIncoherentView(_ scenario: InvalidView) async throws {
        let state = scenario == .accountingAttachedToUncertainty ? "uncertain" : "stale"
        let view = switch scenario {
        case .differentScope:
            viewJSON(script: "76a914" + String(repeating: "22", count: 20) + "88ac")
        case .excessDeclaredTotal:
            viewJSON(satoshis: 27)
        case .accountingAttachedToUncertainty:
            viewJSON()
        }
        let fixture = try makeFixture(suffix: registrationReply() + frame(reply(
            id: 3, hash: checkpointHash, state: state, view: view
        )))
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try await register(fixture.client)

        await #expect(throws: Client.Error.invalidResponse) {
            _ = try await fixture.client.snapshot()
        }
        await #expect(throws: Client.Error.unavailable) {
            _ = try await fixture.client.snapshot()
        }
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "exited").path))
    }

    @Test("A typed uncertain reply leaves the registered channel usable")
    func preservesUncertainOutcome() async throws {
        let fixture = try makeFixture(suffix: registrationReply()
            + frame(reply(id: 3, hash: checkpointHash, state: "uncertain"))
            + frame(reply(id: 4, hash: checkpointHash, state: "stale", view: viewJSON()))
            + shutdownReply(id: 5))
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try await register(fixture.client)

        let result = try await fixture.client.refresh()
        #expect(result == ChainResult(
            network: .chipnet, checkpoint: .init(height: 100, hash: checkpointHash), state: .uncertain
        ))
        let next = try await fixture.client.snapshot()
        if case .stale(let view) = next.state {
            #expect(view.scripts == [script])
        } else {
            Issue.record("Expected the next valid response to retain its registered scope")
        }
        try await fixture.client.shutdown()
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "exited").path))
    }

    enum StoreMode: String, Sendable {
        case open = "--store"
        case create = "--create-store"
    }

    @Test("Durable launch passes the selected mode and waits for explicit scope replay",
          arguments: [StoreMode.open, .create])
    func launchesDurableMode(_ mode: StoreMode) async throws {
        let registration = mode == .open
            ? reply(id: 3, hash: checkpointHash, state: "stale", view: viewJSON())
            : reply(id: 3, hash: checkpointHash)
        let fixture = try makeFixture(
            suffix: frame(reply(id: 2, hash: checkpointHash)) + frame(registration) + shutdownReply(id: 4),
            expectedStoreMode: mode
        )
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let initial = switch mode {
        case .open: try await fixture.client.start()
        case .create: try await fixture.client.start(createStore: true)
        }
        #expect(initial.state == .incomplete)
        #expect(try await fixture.client.snapshot().state == .incomplete)
        let replay = try await fixture.client.register(scripts: [script, script], fromHeight: 100)
        switch mode {
        case .open:
            guard case .stale(let view) = replay.state else {
                Issue.record("Expected a complete recovered view after exact registration")
                try await fixture.client.shutdown()
                return
            }
            #expect(view.scripts == [script])
            #expect(view.tip == .init(height: 104, hash: tipHash))
            #expect(view.satoshis == 26)
        case .create:
            #expect(replay.state == .incomplete)
        }

        try await fixture.client.shutdown()
        #expect(FileManager.default.fileExists(atPath: fixture.root.appending(path: "spool/exited").path))
    }

    @Test("Explicit store creation requires a configured directory")
    func refusesCreationWithoutStore() async throws {
        let fixture = try makeFixture(suffix: shutdownReply(id: 2), exitsAfterShutdown: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        await #expect(throws: Client.Error.invalidConfiguration) {
            _ = try await fixture.client.start(createStore: true)
        }
        #expect(try await fixture.client.start().state == .incomplete)
        try await fixture.client.shutdown()
    }

    private func register(_ client: Client) async throws {
        _ = try await client.start()
        let registration = try await client.register(scripts: [script], fromHeight: 100)
        try #require(registration.state == .incomplete)
    }

    private func registrationReply(version: Client.ProtocolVersion = .version1) -> Data {
        frame(reply(id: 2, hash: checkpointHash, version: version))
    }

    private func shutdownReply(id: UInt32, version: Client.ProtocolVersion = .version1) -> Data {
        frame(reply(id: id, hash: checkpointHash, state: "stopped", version: version))
    }

    private func viewJSON(script: String? = nil, satoshis: UInt64 = 26) -> String {
        let script = script ?? scriptHex
        return """
        {
          "tip":{"height":104,"hash":"\(tipHash)"},"scripts":["\(script)"],
          "satoshis":\(satoshis),"immatureSatoshis":7,
          "history":[
            {"transactionID":"\(coinbaseID)","height":100,"receivedSatoshis":7,"spentSatoshis":0},
            {"transactionID":"\(spentID)","height":101,"receivedSatoshis":5,"spentSatoshis":0},
            {"transactionID":"\(tokenID)","height":103,"receivedSatoshis":19,"spentSatoshis":5}
          ],
          "utxos":[
            {"transactionID":"\(coinbaseID)","index":0,"satoshis":7,"script":"\(script)",
             "height":100,"coinbase":true,"tokenBearing":false},
            {"transactionID":"\(tokenID)","index":2,"satoshis":19,"script":"\(script)",
             "height":103,"coinbase":false,"tokenBearing":true}
          ]
        }
        """
    }

    private func makeFixture(
        suffix: Data,
        consume: Int? = nil,
        exitsAfterShutdown: Bool = false,
        expectedStoreMode: StoreMode? = nil,
        version: Client.ProtocolVersion = .version1,
        capturingRequestBytes: Int? = nil
    ) throws -> (root: URL, client: Client) {
        let root = FileManager.default.temporaryDirectory.appending(path: "opal-watch-\(UUID())")
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
        )
        do {
            let executable = root.appending(path: "fixture")
            let spool: URL
            let stateDirectory: URL?
            let checkArguments: String
            if let expectedStoreMode {
                spool = root.appending(path: "spool")
                try FileManager.default.createDirectory(at: spool, withIntermediateDirectories: false)
                stateDirectory = root.appending(path: "durable state")
                checkArguments = """
                [ "$#" -eq 11 ] && [ "${10}" = "\(expectedStoreMode.rawValue)" ] || exit 64
                [ "${11}" = "${9%/*}/durable state" ] || exit 64

                """
            } else {
                spool = root
                stateDirectory = nil
                checkArguments = ""
            }
            let initial = frame(reply(id: 1, hash: checkpointHash, version: version))
            let exchange: String
            if exitsAfterShutdown {
                let snapshot = #"{"version":\#(version.rawValue),"id":1,"method":"snapshot"}"#
                let shutdown = #"{"version":\#(version.rawValue),"id":2,"method":"shutdown"}"#
                exchange = consumeBytes(4 + snapshot.utf8.count) + emit(initial)
                    + consumeBytes(4 + shutdown.utf8.count) + emit(suffix)
            } else if let capturingRequestBytes {
                exchange = emit(initial + suffix) + consumeBytes(capturingRequestBytes, destination: "\"$9/requests\"")
                    + "while IFS= read -r input; do :; done\n"
            } else {
                let witness = consume.map {
                    consumeBytes($0) + ": > \"$9/consumed\"\n"
                } ?? ""
                exchange = emit(initial + suffix) + witness + "while IFS= read -r input; do :; done\n"
            }
            let script = "#!/bin/sh\n\(checkArguments)trap ': > \"$9/exited\"' EXIT\n\(exchange)"
            try Data(script.utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
            return (root, try Client(
                executable: executable, network: .chipnet, loopbackPeer: "127.0.0.1:1",
                context: root.appending(path: "context"), spool: spool, stateDirectory: stateDirectory,
                protocolVersion: version
            ))
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    private func consumeBytes(_ count: Int, destination: String = "/dev/null") -> String {
        "/bin/dd bs=1 count=\(count) of=\(destination) 2>/dev/null\n"
    }

    private func emit(_ bytes: Data) -> String {
        let octal = bytes.map { String(format: "\\0%03o", $0) }.joined()
        return "printf '%b' '\(octal)'\n"
    }

    private func reply(
        id: UInt32, hash: String, state: String = "incomplete", view: String? = nil,
        version: Client.ProtocolVersion = .version1, page: String? = nil
    ) -> Data {
        let viewField = view.map { ",\"view\":\($0)" } ?? ""
        let pageField = page.map { ",\"page\":\($0)" } ?? ""
        return Data(#"{"version":\#(version.rawValue),"id":\#(id),"state":"\#(state)","network":"chipnet","checkpoint":{"height":100,"hash":"\#(hash)"}\#(viewField)\#(pageField)}"#.utf8)
    }

    private func historyJSON(_ id: String) -> String {
        #"{"transactionID":"\#(id)","height":103,"receivedSatoshis":1,"spentSatoshis":0}"#
    }

    private func outputJSON(_ index: Int) -> String {
        #"{"transactionID":"\#(tokenID)","index":\#(index),"satoshis":1,"script":"\#(scriptHex)","height":103,"coinbase":false,"tokenBearing":true}"#
    }

    private func pageReply(
        id: UInt32, offset: Int, historyCount: Int, utxoCount: Int, history: [String], utxos: [String],
        generation: String? = nil, tip: String? = nil
    ) -> Data {
        let page = """
        {
          "generation":"\(generation ?? self.generation)","offset":\(offset),
          "historyCount":\(historyCount),"utxoCount":\(utxoCount),
          "view":{
            "tip":{"height":104,"hash":"\(tip ?? tipHash)"},"scripts":["\(scriptHex)"],
            "satoshis":\(utxoCount),"immatureSatoshis":0,
            "history":[\(history.joined(separator: ","))],"utxos":[\(utxos.joined(separator: ","))]
          }
        }
        """
        return frame(reply(id: id, hash: checkpointHash, state: "page", version: .version2, page: page))
    }

    private func assertRequests(_ expected: [String], at url: URL) throws {
        var recorded = try Data(contentsOf: url)
        for request in expected {
            try #require(recorded.count >= 4)
            let size = recorded.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
            recorded.removeFirst(4)
            try #require(size == request.utf8.count && recorded.count >= size)
            let expectedObject = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? NSDictionary
            let sentObject = try JSONSerialization.jsonObject(with: recorded.prefix(size)) as? NSDictionary
            #expect(sentObject == expectedObject)
            recorded.removeFirst(size)
        }
        #expect(recorded.isEmpty)
    }

    private func prefix(_ count: UInt32) -> Data {
        withUnsafeBytes(of: count.bigEndian) { Data($0) }
    }

    private func frame(_ body: Data) -> Data {
        prefix(UInt32(body.count)) + body
    }
}
#endif
