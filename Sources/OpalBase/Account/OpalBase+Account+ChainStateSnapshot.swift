// OpalBase+Account+ChainStateSnapshot.swift

import Foundation

extension _OpalBase.Account {
    /// One coherent read of public chain state for a consumer's durable projection.
    public struct ChainStateSnapshot: Sendable {
        public let addressBook: Snapshot.AddressBook
        public let history: [OpalBase.Transaction.History.Record]
        /// The value of the unspent outputs in this same snapshot.
        public let balance: OpalBase.Satoshi
        /// A reconciliation is pending or failed, or an accepted output remains disputed.
        public let isStale: Bool
        /// Records whose reconciliation did not resolve all previous outputs.
        public let transactionsWithUnresolvedInputs: Set<OpalBase.Transaction.Hash>
        /// Previously accepted outputs omitted by a valid unspent reply during an incomplete reconciliation.
        /// Exclude these outpoints from spend selection while retaining the accepted accounting above.
        public let disputedOutpoints: Set<OpalBase.Transaction.Outpoint>
    }

    public func makeChainStateSnapshot() async throws -> ChainStateSnapshot {
        try await addressBook.makeChainStateSnapshot()
    }
}

extension _OpalBase.Address.Book {
    func makeChainStateSnapshot() throws -> OpalBase.Account.ChainStateSnapshot {
        let disputedOutpoints = Set(utxoStore.disputedOutputs.keys)
        let hasCurrentDispute = disputedOutpoints.contains { utxoStore.utxosByOutpoint[$0] != nil }
        return try .init(addressBook: makeSnapshot(), history: transactionLog.listRecords(),
                         balance: calculateTotalUnspentBalance(),
                         isStale: needsFullChainReconciliation || !pendingChainAddresses.isEmpty || hasCurrentDispute,
                         transactionsWithUnresolvedInputs: unresolvedChainTransactions,
                         disputedOutpoints: disputedOutpoints)
    }
}
