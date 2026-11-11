// OpalBase+Network+OlivineWatchClient.swift

#if os(macOS)
import Darwin
import Dispatch
import Foundation

extension _OpalBase.Network {
    /// Owns one selected Olivine watch-only child and its private stdio channel.
    public actor OlivineWatchClient: WatchedChainReader {
        public enum ProtocolVersion: UInt32, Sendable {
            case version1 = 1
            case version2 = 2
        }

        public enum Error: Swift.Error, Equatable, Sendable {
            case invalidConfiguration
            case invalidScripts
            case alreadyRunning
            case unavailable
            case timedOut
            case invalidResponse
            /// A registration, refresh, or shutdown reply could not be established.
            case uncertain
        }

        private nonisolated let queue = DispatchSerialQueue(label: "opalbase.olivine-watch")
        public nonisolated var unownedExecutor: UnownedSerialExecutor {
            queue.asUnownedSerialExecutor()
        }

        private let executable: URL
        private let network: Environment
        private let arguments: [String]
        private let stateDirectory: URL?
        private let protocolVersion: ProtocolVersion
        private var session: Session?
        private var nextID: UInt32 = 1
        private var checkpoint: WatchedChainResult.Point?
        private var registration: Registration?

        /// Selects a trusted executable, numeric loopback peer, context file, and private spool.
        /// Pass a separate private state directory to opt into durable watch coverage.
        /// Select version 2 to assemble paged durable results from a compatible executable.
        public init(
            executable: URL,
            network: Environment,
            loopbackPeer: String,
            context: URL,
            spool: URL,
            stateDirectory: URL? = nil,
            protocolVersion: ProtocolVersion = .version1
        ) throws {
            guard network == .mainnet || network == .chipnet,
                  Self.absoluteFile(executable), Self.absoluteFile(context), Self.absoluteFile(spool),
                  Self.validPeer(loopbackPeer) else {
                throw Error.invalidConfiguration
            }
            if let stateDirectory {
                guard Self.absoluteFile(stateDirectory) else { throw Error.invalidConfiguration }
                let storePath = stateDirectory.standardizedFileURL.pathComponents
                let spoolPath = spool.standardizedFileURL.pathComponents
                guard !storePath.starts(with: spoolPath), !spoolPath.starts(with: storePath) else {
                    throw Error.invalidConfiguration
                }
            }
            self.executable = executable
            self.network = network
            self.stateDirectory = stateDirectory
            self.protocolVersion = protocolVersion
            self.arguments = [
                "watch-only", "--profile", network.rawValue, "--peer", loopbackPeer,
                "--context", context.path, "--spool", spool.path
            ]
        }

        isolated deinit {
            _ = retire()
        }

        /// Starts a fresh child and checks its initial incomplete snapshot.
        /// Opens an existing store if a state directory was supplied.
        public func start() throws -> WatchedChainResult {
            try start(createStore: false)
        }

        /// Starts a fresh child, creating a store only when explicitly requested.
        /// After opening or creating a store, register the intended scope before reading accounting.
        public func start(createStore: Bool) throws -> WatchedChainResult {
            try Task.checkCancellation()
            guard !createStore || stateDirectory != nil else { throw Error.invalidConfiguration }
            if let session {
                guard session.closed || !session.process.isRunning else { throw Error.alreadyRunning }
                guard retire() else { throw Error.uncertain }
            }

            let process = Process()
            let exited = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in exited.signal() }
            let input = Pipe()
            let output = Pipe()
            let write = input.fileHandleForWriting
            let read = output.fileHandleForReading
            try Self.makeNonblocking(write.fileDescriptor)
            try Self.makeNonblocking(read.fileDescriptor)
            guard fcntl(write.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
                throw Error.unavailable
            }
            process.executableURL = executable
            let storeArguments = stateDirectory.map { [createStore ? "--create-store" : "--store", $0.path] } ?? []
            process.arguments = arguments + storeArguments
            process.environment = [:]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                throw Error.unavailable
            }
            session = Session(process: process, exited: exited, write: write, read: read)
            nextID = 1

