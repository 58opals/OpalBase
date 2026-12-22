// OpalBase+Account+ChainStateSnapshot.swift

import Foundation

extension _OpalBase.Account {
    /// One coherent read of public chain state for a consumer's durable projection.
    public struct ChainStateSnapshot: Sendable {
        public let addressBook: Snapshot.AddressBook
        public let history: [OpalBase.Transaction.History.Record]
        /// The value of the unspent outputs in this same snapshot.
        public let balance: OpalBase.Satoshi
        /// A reconciliation is pending or failed. The snapshot retains previously committed data.
        public let isStale: Bool
        /// Records whose reconciliation did not resolve all previous outputs.
        public let transactionsWithUnresolvedInputs: Set<OpalBase.Transaction.Hash>
    }

    public func makeChainStateSnapshot() async throws -> ChainStateSnapshot {
        try await addressBook.makeChainStateSnapshot()
    }
}

extension _OpalBase.Address.Book {
    func makeChainStateSnapshot() throws -> OpalBase.Account.ChainStateSnapshot {
        try .init(addressBook: makeSnapshot(), history: transactionLog.listRecords(),
                  balance: calculateTotalUnspentBalance(),
                  isStale: needsFullChainReconciliation || !pendingChainAddresses.isEmpty,
                  transactionsWithUnresolvedInputs: unresolvedChainTransactions)
    }
}
