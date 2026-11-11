// OpalBase+Network+WatchedChainReader.swift

import Foundation

extension _OpalBase.Network {
    /// Reads one confirmed-chain projection for an explicitly watched public script set.
    public protocol WatchedChainReader: Sendable {
        /// Registers the exact script set and its inclusive history floor.
        func register(scripts: [Data], fromHeight: UInt32) async throws -> WatchedChainResult

        /// Acquires and verifies chain data for the current registration.
        func refresh() async throws -> WatchedChainResult

        /// Reads status and any complete projection together, without starting acquisition.
        func snapshot() async throws -> WatchedChainResult
    }

    /// A chain-scoped reply. Only a state that carries a view conveys accounting.
    public struct WatchedChainResult: Sendable, Equatable {
        public enum State: Sendable, Equatable {
            case incomplete
            /// A complete projection for its declared interval and tip, with stale freshness.
            case stale(View)
            case unavailable
            case unsupported
            case uncertain
            case invalid
            case stopped
        }

        public struct Point: Sendable, Equatable {
            public let height: UInt32
            /// Conventional displayed Bitcoin Cash block hash.
            public let hash: String

            public init(height: UInt32, hash: String) {
                self.height = height
                self.hash = hash
            }
        }

        public struct HistoryEntry: Sendable, Equatable {
            public let transactionID: String
            public let height: UInt32
            public let receivedSatoshis: UInt64
            public let spentSatoshis: UInt64

            public init(transactionID: String, height: UInt32, receivedSatoshis: UInt64, spentSatoshis: UInt64) {
                self.transactionID = transactionID
                self.height = height
                self.receivedSatoshis = receivedSatoshis
                self.spentSatoshis = spentSatoshis
            }

            public var transaction: TransactionHistoryEntry {
                .init(transactionIdentifier: transactionID, blockHeight: Int(height), fee: nil)
            }
        }

        public struct UnspentOutput: Sendable, Equatable {
            public let transactionID: String
            public let index: UInt32
            public let satoshis: UInt64
            public let script: Data
            public let height: UInt32
            public let coinbase: Bool
            public let tokenBearing: Bool

            public init(
                transactionID: String,
                index: UInt32,
                satoshis: UInt64,
                script: Data,
                height: UInt32,
                coinbase: Bool,
                tokenBearing: Bool
            ) {
                self.transactionID = transactionID
                self.index = index
                self.satoshis = satoshis
                self.script = script
                self.height = height
                self.coinbase = coinbase
                self.tokenBearing = tokenBearing
            }
        }

        /// Confirmed accounting observed within the registered interval at one selected tip.
        public struct View: Sendable, Equatable {
            public let fromHeight: UInt32
            public let tip: Point
            public let scripts: [Data]
            public let satoshis: UInt64
            public let immatureSatoshis: UInt64
            public let history: [HistoryEntry]
            public let utxos: [UnspentOutput]

            public init(
                fromHeight: UInt32,
                tip: Point,
                scripts: [Data],
                satoshis: UInt64,
                immatureSatoshis: UInt64,
                history: [HistoryEntry],
                utxos: [UnspentOutput]
            ) {
                self.fromHeight = fromHeight
                self.tip = tip
                self.scripts = scripts
                self.satoshis = satoshis
                self.immatureSatoshis = immatureSatoshis
                self.history = history
                self.utxos = utxos
            }
        }

        public let network: Environment
        public let checkpoint: Point
        public let state: State

        public init(network: Environment, checkpoint: Point, state: State) {
            self.network = network
            self.checkpoint = checkpoint
            self.state = state
        }
    }
}