            do {
                let ready = try request(.snapshot)
                guard ready.state == .incomplete else { throw Error.invalidResponse }
                return ready
            } catch {
                // Cancellation can arrive after launch and before the first request starts.
                if session?.closed == false { _ = retire() }
                throw error
            }
        }

        /// Registers one to 64 P2PKH scripts. Order and duplicate entries are canonicalized.
        public func register(scripts: [Data], fromHeight: UInt32) throws -> WatchedChainResult {
            guard (1...64).contains(scripts.count), scripts.allSatisfy(Self.validP2PKH) else {
                throw Error.invalidScripts
            }
            let canonical = Set(scripts.map(\.hexadecimalString)).sorted()
            return try request(.register, registering: Registration(fromHeight: fromHeight, scripts: canonical))
        }

        public func refresh() throws -> WatchedChainResult {
            try request(.refresh)
        }

        public func snapshot() throws -> WatchedChainResult {
            try request(.snapshot)
        }

        /// Stops and reaps the owned child. A later start requires a new registration.
        public func shutdown() throws {
            guard session != nil else { return }
            _ = try request(.shutdown)
            guard retire() else { throw Error.uncertain }
        }

        private func request(_ method: Method, registering proposed: Registration? = nil) throws -> WatchedChainResult {
            try Task.checkCancellation()
            guard let session, session.process.isRunning, !session.closed else {
                _ = retire()
                throw Error.unavailable
            }
            let request = try makeFrame(method, registering: proposed)
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            do {
                let reply = try Self.exchange(request.bytes, session: session, deadline: deadline)
                let point = try validateEnvelope(reply, id: request.id, method: method, checkpoint: checkpoint)
                let state: WatchedChainResult.State
                switch reply.state {
                case .page, .stale:
                    guard let scope = proposed ?? registration else { throw Error.invalidResponse }
                    let view: View
                    if let first = reply.page {
                        view = try collect(first, checkpoint: point, session: session, deadline: deadline)
                    } else if let inline = reply.view {
                        view = inline
                    } else {
                        throw Error.invalidResponse
                    }
                    state = .stale(try view.value(for: scope, checkpoint: point))
                case .incomplete: state = .incomplete
                case .unavailable: state = .unavailable
                case .unsupported: state = .unsupported
                case .uncertain: state = .uncertain
                case .invalid: state = .invalid
                case .stopped: state = .stopped
                }
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw Error.timedOut }
                if let proposed, reply.state == .incomplete || reply.state == .stale || reply.state == .page {
                    guard proposed.fromHeight == point.height else { throw Error.invalidResponse }
                    registration = proposed
                }
                checkpoint = point
                return WatchedChainResult(network: network, checkpoint: point, state: state)
            } catch {
                _ = retire()
                if error is CancellationError { throw error }
                if method != .snapshot { throw Error.uncertain }
                throw error
            }
        }

        private func makeFrame(
            _ method: Method,
            registering proposed: Registration? = nil,
            generation: String? = nil,
            offset: UInt32? = nil
        ) throws -> (id: UInt32, bytes: Data) {
            let id = nextID
            nextID = id == .max ? 1 : id + 1
            let payload = try JSONEncoder().encode(Request(
                version: protocolVersion.rawValue, id: id, method: method,
                fromHeight: proposed?.fromHeight, scripts: proposed?.scripts,
                generation: generation, offset: offset
            ))
            guard (1...4096).contains(payload.count) else { throw Error.invalidScripts }
            var frame = withUnsafeBytes(of: UInt32(payload.count).bigEndian) { Data($0) }
            frame.append(payload)
            return (id, frame)
        }

        private static func exchange(
            _ frame: Data, session: Session, deadline: ContinuousClock.Instant
        ) throws -> Reply {
            try writeAll(frame, to: session.write.fileDescriptor, deadline: deadline)
            let prefix = try readExact(4, from: session.read.fileDescriptor, deadline: deadline)
            let size = prefix.reduce(0) { ($0 << 8) | Int($1) }
            guard (1...262_144).contains(size) else { throw Error.invalidResponse }
            let body = try readExact(size, from: session.read.fileDescriptor, deadline: deadline)
            guard ContinuousClock.now < deadline else { throw Error.timedOut }
            try Task.checkCancellation()
            do {
                return try JSONDecoder().decode(Reply.self, from: body)
            } catch {
                throw Error.invalidResponse
            }
        }

        private func validateEnvelope(
            _ reply: Reply,
            id: UInt32,
            method: Method,
            checkpoint expected: WatchedChainResult.Point?
        ) throws -> WatchedChainResult.Point {
            let point = try reply.checkpoint.value()
            guard reply.version == protocolVersion.rawValue, reply.id == id, reply.network == network,
                  expected == nil || expected == point,
                  (reply.state == .stopped) == (method == .shutdown),
                  (reply.state == .stale) == (reply.view != nil),
                  (reply.state == .page) == (reply.page != nil),
                  reply.state != .page || (protocolVersion == .version2 && stateDirectory != nil) else {
                throw Error.invalidResponse
            }
            return point
        }

        private func collect(
            _ first: Page, checkpoint: WatchedChainResult.Point, session: Session, deadline: ContinuousClock.Instant
        ) throws -> View {
            let (total, overflow) = first.historyCount.addingReportingOverflow(first.utxoCount)
            guard !overflow, (1...8192).contains(total), Self.lowerHex(first.generation, count: 32) else {
                throw Error.invalidResponse
            }
            var history: [View.History] = []
            var utxos: [View.UTXO] = []
            history.reserveCapacity(Int(first.historyCount))
            utxos.reserveCapacity(Int(first.utxoCount))
            var offset: UInt32 = 0
            var page = first
            while offset < total {
                let count = min(128, total - offset)
                let historyCount = min(count, first.historyCount - min(offset, first.historyCount))
                guard page.offset == offset, page.view.history.count == Int(historyCount),
                      page.view.utxos.count == Int(count - historyCount) else {
                    throw Error.invalidResponse
                }
                history.append(contentsOf: page.view.history)
                utxos.append(contentsOf: page.view.utxos)
                offset += count
                if offset == total { break }

                let request = try makeFrame(.page, generation: first.generation, offset: offset)
                let reply = try Self.exchange(request.bytes, session: session, deadline: deadline)
                _ = try validateEnvelope(reply, id: request.id, method: .page, checkpoint: checkpoint)
                if reply.state == .uncertain { throw Error.uncertain }
                guard let next = reply.page, next.generation == first.generation,
                      next.historyCount == first.historyCount, next.utxoCount == first.utxoCount,
                      next.view.hasSameMetadata(as: first.view) else {
                    throw Error.invalidResponse
                }
                page = next
            }
            return View(
                tip: first.view.tip, scripts: first.view.scripts, satoshis: first.view.satoshis,
                immatureSatoshis: first.view.immatureSatoshis, history: history, utxos: utxos
            )
        }

        /// Retains ownership if an unexpected executable ignores both EOF and termination.
        @discardableResult
        private func retire() -> Bool {
            registration = nil
            checkpoint = nil
            guard var child = session else { return true }
            if !child.closed {
                try? child.write.close()
                try? child.read.close()
                child.closed = true
                session = child
            }
            if child.exited.wait(timeout: .now() + .milliseconds(250)) == .timedOut {
                if child.process.isRunning {
                    child.process.terminate()
                }
                guard child.exited.wait(timeout: .now() + .seconds(1)) == .success else { return false }
            }
            session = nil
            return true
        }

        private static func absoluteFile(_ url: URL) -> Bool {
            url.isFileURL && url.path.hasPrefix("/") && !url.path.utf8.contains(0)
        }

        private static func validPeer(_ peer: String) -> Bool {
            guard let colon = peer.lastIndex(of: ":"),
                  let port = UInt16(peer[peer.index(after: colon)...]), port > 0 else { return false }
            let host = String(peer[..<colon])
            if host == "[::1]" { return true }
            var address = in_addr()
            return host.hasPrefix("127.") && inet_pton(AF_INET, host, &address) == 1
        }

        private static func validP2PKH(_ script: Data) -> Bool {
            script.count == 25 && script.starts(with: [0x76, 0xa9, 0x14])
                && script.suffix(2).elementsEqual([0x88, 0xac])
        }

        private static func lowerHex(_ text: String, count: Int) -> Bool {
            text.utf8.count == count && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }

        private static func makeNonblocking(_ fd: Int32) throws {
            let flags = fcntl(fd, F_GETFL)
            guard flags != -1, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1 else { throw Error.unavailable }
        }

        private static func wait(_ fd: Int32, event: Int16, deadline: ContinuousClock.Instant) throws {
            while true {
                try Task.checkCancellation()
                let now = ContinuousClock.now
                guard now < deadline else { throw Error.timedOut }
                let remaining = now.duration(to: deadline).components
                let milliseconds = remaining.seconds > 0 ? 25 : max(1, Int32(remaining.attoseconds / 1_000_000_000_000_000))
                var descriptor = pollfd(fd: fd, events: event, revents: 0)
                let result = poll(&descriptor, 1, min(25, milliseconds))
                if result > 0 {
                    guard descriptor.revents & event != 0 else { throw Error.unavailable }
                    return
                }
                if result < 0 && errno != EINTR { throw Error.unavailable }
            }
        }

        private static func writeAll(_ data: Data, to fd: Int32, deadline: ContinuousClock.Instant) throws {
            try data.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { throw Error.unavailable }
                var offset = 0
                while offset < bytes.count {
                    try wait(fd, event: Int16(POLLOUT), deadline: deadline)
                    let count = Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
                    if count > 0 {
                        offset += count
                    } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                        throw Error.unavailable
                    }
                }
            }
        }

        private static func readExact(_ size: Int, from fd: Int32, deadline: ContinuousClock.Instant) throws -> Data {
            var data = Data(count: size)
            try data.withUnsafeMutableBytes { bytes in
                guard let base = bytes.baseAddress else { throw Error.unavailable }
                var offset = 0
                while offset < bytes.count {
                    try wait(fd, event: Int16(POLLIN), deadline: deadline)
                    let count = Darwin.read(fd, base.advanced(by: offset), bytes.count - offset)
                    if count > 0 {
                        offset += count
                    } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                        throw Error.unavailable
                    }
                }
            }
            return data
        }

        private struct Session {
            let process: Process
            let exited: DispatchSemaphore
            let write: FileHandle
            let read: FileHandle
            var closed = false
        }

        private struct Registration {
            let fromHeight: UInt32
            let scripts: [String]
        }

        private enum Method: String, Encodable {
            case register, refresh, snapshot, shutdown, page
        }

        private struct Request: Encodable {
            let version: UInt32
            let id: UInt32
            let method: Method
            let fromHeight: UInt32?
            let scripts: [String]?
            let generation: String?
            let offset: UInt32?
        }

        private struct Reply: Decodable {
            enum State: String, Decodable {
                case incomplete, stale, unavailable, unsupported, uncertain, invalid, stopped, page
            }

            let version: UInt32
            let id: UInt32
            let state: State
            let network: Environment
            let checkpoint: Point
            let view: View?
            let page: Page?
        }

        private struct Page: Decodable {
            let generation: String
            let offset: UInt32
            let historyCount: UInt32
            let utxoCount: UInt32
            let view: View
        }

        private struct Point: Decodable, Equatable {
            let height: UInt32
            let hash: String

            func value() throws -> WatchedChainResult.Point {
                guard lowerHex(hash, count: 64) else { throw Error.invalidResponse }
                return .init(height: height, hash: hash)
            }
        }

        private struct View: Decodable {
            struct History: Decodable {
                let transactionID: String
                let height: UInt32
                let receivedSatoshis: UInt64
                let spentSatoshis: UInt64
            }

            struct UTXO: Decodable {
                let transactionID: String
                let index: UInt32
                let satoshis: UInt64
                let script: String
                let height: UInt32
                let coinbase: Bool
                let tokenBearing: Bool
            }

            let tip: Point
            let scripts: [String]
            let satoshis: UInt64
            let immatureSatoshis: UInt64
            let history: [History]
            let utxos: [UTXO]

            func hasSameMetadata(as other: View) -> Bool {
                tip == other.tip && scripts == other.scripts && satoshis == other.satoshis
                    && immatureSatoshis == other.immatureSatoshis
            }

            func value(for scope: Registration, checkpoint: WatchedChainResult.Point) throws -> WatchedChainResult.View {
                guard scope.fromHeight == checkpoint.height, tip.height >= checkpoint.height,
                      tip.height != checkpoint.height || tip.hash == checkpoint.hash,
                      scripts == scope.scripts, immatureSatoshis <= satoshis,
                      satoshis <= OpalBase.Satoshi.maximumSatoshi else {
                    throw Error.invalidResponse
                }
                let knownScripts = Set(scripts)
                let heights = checkpoint.height...tip.height
                var seenTransactions = Set<String>()
                let historyEntries: [WatchedChainResult.HistoryEntry] = try history.map { row in
                    guard lowerHex(row.transactionID, count: 64), heights.contains(row.height),
                          seenTransactions.insert(row.transactionID).inserted,
                          row.receivedSatoshis <= OpalBase.Satoshi.maximumSatoshi,
                          row.spentSatoshis <= OpalBase.Satoshi.maximumSatoshi else {
                        throw Error.invalidResponse
                    }
                    return .init(
                        transactionID: row.transactionID, height: row.height,
                        receivedSatoshis: row.receivedSatoshis, spentSatoshis: row.spentSatoshis
                    )
                }
                var outpoints = Set<String>()
                var total: UInt64 = 0
                let outputs: [WatchedChainResult.UnspentOutput] = try utxos.map { row in
                    guard lowerHex(row.transactionID, count: 64), heights.contains(row.height),
                          knownScripts.contains(row.script),
                          outpoints.insert("\(row.transactionID):\(row.index)").inserted,
                          row.satoshis <= satoshis - total else {
                        throw Error.invalidResponse
                    }
                    total += row.satoshis
                    return .init(
                        transactionID: row.transactionID, index: row.index, satoshis: row.satoshis,
                        script: try Data(hexadecimalString: row.script), height: row.height,
                        coinbase: row.coinbase, tokenBearing: row.tokenBearing
                    )
                }
                guard total == satoshis else { throw Error.invalidResponse }
                return .init(
                    fromHeight: checkpoint.height, tip: try tip.value(),
                    scripts: try scripts.map(Data.init(hexadecimalString:)), satoshis: satoshis,
                    immatureSatoshis: immatureSatoshis, history: historyEntries, utxos: outputs
                )
            }
        }
    }
}
#endif
